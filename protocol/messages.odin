package protocol

import "core:strings"

Buffer :: [dynamic]byte

put16 :: proc(b: ^Buffer, n: int) {
	append(b, byte(n >> 8), byte(n))
}

put32 :: proc(b: ^Buffer, n: int) {
	put16(b, n >> 16)
	put16(b, n)
}

put_string :: proc(b: ^Buffer, s: string) {
	append(b, ..transmute([]byte)s)
	append(b, 0)
}

// The length includes itself but excludes the optional type byte.
begin :: proc(b: ^Buffer, kind: byte = 0) -> int {
	if kind != 0 do append(b, kind)
	pos := len(b)
	put32(b, 0)
	return pos
}

finish :: proc(b: ^Buffer, pos: int) {
	set32(b, pos, len(b)-pos)
}

set32 :: proc(b: ^Buffer, pos, n: int) {
	for i in 0..<4 do b[pos+i] = byte(n >> uint(8*(3-i)))
}

Reader :: struct {
	data: []byte,
	bad:  bool,
}

take :: proc(r: ^Reader, n: int) -> []byte {
	if r.bad || n < 0 || n > len(r.data) {
		r.bad = true
		return nil
	}
	part := r.data[:n]
	r.data = r.data[n:]
	return part
}

read16 :: proc(r: ^Reader) -> int {
	s := take(r, 2)
	if r.bad do return 0
	return int(s[0]) << 8 | int(s[1])
}

read32 :: proc(r: ^Reader) -> int {
	hi := read16(r)
	lo := read16(r)
	return int(i32(hi << 16 | lo))
}

read_string :: proc(r: ^Reader) -> string {
	n := strings.index_byte(string(r.data), 0)
	if n < 0 || r.bad {
		r.bad = true
		return ""
	}
	return string(take(r, n+1)[:n])
}

done :: proc(r: Reader) -> bool {
	return !r.bad && len(r.data) == 0
}

// Message lengths include the four length bytes. Reject invalid lengths
// before allocating a buffer or subtracting from a signed wire integer.
MAX_PAYLOAD :: 64*1024*1024

payload_size :: proc(header: []byte) -> (int, bool) {
	if len(header) != 5 do return 0, false
	r := Reader{data = header[1:]}
	n := read32(&r)
	if n < 4 || n > MAX_PAYLOAD+4 do return 0, false
	return n-4, true
}

read_field :: proc(r: ^Reader) -> (data: []byte, is_null: bool) {
	size := read32(r)
	if r.bad do return
	if size == -1 do return nil, true
	return take(r, size), false
}

read_column :: proc(r: ^Reader) -> (name: string, oid: u32) {
	// Compatibility helper for consumers that expect text only.
	c := column(r)
	if c.format != .Text do r.bad = true
	return c.name, c.oid
}
