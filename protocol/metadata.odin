package protocol

import "core:strconv"

Format :: enum u16 {Text, Binary}

// The name borrows the RowDescription payload.
Column :: struct {
	name: string,
	table_oid: u32,
	attribute: i16,
	oid: u32,
	size: i16,
	modifier: i32,
	format: Format,
}

column :: proc(r: ^Reader) -> (c: Column) {
	c.name = read_string(r)
	c.table_oid = u32(read32(r))
	c.attribute = i16(read16(r))
	c.oid = u32(read32(r))
	c.size = i16(read16(r))
	c.modifier = i32(read32(r))
	code := read16(r)
	if code > 1 do r.bad = true
	c.format = Format(code)
	return
}

// Fixed-size fields keep diagnostics valid across subsequent reads and disconnect.
Field :: struct($N: int) {
	data: [N]byte,
	length: int,
}

field_text :: proc(f: ^Field($N)) -> string {
	return string(f.data[:f.length])
}

Diagnostic :: struct {
	code: [5]byte,
	message: [512]byte,
	length: int,
	severity, severity_local: Field(32),
	detail, hint, where_, internal_query: Field(512),
	schema, table, column, data_type, constraint: Field(63),
	file, routine: Field(128),
	position, internal_position, line: int,
	truncated: bool,
}

@(private)
save :: proc(d: ^Diagnostic, f: ^Field($N), data: []byte) {
	f.length = copy(f.data[:], data)
	if len(data) > N do d.truncated = true
}

diagnostic :: proc(r: ^Reader) -> (d: Diagnostic) {
	has_message := false
	for !r.bad && len(r.data) > 0 {
		tag := take(r, 1)[0]
		if tag == 0 {
			if !done(r^) || d.code[0] == 0 || !has_message do r.bad = true
			return
		}
		value := read_string(r)
		data := transmute([]byte)value
		switch tag {
		case 'C':
			if len(data) != 5 do r.bad = true
			copy(d.code[:], data)
		case 'M':
			has_message = true
			d.length = copy(d.message[:], data)
			if len(data) > d.length do d.truncated = true
		case 'V': save(&d, &d.severity, data)
		case 'S': save(&d, &d.severity_local, data)
		case 'D': save(&d, &d.detail, data)
		case 'H': save(&d, &d.hint, data)
		case 'W': save(&d, &d.where_, data)
		case 'q': save(&d, &d.internal_query, data)
		case 's': save(&d, &d.schema, data)
		case 't': save(&d, &d.table, data)
		case 'c': save(&d, &d.column, data)
		case 'd': save(&d, &d.data_type, data)
		case 'n': save(&d, &d.constraint, data)
		case 'F': save(&d, &d.file, data)
		case 'R': save(&d, &d.routine, data)
		case 'P', 'p', 'L':
			used: int
			n, ok := strconv.parse_int(value, 10, &used)
			if !ok || used != len(data) || n < 0 do r.bad = true
			if tag == 'P' do d.position = n
			if tag == 'p' do d.internal_position = n
			if tag == 'L' do d.line = n
		}
	}
	r.bad = true
	return
}
