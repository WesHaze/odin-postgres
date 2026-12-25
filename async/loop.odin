package async

import "base:runtime"
import "core:net"
import "core:sync"
import "core:thread"
import "core:time"
import pg "../client"
import wire "../transport"

// One consumer owns all Pending values and poll records. Producers only
// append to the inbox. The loop releases its resources after an idle second.
@(private)
loop: struct {
	mutex: sync.Mutex,
	changed: sync.Cond,
	head, tail: ^Operation,
	running, polling: bool,
	wake: net.UDP_Socket,
	address: net.Endpoint,
}

@(private)
submit :: proc(op: ^Operation) -> bool {
	sync.mutex_lock(&loop.mutex)
	defer sync.mutex_unlock(&loop.mutex)
	if !loop.running {
		if thread.create_and_start(run, self_cleanup = true) == nil do return false
		loop.running = true
	}
	if loop.tail != nil {
		loop.tail.next = op
	} else {
		loop.head = op
		if loop.polling {
			// A single coalesced wake is enough for the entire inbox.
			_, _ = net.send_udp(loop.wake, []byte{1}, loop.address)
		} else {
			sync.cond_signal(&loop.changed)
		}
	}
	loop.tail = op
	return true
}

// Loopback datagrams wake both poll and WSAPoll. They carry no commands.
// If loopback is unavailable, cap waits so local sockets still work.
@(private)
open_wakeup :: proc() -> bool {
	fd, err := net.make_unbound_udp_socket(.IP4)
	if err != nil do return false
	if net.bind(fd, {address = net.IP4_Loopback}) != nil || net.set_blocking(fd, false) != nil {
		net.close(fd)
		return false
	}
	ep, info := net.bound_endpoint(fd)
	if info != nil {
		net.close(fd)
		return false
	}
	loop.wake, loop.address = fd, ep
	return true
}

@(private)
eligible :: proc(c: ^pg.Connection) -> bool {
	return c != nil && c.socket.secure == nil && c.notice == nil
}

@(private)
begin :: proc(op: ^Operation) -> (pending: ^pg.Pending, err: pg.Error) {
	context.allocator = op.allocator
	switch r in op.request {
	case pg.Config:
		if r.notice == nil {
			p, failure := pg.begin_connect(r)
			if failure != pg.Error(pg.Failure.Unsupported) do return p, failure
		}
	case Query:
		if eligible(r.conn) {
			return pg.begin_command(r.conn, {sql = r.sql, prepared = r.prepared, args = r.args, binary = r.binary})
		}
	case Script:
		if eligible(r.conn) do return pg.begin_script(r.conn, r.sql)
	case Pipeline:
		if eligible(r.conn) && len(r.commands) > 0 do return pg.begin_pipeline(r.conn, r.commands, r.batch)
	case Wait_Notification:
		if eligible(r.conn) do return pg.begin_notification(r.conn, r.timeout)
	case Cancel:
		if eligible(r.conn) do return pg.begin_active_cancel(r.conn, r.timeout if r.timeout != 0 else 5*time.Second)
	case Stream, Copy_In, Copy_Out:
	case nil:
		return nil, pg.Failure.Invalid_Parameter
	}
	// A nil pair selects an isolated worker before any I/O has taken place.
	return nil, nil
}

@(private)
complete :: proc(op: ^Operation, failed := false) {
	context.allocator = op.allocator
	value, err := pg.finish(op.pending)
	op.pending = nil
	op.err = err
	if failed do op.err = pg.Failure.IO
	switch v in value {
	case ^pg.Connection: op.value = v
	case pg.Result: op.value = v
	case []pg.Outcome: op.value = v
	case pg.Notification: op.value = v
	case nil:
	}
	publish(op)
}

@(private)
run :: proc() {
	context.allocator = runtime.heap_allocator()
	active: [dynamic]^Operation
	fds: [dynamic]wire.Poll_FD
	defer delete(active)
	defer delete(fds)
	wake := open_wakeup()
	for {
		sync.mutex_lock(&loop.mutex)
		loop.polling = false
		if len(active) == 0 && loop.head == nil {
			sync.cond_wait_with_timeout(&loop.changed, &loop.mutex, time.Second)
			if loop.head == nil {
				if wake do net.close(loop.wake)
				loop.running = false
				sync.mutex_unlock(&loop.mutex)
				return
			}
		}
		inbox := loop.head
		loop.head, loop.tail = nil, nil
		sync.mutex_unlock(&loop.mutex)

		for inbox != nil {
			op := inbox
			inbox, op.next = op.next, nil
			op.pending, op.err = begin(op)
			if op.err != nil {
				publish(op)
			} else if op.pending == nil {
				dispatch(op)
			} else {
				append(&active, op)
			}
		}

		// Compact in place. Each ready operation gets one bounded turn.
		count := 0
		timeout := 100*time.Millisecond if wake else time.Millisecond
		for op, i in active {
			p := op.pending
			if i >= len(fds) || signaled(fds[i]) || p.interest == .Again ||
			   p.limit > 0 && pg.remaining(p) == 0 {
				if pg.advance(p) == .Done {
					complete(op)
					continue
				}
			}
			if p.interest == .Again do timeout = 0
			if p.limit > 0 do timeout = min(timeout, pg.remaining(p))
			active[count] = op
			count += 1
		}
		free_all(context.temp_allocator)
		resize(&active, count)
		clear(&fds)
		if count == 0 do continue
		for op in active {
			p := op.pending
			append(&fds, wire.poll_fd(p.fd, p.interest == .Write))
		}
		if wake do append(&fds, wire.poll_fd(net.TCP_Socket(loop.wake), false))

		sync.mutex_lock(&loop.mutex)
		if loop.head != nil do timeout = 0
		loop.polling = wake && timeout > 0
		sync.mutex_unlock(&loop.mutex)
		n := wire.poll_many(fds[:], wire.poll_timeout(timeout))
		if n < 0 {
			for op in active do complete(op, true)
			clear(&active)
			clear(&fds)
			continue
		}
		if wake {
			if signaled(fds[count]) {
				buf: [1]byte
				_, _, _ = net.recv_udp(loop.wake, buf[:])
			}
			resize(&fds, count)
		}
	}
}

@(private)
signaled :: proc(fd: wire.Poll_FD) -> bool {
	when ODIN_OS == .Windows {
		return fd.revents != 0
	} else {
		return fd.revents != {}
	}
}
