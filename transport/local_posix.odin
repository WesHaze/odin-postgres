#+build linux, darwin, freebsd, netbsd, openbsd
package transport

import "core:fmt"
import "core:net"
import "core:sys/posix"

@(private)
dial_local :: proc(host: string, port: int) -> (net.TCP_Socket, bool) {
	addr: posix.sockaddr_un
	path := fmt.aprintf("%s/.s.PGSQL.%d", host, port)
	defer delete(path)
	if len(path) >= len(addr.sun_path) do return {}, false
	addr.sun_family = .UNIX
	copy(addr.sun_path[:], path)
	n := int(offset_of(posix.sockaddr_un, sun_path))+len(path)+1
	if host[0] == '@' {
		when ODIN_OS != .Linux do return {}, false
		addr.sun_path[0] = 0
		n -= 1
	}
	when ODIN_OS != .Linux do addr.sun_len = u8(n)
	fd := posix.socket(.UNIX, .STREAM)
	if fd == -1 do return {}, false
	if posix.fcntl(fd, .SETFD, i32(posix.FD_CLOEXEC)) < 0 ||
	   posix.connect(fd, (^posix.sockaddr)(&addr), posix.socklen_t(n)) != .OK {
		posix.close(fd)
		return {}, false
	}
	return net.TCP_Socket(fd), true
}

@(private)
poll_read :: proc(s: ^Socket, wait: i32) -> (bool, bool) {
	fd := posix.pollfd{fd = posix.FD(s.tcp), events = {.IN}}
	n := posix.poll(&fd, 1, wait)
	return n > 0, n >= 0
}
