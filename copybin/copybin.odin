package copybin

import "base:runtime"
import p "../protocol"
import c "../codec"

SIGNATURE :: [11]byte{'P', 'G', 'C', 'O', 'P', 'Y', 10, 255, 13, 10, 0}
MAX_BUFFER :: 64*1024*1024

// Appenders write into the caller-owned dynamic buffer.
append_header :: proc(b: ^[dynamic]byte) {
	signature := SIGNATURE
	append(b, ..signature[:])
	p.put_integer(b, 0, 4)
	p.put_integer(b, 0, 4)
}

append_row :: proc(b: ^[dynamic]byte, fields: []c.Binary) -> bool {
	if len(fields) > 32767 do return false
	for field in fields do if !field.is_null && len(field.data) > int(max(i32)) do return false
	p.put_integer(b, u64(len(fields)), 2)
	for field in fields {
		if field.is_null {
			p.put_integer(b, 0xffffffff, 4)
		} else {
			p.put_integer(b, u64(len(field.data)), 4)
			append(b, ..field.data)
		}
	}
	return true
}

append_footer :: proc(b: ^[dynamic]byte) {
	p.put_integer(b, 65535, 2)
}

Status :: enum {Need_More, Row, Done, Invalid}
Decoder :: struct {
	allocator: runtime.Allocator,
	buffer: [dynamic]byte,
	fields: [dynamic]c.Binary,
	offset: int,
	columns, pos, checked: int,
	width_known: bool,
	header: bool,
	done: bool,
	bad: bool,
}

// Set columns to enforce a schema, or infer the width from the first row.
init :: proc(allocator := context.allocator, columns := -1) -> Decoder {
	return {
		allocator = allocator,
		buffer = make([dynamic]byte, allocator),
		fields = make([dynamic]c.Binary, allocator),
		columns = columns, width_known = columns >= 0,
		bad = columns < -1 || columns > 32767,
	}
}

destroy :: proc(d: ^Decoder) {
	delete(d.buffer)
	delete(d.fields)
	d^ = {}
}

// Row and field slices returned by next borrow the decoder and expire on feed,
// next, or destroy. OIDs are not carried by the COPY wire format.
feed :: proc(d: ^Decoder, chunk: []byte) -> bool {
	if d.bad || d.done && len(chunk) > 0 {
		d.bad = true
		return false
	}
	remaining := len(d.buffer)-d.offset
	if len(chunk) > MAX_BUFFER-remaining {
		d.bad = true
		return false
	}
	if d.offset > 0 {
		copy(d.buffer[:remaining], d.buffer[d.offset:])
		resize(&d.buffer, remaining)
		d.offset = 0
	}
	append(&d.buffer, ..chunk)
	return true
}

next :: proc(d: ^Decoder) -> (Status, []c.Binary) {
	if d.bad do return .Invalid, nil
	if d.done do return .Done, nil
	data := d.buffer[d.offset:]
	if !d.header {
		if len(data) < 19 do return .Need_More, nil
		signature := SIGNATURE
		for i in 0..<11 {
			if data[i] != signature[i] {
				d.bad = true
				return .Invalid, nil
			}
		}
		flags := u32(p.load_integer(data[11:15]))
		ext := i32(u32(p.load_integer(data[15:19])))
		if flags & 0xffff0000 != 0 || ext < 0 || int(ext) > MAX_BUFFER-19 {
			d.bad = true
			return .Invalid, nil
		}
		if len(data) < 19+int(ext) do return .Need_More, nil
		d.offset += 19+int(ext)
		d.header = true
		data = d.buffer[d.offset:]
	}
	if len(data) < 2 do return .Need_More, nil
	count := i16(u16(p.load_integer(data[:2])))
	if count == -1 {
		if len(data) != 2 {
			d.bad = true
			return .Invalid, nil
		}
		d.offset += 2
		d.done = true
		return .Done, nil
	}
	if count < 0 || d.width_known && int(count) != d.columns {
		d.bad = true
		return .Invalid, nil
	}
	d.columns, d.width_known = int(count), true
	// Keep byte offsets relative to the start of this row. feed may move
	// the buffer between calls. Each field header is checked exactly once,
	// even when a wide row arrives one byte at a time.
	if d.pos == 0 do d.pos = 2
	for d.checked < d.columns {
		if len(data)-d.pos < 4 do return .Need_More, nil
		n := int(i32(u32(p.load_integer(data[d.pos:d.pos+4]))))
		d.pos += 4
		if n < -1 || n > MAX_BUFFER-d.pos {
			d.bad = true
			return .Invalid, nil
		}
		if n > 0 do d.pos += n
		d.checked += 1
		if d.pos > MAX_BUFFER-4*(d.columns-d.checked) {
			d.bad = true
			return .Invalid, nil
		}
	}
	if len(data) < d.pos do return .Need_More, nil

	// Materialize borrowed views only after the row is complete and stable.
	clear(&d.fields)
	r := p.Reader{data = data[2:d.pos]}
	for _ in 0..<d.columns {
		value, null := p.read_field(&r)
		append(&d.fields, c.Binary{data = value, is_null = null})
	}
	d.offset += d.pos
	d.pos, d.checked = 0, 0
	return .Row, d.fields[:]
}
