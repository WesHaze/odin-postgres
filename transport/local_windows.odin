package transport

import "core:net"
import win "core:sys/windows"

@(private)
connect_peer :: proc(s: ^Socket, ep: net.Endpoint) -> Progress {
	addr: win.SOCKADDR_STORAGE_LH
	switch ip in ep.address {
	case net.IP4_Address:
		p := (^win.sockaddr_in)(&addr)
		p.sin_family = u16(win.AF_INET)
		p.sin_port = u16be(ep.port)
		p.sin_addr = transmute(win.in_addr)ip
	case net.IP6_Address:
		p := (^win.sockaddr_in6)(&addr)
		p.sin6_family = u16(win.AF_INET6)
		p.sin6_port = u16be(ep.port)
		p.sin6_addr = transmute(win.in6_addr)ip
	}
	if win.connect(win.SOCKET(s.tcp), &addr, size_of(addr)) == 0 do return .Done
	if win.System_Error(win.WSAGetLastError()) == .WSAEWOULDBLOCK do return .Write
	return .Failed
}

@(private)
connected :: proc(s: ^Socket) -> bool {
	err: i32
	n := i32(size_of(err))
	return win.getsockopt(win.SOCKET(s.tcp), win.SOL_SOCKET, win.SO_ERROR, ([^]win.c_char)(&err), &n) == 0 && err == 0
}

Poll_FD :: win.WSA_POLLFD

poll_fd :: proc(fd: net.TCP_Socket, writing: bool) -> Poll_FD {
	item := Poll_FD{fd = win.SOCKET(fd), events = win.POLLRDNORM}
	if writing do item.events = win.POLLWRNORM
	return item
}

poll_many :: proc(items: []Poll_FD, ms: i32) -> int {
	return int(win.WSAPoll(raw_data(items), u32(len(items)), ms))
}

begin_local :: proc(s: ^Socket, host: string, port: int) -> Progress {
	return .Failed
}
