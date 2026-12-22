package protocol

// Big-endian integer bytes shared by binary fields and COPY rows.
put_integer :: proc(b: ^[dynamic]byte, n: u64, size: int) {
	for i := size-1; i >= 0; i -= 1 do append(b, byte(n >> uint(i*8)))
}

load_integer :: proc(data: []byte) -> u64 {
	n: u64
	for v in data do n = n << 8 | u64(v)
	return n
}
