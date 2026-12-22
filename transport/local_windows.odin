package transport

import "core:net"
import win "core:sys/windows"

@(private)
dial_local :: proc(host: string, port: int) -> (net.TCP_Socket, bool) {
	return {}, false
}

@(private)
poll_read :: proc(s: ^Socket, wait: i32) -> (bool, bool) {
	fd := win.WSA_POLLFD{fd = win.SOCKET(s.tcp), events = win.POLLRDNORM}
	n := win.WSAPoll(&fd, 1, wait)
	return n > 0, n >= 0
}
