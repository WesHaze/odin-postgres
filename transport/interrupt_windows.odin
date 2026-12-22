package transport

import "core:net"
import win "core:sys/windows"

@(private)
interrupt_receive :: proc(fd: net.TCP_Socket) {
	win.CancelIoEx(win.HANDLE(uintptr(fd)), nil)
}
