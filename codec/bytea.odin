package codec

import "core:encoding/hex"
import "core:strings"

// A nil output validates and sizes an escape-format value. This lets
// parse_bytea return an exact allocation, including for all-octal input.
@(private)
bytea_escape :: proc(s: string, output: []byte) -> (size: int, ok: bool) {
	for i := 0; i < len(s); {
		ch := s[i]
		i += 1
		if ch == 0 do return
		if ch == '\\' {
			if i == len(s) do return
			if s[i] == '\\' {
				i += 1
			} else {
				if len(s)-i < 3 do return
				a, b, c := s[i]-'0', s[i+1]-'0', s[i+2]-'0'
				if a > 3 || b > 7 || c > 7 do return
				ch = (a<<6) | (b<<3) | c
				i += 3
			}
		}
		if output != nil do output[size] = ch
		size += 1
	}
	return size, true
}

// Decode the hex and escape forms returned by PostgreSQL's byteaout.
// As in PQunescapeBytea, a leading \x selects hex. Reject malformed input
// instead of silently dropping bytes. Delete the result with allocator.
parse_bytea :: proc(s: string, allocator := context.allocator) -> (data: []byte, ok: bool) {
	if strings.has_prefix(s, "\\x") {
		bytes, err := hex.decode(transmute([]byte)s[2:], allocator)
		return bytes, err == nil
	}
	n := bytea_escape(s, nil) or_return
	if n == 0 do return nil, true
	data = make([]byte, n, allocator)
	bytea_escape(s, data)
	return data, true
}
