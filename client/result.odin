package client

import "core:mem"
import "../codec"
import "core:strings"
import p "../protocol"

Column :: p.Column
Format :: p.Format

Cell :: codec.Cell

Result :: struct {
	param_oids:    []u32,
	columns:       []Column,
	cells:         [dynamic]Cell,
	decoded:       [dynamic][]byte,
	blocks:        [dynamic][]byte,
	unused:        []byte,
	arrays:        [dynamic][]Cell,
	integers:      [dynamic][]i64,
	rows:          int,
	suspended:     bool,
	tag:           string,
	rows_affected: i64,
	allocator:     mem.Allocator,
}

destroy :: proc(result: ^Result) {
	if result.allocator.procedure == nil do return
	context.allocator = result.allocator
	for col in result.columns do delete(col.name)
	for block in result.blocks do delete(block)
	delete(result.blocks)
	for a in result.arrays do delete(a)
	for a in result.integers do delete(a)
	delete(result.arrays)
	delete(result.integers)
	for data in result.decoded do delete(data)
	delete(result.decoded)
	delete(result.param_oids)
	delete(result.columns)
	delete(result.cells)
	delete(result.tag)
	result^ = {}
}

@(private)
reset_result :: proc(result: ^Result) {
	allocator := result.allocator
	destroy(result)
	result.allocator = allocator
}

row :: proc(result: ^Result, i: int) -> []Cell {
	if i < 0 || i >= result.rows do return nil
	n := len(result.columns)
	return result.cells[i*n:][:n]
}

// A nil result still validates the full frame for exec and discarded rows.
@(private)
describe :: proc(res: ^Result, r: ^p.Reader, n: int, binary := false, any_format := false) -> Error {
	if r.bad || n > len(r.data)/19 do return Failure.Protocol
	if res != nil do res.columns = make([]Column, n)
	for i in 0..<n {
		field := p.column(r)
		if r.bad || !any_format && (field.format == .Binary) != binary do return Failure.Protocol
		if res != nil {
			field.name = strings.clone(field.name, res.allocator)
			res.columns[i] = field
		}
	}
	if !p.done(r^) do return Failure.Protocol
	return nil
}

@(private)
read_row :: proc(res: ^Result, r: ^p.Reader, columns: int, borrow := false) -> Error {
	if res != nil && !borrow {
		// Copy the entire payload once. Never move a block after publishing cell views.
		size := len(r.data)
		if len(res.unused) < size {
			capacity := 512 if len(res.blocks) == 0 else 16384
			res.unused = make([]byte, max(size, capacity))
			append(&res.blocks, res.unused)
		}
		copy(res.unused, r.data)
		r.data = res.unused[:size]
		res.unused = res.unused[size:]
	}
	n := p.read16(r)
	if r.bad || n != columns || n > len(r.data)/4 do return Failure.Protocol
	for _ in 0..<n {
		data, is_null := p.read_field(r)
		if r.bad do return Failure.Protocol
		if res != nil do append(&res.cells, Cell{string(data), is_null})
	}
	if !p.done(r^) do return Failure.Protocol
	if res != nil do res.rows += 1
	return nil
}
