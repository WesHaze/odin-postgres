package client

import "core:encoding/hex"
import "core:fmt"
import "core:mem"
import "core:strconv"
import "core:strings"
import p "../protocol"

// A nil Param denotes SQL NULL. Byte slices use PostgreSQL's hex bytea format.
Param :: union {string, bool, int, i16, i32, i64, f32, f64, []byte}

Column :: struct {
	name: string,
	oid:  u32,
}

Cell :: struct {
	text:    string,
	is_null: bool,
}

Result :: struct {
	columns:       []Column,
	cells:         [dynamic]Cell,
	decoded:       [dynamic][]byte,
	rows:          int,
	tag:           string,
	rows_affected: i64,
	allocator:     mem.Allocator,
}

destroy :: proc(result: ^Result) {
	if result.allocator.procedure == nil do return
	context.allocator = result.allocator
	for col in result.columns do delete(col.name)
	for cell in result.cells do delete(cell.text)
	for data in result.decoded do delete(data)
	delete(result.decoded)
	delete(result.columns)
	delete(result.cells)
	delete(result.tag)
	result^ = {}
}

row :: proc(result: ^Result, i: int) -> []Cell {
	if i < 0 || i >= result.rows do return nil
	n := len(result.columns)
	return result.cells[i*n:][:n]
}

@(private)
bind_value :: proc(b: ^p.Buffer, value: Param) -> Error {
	buf: [128]byte
	text: string
	switch v in value {
	case nil:
		p.put32(b, -1)
		return nil
	case string:
		if strings.index_byte(v, 0) >= 0 do return Failure.Invalid_Parameter
		text = v
	case []byte:
		if len(v) > 32*1024*1024 do return Failure.Invalid_Parameter
		encoded := hex.encode(v)
		defer delete(encoded)
		p.put32(b, 2+len(encoded))
		append(b, 92, 'x')
		append(b, ..encoded)
		return nil
	case bool:
		text = "true" if v else "false"
	case f32:
		text = strconv.write_float(buf[:], f64(v), 'g', -1, 32)
	case f64:
		text = strconv.write_float(buf[:], v, 'g', -1, 64)
	case int, i16, i32, i64:
		text = fmt.bprintf(buf[:], "%v", v)
	}
	if len(text) > 64*1024*1024 do return Failure.Invalid_Parameter
	p.put32(b, len(text))
	append(b, ..transmute([]byte)text)
	return nil
}

// One unnamed statement and portal, all values in text format.
@(private)
prepare :: proc(b: ^p.Buffer, sql: string, args: []Param) -> Error {
	if len(args) > 65535 || len(sql) > 64*1024*1024 || strings.index_byte(sql, 0) >= 0 do return Failure.Invalid_Parameter
	pos := p.begin(b, 'P')
	append(b, 0)
	p.put_string(b, sql)
	p.put16(b, 0)
	p.finish(b, pos)
	pos = p.begin(b, 'B')
	append(b, 0, 0)
	p.put16(b, 0)
	p.put16(b, len(args))
	for arg in args {
		bind_value(b, arg) or_return
		if len(b) > 128*1024*1024 do return Failure.Invalid_Parameter
	}
	p.put16(b, 0)
	p.finish(b, pos)
	pos = p.begin(b, 'D')
	append(b, 'P', 0)
	p.finish(b, pos)
	pos = p.begin(b, 'E')
	append(b, 0)
	p.put32(b, 0)
	p.finish(b, pos)
	pos = p.begin(b, 'S')
	p.finish(b, pos)
	return nil
}

@(private)
describe :: proc(res: ^Result, r: ^p.Reader) -> Error {
	n := p.read16(r)
	if n > len(r.data)/19 || len(res.columns) != 0 do return Failure.Protocol
	res.columns = make([]Column, n)
	for &col in res.columns {
		col.name = strings.clone(p.read_string(r))
		p.take(r, 6)
		col.oid = u32(p.read32(r))
		p.take(r, 6)
		if p.read16(r) != 0 do return Failure.Protocol
	}
	if !p.done(r^) do return Failure.Protocol
	return nil
}

@(private)
read_row :: proc(res: ^Result, r: ^p.Reader) -> Error {
	n := p.read16(r)
	if n != len(res.columns) || n > len(r.data)/4 do return Failure.Protocol
	for _ in 0..<n {
		size := p.read32(r)
		cell := Cell{is_null = size == -1}
		if !cell.is_null {
			data := p.take(r, size)
			if r.bad do return Failure.Protocol
			cell.text = strings.clone(string(data))
		}
		append(&res.cells, cell)
	}
	if !p.done(r^) do return Failure.Protocol
	res.rows += 1
	return nil
}

// Leave broken set unless the server confirms the end of the extended query cycle.
@(private)
exchange :: proc(c: ^Connection, result: ^Result, collect: bool) -> Error {
	c.broken = true
	send(c) or_return
	failure: Error
	budget := 256*1024*1024
	for {
		kind, r := receive(c) or_return
		switch kind {
		case '1', '2', 'n', 'I', 'N', 'A', 'S':
		case 'T':
			if collect do describe(result, &r) or_return
		case 'D':
			if collect {
				budget -= len(r.data) + size_of(Cell)*len(result.columns)
				if budget < 0 do return Failure.Result_Limit
				read_row(result, &r) or_return
			}
		case 'C':
			tag := p.read_string(&r)
			if !p.done(r) || result.tag != "" do return Failure.Protocol
			result.tag = strings.clone(tag)
			if i := strings.last_index_byte(tag, ' '); i >= 0 {
				result.rows_affected, _ = strconv.parse_i64(tag[i+1:], 10)
			}
		case 'E':
			failure = server_error(&r)
		case 'Z':
			if len(r.data) != 1 || !strings.contains("ITE", string(r.data)) do return Failure.Protocol
			c.status = r.data[0]
			c.broken = false
			return failure
		case 'G', 'H', 'W':
			return Failure.Unsupported
		case:
			return Failure.Protocol
		}
	}
}

@(private)
run :: proc(c: ^Connection, sql: string, args: []Param, collect: bool) -> (Result, Error) {
	if c == nil || c.broken do return {}, Failure.State
	defer clear(&c.output)
	if err := prepare(&c.output, sql, args); err != nil do return {}, err
	result := Result{allocator = context.allocator}
	if err := exchange(c, &result, collect); err != nil {
		destroy(&result)
		return {}, err
	}
	return result, nil
}

query_connection :: proc(c: ^Connection, sql: string, args: ..Param) -> (Result, Error) {
	return run(c, sql, args, true)
}

exec_connection :: proc(c: ^Connection, sql: string, args: ..Param) -> (count: i64, err: Error) {
	result := run(c, sql, args, false) or_return
	defer destroy(&result)
	return result.rows_affected, nil
}
