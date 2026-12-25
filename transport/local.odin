package transport

import "core:time"
import "./openssl"

local :: proc(host: string) -> bool {
	return len(host) > 0 && (host[0] == '/' || host[0] == '@')
}

// A readiness timeout leaves the socket intact. A deadline expiring mid-frame
// is handled by the regular I/O timer and invalidates the session.
readable :: proc(s: ^Socket, limit: time.Duration) -> (ready, ok: bool) {
	if s.start < s.end || openssl.pending(&s.external) do return true, true
	return poll_socket(s, poll_timeout(limit), false)
}

poll_timeout :: proc(limit: time.Duration) -> i32 {
	ms := min(limit, 2147483647*time.Millisecond)
	return i32((ms + time.Millisecond - 1)/time.Millisecond)
}

@(private)
poll_socket :: proc(s: ^Socket, wait: i32, writing: bool) -> (bool, bool) {
	items := [1]Poll_FD{poll_fd(s.tcp, writing)}
	n := poll_many(items[:], wait)
	return n > 0, n >= 0
}
