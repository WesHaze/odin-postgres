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
	n := len(b) - pos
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
