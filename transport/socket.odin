package transport

import "core:crypto/cert_store"
import "core:crypto/tls"
import "core:net"
import "core:time"
import "./openssl"

Socket :: struct {
	external: openssl.Session,
	tcp:        net.TCP_Socket,
	secure:     ^tls.Socket,
	deadline:   Deadline,
	buffer:     [16384]byte,
	start, end: int,
	io_timeout, nonblocking: bool,
}

SSL_REQUEST :: "\x00\x00\x00\x08\x04\xd2\x16\x2f"

// Direct negotiation skips SSLRequest and requires the server to select the
// PostgreSQL ALPN identifier before any startup or cancellation bytes are sent.
upgrade :: proc(s: ^Socket, name: string, roots: ^cert_store.Store, cfg: openssl.Config = {}, direct := false) -> bool {
	if !direct {
		request := SSL_REQUEST
		if s.start != s.end || !write_all(s, transmute([]byte)request) do return false
		reply: [1]byte
		if !transfer(s, reply[:], false) || reply[0] != 'S' || s.start != s.end do return false
	}
	if cfg.lib != nil {
		if !openssl.prepare(&s.external, s.tcp, name, cfg) do return false
		for {
			state := openssl.negotiate(&s.external, direct)
			if state == .Done do return true
			if !wait_ready(s, state) do return false
		}
	}
	// The core TLS implementation owns its record I/O and expects a
	// blocking socket. Keep the remaining handshake budget on transition.
	if net.set_blocking(s.tcp, true) != nil do return false
	s.nonblocking = false
	if s.deadline.limit > 0 {
		left := s.deadline.limit - time.tick_since(s.deadline.start)
		if left <= 0 || !arm_core(s, left) do return false
	}
	socket := new(tls.Socket)
	if tls.client_handshake(socket, s.tcp, name, roots, []tls.Alpn_Protocols{.Postgresql}) != nil {
		free(socket)
		return false
	}
	s.secure = socket
	return !direct || socket.alpn_protocol == .Postgresql
}

close :: proc(s: ^Socket) {
	stop_timer(&s.deadline)
	openssl.close(&s.external)
	if s.secure != nil {
		tls.close(s.secure)
		free(s.secure)
	} else {
		net.close(s.tcp)
	}
	s^ = {}
}

// Synchronous callers drive the same cursors as an external event loop.
// Only core TLS bypasses them because it manages the socket internally.
@(private)
transfer :: proc(s: ^Socket, data: []byte, writing: bool) -> bool {
	offset := 0
	for !expired(s) {
		state: Progress
		if writing {
			state = write_step(s, data, &offset)
		} else {
			state = read_step(s, data, &offset)
		}
		if state == .Done do return true
		if !wait_ready(s, state) do return false
	}
	return false
}

write_all :: proc(s: ^Socket, data: []byte) -> bool {
	if s.secure == nil do return transfer(s, data, true)
	for rest := data; len(rest) > 0; {
		n, err := tls.send(s.secure, rest)
		if err == net.TCP_Send_Error.Timeout do s.io_timeout = true
		if err != nil || n <= 0 do return false
		rest = rest[n:]
	}
	return true
}

read_all :: proc(s: ^Socket, data: []byte) -> bool {
	if s.secure == nil do return transfer(s, data, false)
	for rest := data; len(rest) > 0; {
		if s.start < s.end {
			n := copy(rest, s.buffer[s.start:s.end])
			s.start += n
			rest = rest[n:]
			continue
		}
		dst := rest if len(rest) >= len(s.buffer) else s.buffer[:]
		n, err := tls.recv(s.secure, dst)
		if err == net.TCP_Recv_Error.Timeout do s.io_timeout = true
		if err != nil || n <= 0 do return false
		if len(rest) >= len(s.buffer) {
			rest = rest[n:]
		} else {
			s.start, s.end = 0, n
		}
	}
	return true
}
