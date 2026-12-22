package transport

import "core:crypto/cert_store"
import "core:crypto/tls"
import "core:net"

Socket :: struct {
	tcp:        net.TCP_Socket,
	secure:     ^tls.Socket,
	deadline:   Deadline,
	buffer:     [16384]byte,
	start, end: int,
	io_timeout: bool,
}

upgrade :: proc(s: ^Socket, name: string, roots: ^cert_store.Store) -> bool {
	request := "\x00\x00\x00\x08\x04\xd2\x16\x2f"
	answer := make([]byte, 1)
	defer delete(answer)
	if !write_all(s, transmute([]byte)request) || !read_all(s, answer[:]) || answer[0] != 'S' || s.start != s.end do return false
	socket := new(tls.Socket)
	if tls.client_handshake(socket, s.tcp, name, roots) != nil {
		free(socket)
		return false
	}
	s.secure = socket
	return true
}

close :: proc(s: ^Socket) {
	stop_timer(&s.deadline)
	if s.secure != nil {
		tls.close(s.secure)
		free(s.secure)
	} else {
		net.close(s.tcp)
	}
	s^ = {}
}

write_all :: proc(s: ^Socket, data: []byte) -> bool {
	for rest := data; len(rest) > 0; {
		if s.secure != nil {
			n, err := tls.send(s.secure, rest)
			if err == net.TCP_Send_Error.Timeout do s.io_timeout = true
			if err != nil || n <= 0 do return false
			rest = rest[n:]
		} else {
			n, err := net.send_tcp(s.tcp, rest)
			if err == .Timeout do s.io_timeout = true
			if err != nil || n <= 0 do return false
			rest = rest[n:]
		}
	}
	return true
}

// PostgreSQL commonly sends many small DataRow frames in one TCP segment.
// Preserve excess bytes across header and payload reads.
read_all :: proc(s: ^Socket, data: []byte) -> bool {
	for rest := data; len(rest) > 0; {
		if s.start < s.end {
			n := copy(rest, s.buffer[s.start:s.end])
			s.start += n
			rest = rest[n:]
			continue
		}
		if len(rest) >= len(s.buffer) {
			n := receive_some(s, rest)
			if n <= 0 do return false
			rest = rest[n:]
			continue
		}
		s.start = 0
		s.end = receive_some(s, s.buffer[:])
		if s.end <= 0 do return false
	}
	return true
}

@(private)
receive_some :: proc(s: ^Socket, data: []byte) -> int {
	if s.secure != nil {
		n, err := tls.recv(s.secure, data)
		if err == net.TCP_Recv_Error.Timeout do s.io_timeout = true
		if err != nil do return 0
		return n
	}
	n, err := net.recv_tcp(s.tcp, data)
	if err == .Timeout do s.io_timeout = true
	if err != nil do return 0
	return n
}
