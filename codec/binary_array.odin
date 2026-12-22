package codec

import "base:runtime"
import "core:slice"
import p "../protocol"

// PostgreSQL's array.h limits MAXDIM to six. Subscripts are signed,
// and an upper bound one past the last index must fit into an int32.
MAX_DIMENSIONS :: 6

Dimension :: struct {
	length: i32,
	lower:  i32,
}

// A validated view borrows the wire bytes. Only dimensions[:rank] are used.
Binary_Array :: struct {
	element_oid: u32,
	rank, count: int,
	dimensions: [MAX_DIMENSIONS]Dimension,
	fields: []byte,
}

@(private)
array_count :: proc(dims: []Dimension) -> (int, bool) {
	if len(dims) == 0 do return 0, true
	if len(dims) > MAX_DIMENSIONS do return 0, false
	n: i64 = 1
	for d in dims {
		if d.length < 0 || i64(d.lower)+i64(d.length) > i64(max(i32)) do return 0, false
		n *= i64(d.length)
		if n > i64(max(i32)) do return 0, false
	}
	if n > 0x3fffffff / size_of(uintptr) do return 0, false
	return int(n), true
}

@(private)
array_header :: proc(b: ^p.Buffer, elem: u32, dims: []Dimension, has_null: bool) {
	p.put32(b, len(dims))
	p.put32(b, 1 if has_null else 0)
	p.put32(b, int(elem))
	for d in dims {
		p.put32(b, int(d.length))
		p.put32(b, int(d.lower))
	}
}

@(private)
flat_header :: proc(b: ^p.Buffer, elem: u32, n: int, has_null: bool) -> bool {
	if n > int(max(i32)) do return false
	dims := [1]Dimension{{i32(n), 1}}
	array_header(b, elem, dims[:1 if n > 0 else 0], has_null)
	return true
}

// Pack borrowed, already-encoded fields in row-major order. The returned
// Binary owns its bytes. Release it with free_binary and the same allocator.
encode_array :: proc(oid, element_oid: u32, dims: []Dimension, values: []Binary, allocator := context.allocator) -> (out: Binary, ok: bool) {
	n := array_count(dims) or_return
	if oid == 0 || element_oid == 0 || n != len(values) do return
	size := 12 + 8*len(dims)
	has_null := false
	for field in values {
		if field.oid != element_oid && !(field.is_null && field.oid == 0) do return
		has_null = has_null || field.is_null
		extra := 0 if field.is_null else len(field.data)
		if extra > 0x3fffffff-size-4 do return
		size += 4+extra
	}
	out.data = make([]byte, size, allocator)
	b := slice.into_dynamic(out.data)
	array_header(&b, element_oid, dims, has_null)
	for field in values {
		if field.is_null {
			p.put32(&b, -1)
		} else {
			p.put32(&b, len(field.data))
			append(&b, ..field.data)
		}
	}
	out.oid = oid
	assert(len(b) == size)
	return out, true
}

// Check field lengths before exposing a view or allocating typed output.
// array_recv and ArrayCheckBounds in PostgreSQL define the shape checks.
decode_array :: proc(data: []byte) -> (view: Binary_Array, ok: bool) {
	r := p.Reader{data = data}
	rank := p.read32(&r)
	flags := p.read32(&r)
	elem := u32(p.read32(&r))
	if r.bad || rank < 0 || rank > MAX_DIMENSIONS || flags < 0 || flags > 1 || elem == 0 do return
	view.element_oid, view.rank = elem, rank
	for &d in view.dimensions[:rank] {
		d.length = i32(p.read32(&r))
		d.lower = i32(p.read32(&r))
	}
	if r.bad do return {}, false
	count, valid := array_count(view.dimensions[:rank])
	if !valid || count > len(r.data)/4 do return {}, false
	view.count, view.fields = count, r.data
	for _ in 0..<count {
		_, is_null := p.read_field(&r)
		if r.bad || is_null && flags == 0 do return {}, false
	}
	if !p.done(r) do return {}, false
	return view, true
}

// A cursor is a cheap copy of the position in a validated, borrowed array.
Array_Iterator :: struct {
	element_oid: u32,
	reader: p.Reader,
}

elements :: proc(view: Binary_Array) -> Array_Iterator {
	return {view.element_oid, {data = view.fields}}
}

next_element :: proc(it: ^Array_Iterator) -> (field: Binary, ok: bool) {
	if it.reader.bad || len(it.reader.data) == 0 do return
	field.oid = it.element_oid
	field.data, field.is_null = p.read_field(&it.reader)
	return field, !it.reader.bad
}

// The simple slice types lack subscript metadata. Reject shapes they
// cannot represent instead of silently flattening or rebasing them.
@(private)
decode_flat :: proc(oid: u32, data: []byte, allocator: runtime.Allocator) -> (value: Value, ok: bool) {
	view := decode_array(data) or_return
	if view.rank > 1 || view.rank == 1 && view.dimensions[0].lower != 1 do return
	it := elements(view)
	if oid == INT8_ARRAY {
		if view.element_oid != INT8 || len(view.fields) != 12*view.count do return
		values := make([]i64, view.count, allocator)
		for &item in values {
			field, valid := next_element(&it)
			if !valid || len(field.data) != 8 {
				delete(values, allocator)
				return nil, false
			}
			item = i64(p.load_integer(field.data))
		}
		return values, true
	}
	if view.element_oid != TEXT do return
	values := make(Text_Array, view.count, allocator)
	for &item in values {
		field, _ := next_element(&it)
		item = {string(field.data), field.is_null}
	}
	return values, true
}
