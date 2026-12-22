package protocol

// Frontend message constructors append exactly one frame. Callers validate
// cstrings, counts and sizes before committing the buffer to the transport.
empty :: proc(b: ^Buffer, kind: byte) {
	pos := begin(b, kind)
	finish(b, pos)
}

cstring_message :: proc(b: ^Buffer, kind: byte, text: string) {
	pos := begin(b, kind)
	put_string(b, text)
	finish(b, pos)
}

statement :: proc(b: ^Buffer, kind: byte, name: string, portal := false) {
	pos := begin(b, kind)
	append(b, 'P' if portal else 'S')
	put_string(b, name)
	finish(b, pos)
}

parse :: proc(b: ^Buffer, name, sql: string, oids: []u32 = nil) {
	pos := begin(b, 'P')
	put_string(b, name)
	put_string(b, sql)
	put16(b, len(oids))
	for oid in oids do put32(b, int(oid))
	finish(b, pos)
}

execute_portal :: proc(b: ^Buffer, name := "", limit := 0) {
	statement(b, 'D', name, portal = true)
	pos := begin(b, 'E')
	put_string(b, name)
	put32(b, limit)
	finish(b, pos)
}

copy_response :: proc(r: ^Reader) -> (format: Format, columns: int) {
	flag := take(r, 1)
	if r.bad || flag[0] > 1 {
		r.bad = true
		return
	}
	format = Format(flag[0])
	columns = read16(r)
	if len(r.data) != columns*2 do r.bad = true
	for !r.bad && len(r.data) > 0 {
		if read16(r) != int(format) do r.bad = true
	}
	return
}
