package transport

import "core:crypto/cert_store"
import "core:crypto/tls"
import "core:net"

Socket :: struct {
	tcp:    net.TCP_Socket,
	secure: ^tls.Socket,
}

connect :: proc(s: ^Socket, host: string, port: int) -> bool {
	fd, err := net.dial_tcp_from_hostname_with_port_override(host, port)
	if err != nil do return false
	s.tcp = fd
	return true
}

upgrade :: proc(s: ^Socket, name: string, roots: ^cert_store.Store) -> bool {
	request := "\x00\x00\x00\x08\x04\xd2\x16\x2f"
	answer := make([]byte, 1)
	defer delete(answer)
	if !write_all(s, transmute([]byte)request) || !read_all(s, answer[:]) || answer[0] != 'S' do return false
	socket := new(tls.Socket)
	if tls.client_handshake(socket, s.tcp, name, roots) != nil {
		free(socket)
		return false
	}
	s.secure = socket
	return true
}

close :: proc(s: ^Socket) {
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
			if err != nil || n <= 0 do return false
			rest = rest[n:]
		} else {
			n, err := net.send_tcp(s.tcp, rest)
			if err != nil || n <= 0 do return false
			rest = rest[n:]
		}
	}
	return true
}

read_all :: proc(s: ^Socket, data: []byte) -> bool {
	for rest := data; len(rest) > 0; {
		if s.secure != nil {
			n, err := tls.recv(s.secure, rest)
			if err != nil || n <= 0 do return false
			rest = rest[n:]
		} else {
			n, err := net.recv_tcp(s.tcp, rest)
			if err != nil || n <= 0 do return false
			rest = rest[n:]
		}
	}
	return true
}
