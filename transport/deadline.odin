package transport

import "base:runtime"
import "core:net"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

// Only hostname resolution needs a worker when there is a deadline. The
// resolver owns its input and never opens a database socket.
@(private)
Lookup :: struct {
	host: string,
	address: net.Address,
	mutex: sync.Mutex,
	changed: sync.Cond,
	done, abandoned: bool,
}

@(private)
resolve :: proc(host: string) -> net.Address {
	v4, v6, err := net.resolve(host)
	if err != nil do return nil
	return v4.address if v4.address != nil else v6.address
}

@(private)
lookup_worker :: proc(data: rawptr) {
	context.allocator = runtime.heap_allocator()
	d := (^Lookup)(data)
	addr := resolve(d.host)
	delete(d.host)
	sync.mutex_lock(&d.mutex)
	if d.abandoned {
		sync.mutex_unlock(&d.mutex)
		free(d)
		return
	}
	d.address, d.done = addr, true
	sync.cond_signal(&d.changed)
	sync.mutex_unlock(&d.mutex)
}

@(private)
lookup :: proc(host: string, start: time.Tick, timeout: time.Duration) -> net.Address {
	if timeout == 0 do return resolve(host)
	context.allocator = runtime.heap_allocator()
	d := new(Lookup)
	d.host = strings.clone(host)
	if thread.create_and_start_with_data(d, lookup_worker, self_cleanup = true) == nil {
		delete(d.host)
		free(d)
		return nil
	}
	sync.mutex_lock(&d.mutex)
	for !d.done {
		left := timeout - time.tick_since(start)
		if left <= 0 {
			d.abandoned = true
			sync.mutex_unlock(&d.mutex)
			return nil
		}
		sync.cond_wait_with_timeout(&d.changed, &d.mutex, left)
	}
	addr := d.address
	sync.mutex_unlock(&d.mutex)
	free(d)
	return addr
}

open :: proc(s: ^Socket, host: string, port: int, timeout: time.Duration, peer: net.Endpoint = {}) -> (ok, timed_out: bool) {
	d := &s.deadline
	d.start, d.limit = time.tick_now(), timeout
	defer {
		timed_out = disarm(s)
		if timed_out do ok = false
		if !ok && s.nonblocking do close(s)
	}
	state: Progress
	if local(host) {
		state = begin_local(s, host, port)
	} else {
		ep := peer
		if ep.address == nil {
			target, err := net.parse_hostname_or_endpoint(host)
			if err != nil do return
			switch t in target {
			case net.Endpoint: ep.address = t.address
			case net.Host: ep.address = lookup(t.hostname, d.start, timeout)
			}
			if ep.address == nil || expired(s) do return
			ep.port = port
		}
		state = begin_connect(s, ep)
	}
	for state == .Write {
		if !wait_ready(s, state) do return
		state = finish_connect(s)
	}
	ok = state == .Done
	return
}

@(private)
expired :: proc(s: ^Socket) -> bool {
	d := &s.deadline
	return d.limit > 0 && time.tick_since(d.start) >= d.limit
}

// A readiness wakeup is only a hint. Retry the original cursor against the
// same absolute deadline, even when TLS changes the required direction.
@(private)
wait_ready :: proc(s: ^Socket, state: Progress) -> bool {
	if state == .Again do return !expired(s)
	if state != .Read && state != .Write do return false
	d := &s.deadline
	for {
		ms := i32(-1)
		if d.limit > 0 {
			left := d.limit - time.tick_since(d.start)
			if left <= 0 do return false
			ms = poll_timeout(left)
		}
		ready, ok := poll_socket(s, ms, state == .Write)
		if !ok do return false
		if ready do return !expired(s)
	}
}

// Odin core TLS requires a blocking descriptor. Only that adapter uses a
// monitor to interrupt I/O. The socket owner joins it before closing.
Deadline :: struct {
	mutex:         sync.Mutex,
	changed:       sync.Cond,
	worker:        ^thread.Thread,
	fd:            net.TCP_Socket,
	start:         time.Tick,
	limit:         time.Duration,
	expired, stop: bool,
}

@(private)
watch :: proc(data: rawptr) {
	d := (^Deadline)(data)
	sync.mutex_lock(&d.mutex)
	defer sync.mutex_unlock(&d.mutex)
	for !d.stop {
		if d.limit == 0 {
			sync.cond_wait(&d.changed, &d.mutex)
			continue
		}
		left := d.limit - time.tick_since(d.start)
		if left > 0 {
			sync.cond_wait_with_timeout(&d.changed, &d.mutex, left)
			continue
		}
		d.expired = true
		when ODIN_OS == .Windows {
			// shutdown alone may leave a pending synchronous Winsock receive blocked.
			interrupt_receive(d.fd)
		}
		net.shutdown(d.fd, .Both)
		return
	}
}

arm :: proc(s: ^Socket, limit: time.Duration) -> bool {
	if s.secure == nil {
		if !s.nonblocking && !enable_nonblocking(s) do return false
		s.deadline.start, s.deadline.limit = time.tick_now(), limit
		return true
	}
	return arm_core(s, limit)
}

@(private)
arm_core :: proc(s: ^Socket, limit: time.Duration) -> bool {
	if limit == 0 do return true
	d := &s.deadline
	sync.mutex_lock(&d.mutex)
	defer sync.mutex_unlock(&d.mutex)
	if d.expired do return false
	when ODIN_OS == .Windows {
		// Winsock rounds down to milliseconds. Round up so an OS timeout
		// does not preempt the monotonic deadline by a fractional millisecond.
		ms := min(limit, 2147483647*time.Millisecond)
		ms = (ms + time.Millisecond - 1) / time.Millisecond * time.Millisecond
		if net.set_option(s.tcp, .Receive_Timeout, ms) != nil || net.set_option(s.tcp, .Send_Timeout, ms) != nil do return false
	}
	d.start, d.limit = time.tick_now(), limit
	if d.worker == nil {
		d.fd = s.tcp
		d.worker = thread.create_and_start_with_data(d, watch)
		if d.worker == nil do return false
	}
	sync.cond_signal(&d.changed)
	return true
}

disarm :: proc(s: ^Socket) -> bool {
	d := &s.deadline
	if d.worker == nil {
		late := s.io_timeout || expired(s)
		d.limit = 0
		return late
	}
	sync.mutex_lock(&d.mutex)
	defer sync.mutex_unlock(&d.mutex)
	late := s.io_timeout || d.expired || d.limit > 0 && time.tick_since(d.start) >= d.limit
	when ODIN_OS == .Windows {
		net.set_option(s.tcp, .Receive_Timeout, time.Duration(0))
		net.set_option(s.tcp, .Send_Timeout, time.Duration(0))
	}
	d.limit = 0
	sync.cond_signal(&d.changed)
	return late
}

@(private)
stop_timer :: proc(d: ^Deadline) {
	if d.worker == nil do return
	sync.mutex_lock(&d.mutex)
	d.stop = true
	sync.cond_signal(&d.changed)
	sync.mutex_unlock(&d.mutex)
	thread.join(d.worker)
	thread.destroy(d.worker)
}
