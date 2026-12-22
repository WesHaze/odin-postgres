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
	ms := min(limit, 2147483647*time.Millisecond)
	wait := i32((ms + time.Millisecond - 1)/time.Millisecond)
	return poll_read(s, wait)
}
