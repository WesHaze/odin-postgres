#+build linux, darwin, freebsd, netbsd, openbsd
package transport

import "core:fmt"
import "core:net"
import "core:sys/posix"

begin_local :: proc(s: ^Socket, host: string, port: int) -> Progress {
	addr: posix.sockaddr_un
	path := fmt.aprintf("%s/.s.PGSQL.%d", host, port)
	defer delete(path)
	if len(path) >= len(addr.sun_path) do return .Failed
	addr.sun_family = .UNIX
	copy(addr.sun_path[:], path)
	n := int(offset_of(posix.sockaddr_un, sun_path))+len(path)+1
	if host[0] == '@' {
		when ODIN_OS != .Linux do return .Failed
		addr.sun_path[0] = 0
		n -= 1
	}
	when ODIN_OS != .Linux do addr.sun_len = u8(n)
	fd := posix.socket(.UNIX, .STREAM)
	if fd == -1 do return .Failed
	s.tcp = net.TCP_Socket(fd)
	if posix.fcntl(fd, .SETFD, i32(posix.FD_CLOEXEC)) >= 0 &&
	   enable_nonblocking(s) {
		if posix.connect(fd, (^posix.sockaddr)(&addr), posix.socklen_t(n)) == .OK do return .Done
		if posix.errno() == .EINPROGRESS do return .Write
	}
	close(s)
	return .Failed
}

@(private)
connect_peer :: proc(s: ^Socket, ep: net.Endpoint) -> Progress {
	addr: posix.sockaddr_storage
	n: posix.socklen_t
	switch ip in ep.address {
	case net.IP4_Address:
		p := (^posix.sockaddr_in)(&addr)
		n = size_of(posix.sockaddr_in)
		p.sin_family = .INET
		p.sin_port = u16be(ep.port)
		p.sin_addr = transmute(posix.in_addr)ip
		when ODIN_OS != .Linux do p.sin_len = size_of(posix.sockaddr_in)
	case net.IP6_Address:
		p := (^posix.sockaddr_in6)(&addr)
		n = size_of(posix.sockaddr_in6)
		p.sin6_family = .INET6
		p.sin6_port = u16be(ep.port)
		p.sin6_addr = transmute(posix.in6_addr)ip
		when ODIN_OS != .Linux do p.sin6_len = size_of(posix.sockaddr_in6)
	}
	if posix.connect(posix.FD(s.tcp), (^posix.sockaddr)(&addr), n) == .OK do return .Done
	if posix.errno() == .EINPROGRESS do return .Write
	return .Failed
}

@(private)
connected :: proc(s: ^Socket) -> bool {
	err: i32
	n := posix.socklen_t(size_of(err))
	return posix.getsockopt(posix.FD(s.tcp), posix.SOL_SOCKET, .ERROR, &err, &n) == .OK && err == 0
}

Poll_FD :: posix.pollfd

poll_fd :: proc(fd: net.TCP_Socket, writing: bool) -> Poll_FD {
	item := Poll_FD{fd = posix.FD(fd), events = {.IN}}
	if writing do item.events = {.OUT}
	return item
}

poll_many :: proc(items: []Poll_FD, ms: i32) -> int {
	return int(posix.poll(raw_data(items), posix.nfds_t(len(items)), ms))
}
