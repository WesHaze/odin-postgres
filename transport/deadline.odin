package transport

import "base:runtime"
import "core:net"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

// The blocking platform resolver cannot be interrupted. A timed-out dial
// owns its copy of the hostname and closes any socket it eventually opens.
@(private)
Dial :: struct {
	host:            string,
	port:            int,
	peer:            net.Endpoint,
	mutex:           sync.Mutex,
	changed:         sync.Cond,
	done, abandoned: bool,
	socket:          net.TCP_Socket,
	ok:              bool,
}

@(private)
dial :: proc(host: string, port: int, peer: net.Endpoint) -> (net.TCP_Socket, bool) {
	if local(host) do return dial_local(host, port)
	if peer.address != nil {
		fd, err := net.dial_tcp_from_endpoint(peer)
		return fd, err == nil
	}
	fd, err := net.dial_tcp_from_hostname_with_port_override(host, port)
	return fd, err == nil
}

@(private)
dial_worker :: proc(data: rawptr) {
	context.allocator = runtime.heap_allocator()
	d := (^Dial)(data)
	fd, ok := dial(d.host, d.port, d.peer)
	delete(d.host)
	sync.mutex_lock(&d.mutex)
	if d.abandoned {
		sync.mutex_unlock(&d.mutex)
		if ok do net.close(fd)
		free(d)
		return
	}
	d.socket, d.ok, d.done = fd, ok, true
	sync.cond_signal(&d.changed)
	sync.mutex_unlock(&d.mutex)
}

open :: proc(s: ^Socket, host: string, port: int, timeout: time.Duration, peer: net.Endpoint = {}) -> (ok, timed_out: bool) {
	if timeout == 0 {
		s.tcp, ok = dial(host, port, peer)
		return
	}
	start := time.tick_now()
	context.allocator = runtime.heap_allocator()
	d := new(Dial)
	d.host, d.port, d.peer = strings.clone(host), port, peer
	if thread.create_and_start_with_data(d, dial_worker, self_cleanup = true) == nil {
		delete(d.host)
		free(d)
		return false, false
	}
	sync.mutex_lock(&d.mutex)
	for !d.done {
		left := timeout - time.tick_since(start)
		if left <= 0 {
			d.abandoned = true
			sync.mutex_unlock(&d.mutex)
			return false, true
		}
		sync.cond_wait_with_timeout(&d.changed, &d.mutex, left)
	}
	s.tcp, ok = d.socket, d.ok
	sync.mutex_unlock(&d.mutex)
	free(d)
	return
}

// A single optional worker interrupts blocking TCP and TLS I/O. Shutdown
// never frees the handle. Only the owning thread closes it after joining.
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
	if d.worker == nil do return s.io_timeout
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
