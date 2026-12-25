package transport

import "core:net"
import "./openssl"

Progress :: openssl.Progress

@(private)
enable_nonblocking :: proc(s: ^Socket) -> bool {
	s.nonblocking = net.set_blocking(s.tcp, false) == nil
	return s.nonblocking
}

// On Done or Write the caller owns the descriptor, including on later errors.
begin_connect :: proc(s: ^Socket, ep: net.Endpoint) -> Progress {
	if ep.address == nil || ep.port <= 0 || ep.port > 65535 do return .Failed
	sock, err := net.create_socket(net.family_from_endpoint(ep), .TCP)
	if err != nil do return .Failed
	s.tcp = sock.(net.TCP_Socket)
	if enable_nonblocking(s) {
		_ = net.set_option(s.tcp, .TCP_Nodelay, true)
		state := connect_peer(s, ep)
		if state != .Failed do return state
	}
	close(s)
	return .Failed
}

finish_connect :: proc(s: ^Socket) -> Progress {
	ready, ok := poll_socket(s, 0, true)
	if !ok do return .Failed
	if !ready do return .Write
	return .Done if connected(s) else .Failed
}

// Limit work even when a loopback socket never reports Would_Block.
STEP_BYTES :: 256*1024

// Keep the same buffer and cursor across retries. A send can commit a prefix
// and report Would_Block in the same call. TLS may need the opposite direction.
write_step :: proc(s: ^Socket, data: []byte, offset: ^int) -> Progress {
	end := offset^ + min(STEP_BYTES, len(data)-offset^)
	for offset^ < end {
		rest := data[offset^:end]
		if s.external.handle != nil {
			n, state := openssl.try_write(&s.external, rest)
			if state != .Done do return state
			if n <= 0 do return .Failed
			offset^ += n
			continue
		}
		n, err := net.send_tcp(s.tcp, rest)
		offset^ += n
		if err == .Timeout do s.io_timeout = true
		if err == .Interrupted do continue
		if err == .Would_Block do return .Write
		if err != nil || n <= 0 do return .Failed
	}
	return .Done if offset^ == len(data) else .Again
}

read_step :: proc(s: ^Socket, data: []byte, offset: ^int) -> Progress {
	end := offset^ + min(STEP_BYTES, len(data)-offset^)
	for offset^ < end {
		if s.start < s.end {
			n := copy(data[offset^:end], s.buffer[s.start:s.end])
			s.start += n
			offset^ += n
			continue
		}
		s.start, s.end = 0, 0
		if s.external.handle != nil {
			n, state := openssl.try_read(&s.external, s.buffer[:])
			if state != .Done do return state
			s.end = n
		} else {
			n, err := net.recv_tcp(s.tcp, s.buffer[:])
			if err == .Timeout do s.io_timeout = true
			if err == .Interrupted do continue
			if err == .Would_Block do return .Read
			if err != nil do return .Failed
			s.end = n
		}
		if s.end <= 0 do return .Closed
	}
	return .Done if offset^ == len(data) else .Again
}
