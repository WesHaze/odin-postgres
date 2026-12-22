// PostgreSQL quoting for UTF-8 sessions. Prefer binding query parameters
// for values. A qualified name requires one call per identifier component.
package quote

import "core:mem"
import "core:unicode/utf8"

// Both routines return an owned string. Delete with the same allocator.
identifier :: proc(s: string, allocator := context.allocator) -> (string, bool) {
	return escape(s, '"', allocator)
}

literal :: proc(s: string, allocator := context.allocator) -> (string, bool) {
	return escape(s, '\'', allocator)
}

@(private)
escape :: proc(s: string, mark: byte, allocator: mem.Allocator) -> (string, bool) {
	if len(s) > (max(int)-4)/2 || !utf8.valid_string(s) do return "", false
	extra, escape_slash := 0, false
	for i in 0..<len(s) {
		ch := s[i]
		if ch == 0 do return "", false
		if ch == mark do extra += 1
		if ch == '\\' && mark == '\'' {
			extra += 1
			escape_slash = true
		}
	}
	// As in fe-exec.c PQescapeInternal, the space keeps the E prefix
	// separate from any preceding identifier.
	out := make([]byte, len(s)+extra+2+2*int(escape_slash), allocator)
	pos := 0
	if escape_slash {
		out[0], out[1] = ' ', 'E'
		pos = 2
	}
	out[pos] = mark
	pos += 1
	for i in 0..<len(s) {
		ch := s[i]
		if ch == mark || escape_slash && ch == '\\' {
			out[pos] = ch
			pos += 1
		}
		out[pos] = ch
		pos += 1
	}
	out[pos] = mark
	return string(out), true
}
