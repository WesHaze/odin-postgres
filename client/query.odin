package client

import "core:encoding/hex"
import "core:encoding/json"
import "core:encoding/uuid"
import "core:fmt"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:time"
import p "../protocol"
import "../transport"

// A nil Param denotes SQL NULL. Byte slices use PostgreSQL's hex bytea format.
Param :: union {
	string, bool, int, i16, i32, i64, f32, f64, []byte,
	UUID, Date, Timestamp, Timestamp_TZ, Decimal, JSON, []i64, Text_Array,
}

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
	blocks:        [dynamic][]byte,
	unused:        []byte,
	arrays:        [dynamic][]Cell,
	integers:      [dynamic][]i64,
	rows:          int,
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
	case UUID:
		text = uuid.to_string_buffer(v, buf[:])
	case Date:
		raw := fmt.bprintf(buf[:], "%04d-%02d-%02d", v.year, v.month, v.day)
		if _, ok := parse_date(raw); !ok do return Failure.Invalid_Parameter
		text = raw
	case Timestamp:
		raw, ok := write_stamp(buf[:], v)
		if !ok do return Failure.Invalid_Parameter
		text = raw
	case Timestamp_TZ:
		dt, valid := time.time_to_datetime(v)
		if !valid do return Failure.Invalid_Parameter
		raw, ok := write_stamp(buf[:], dt)
		if !ok do return Failure.Invalid_Parameter
		buf[len(raw)] = 'Z'
		text = string(buf[:len(raw)+1])
	case Decimal:
		if !valid_decimal(v.text) do return Failure.Invalid_Parameter
		text = v.text
	case JSON:
		text = v.text
		if !json.is_valid(transmute([]byte)text, .JSON) do return Failure.Invalid_Parameter
	case []i64:
		a: strings.Builder
		defer strings.builder_destroy(&a)
		strings.write_byte(&a, '{')
		for n, i in v {
			if i != 0 do strings.write_byte(&a, ',')
			strings.write_string(&a, strconv.write_int(buf[:], n, 10))
		}
		strings.write_byte(&a, '}')
		return bind_value(b, strings.to_string(a))
	case Text_Array:
		a: strings.Builder
		defer strings.builder_destroy(&a)
		strings.write_byte(&a, '{')
		for cell, i in v {
			if i != 0 do strings.write_byte(&a, ',')
			if cell.is_null {
				strings.write_string(&a, "NULL")
				continue
			}
			strings.write_byte(&a, '"')
			for j in 0..<len(cell.text) {
				ch := cell.text[j]
				if ch == 92 || ch == '"' do strings.write_byte(&a, 92)
				strings.write_byte(&a, ch)
			}
			strings.write_byte(&a, '"')
		}
		strings.write_byte(&a, '}')
		return bind_value(b, strings.to_string(a))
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

// One unnamed portal, optional named statement, all values in text format.
@(private)
prepare :: proc(b: ^p.Buffer, sql: string, args: []Param, stmt: ^Statement) -> Error {
	if len(args) > 65535 || len(sql) > 64*1024*1024 || strings.index_byte(sql, 0) >= 0 do return Failure.Invalid_Parameter
	name := ""
	if stmt != nil {
		name = stmt.name
		if !stmt.valid {
			// Close is a no-op if the server no longer has this name.
			close := p.begin(b, 'C')
			append(b, 'S')
			p.put_string(b, name)
			p.finish(b, close)
		}
	}
	if stmt == nil || !stmt.valid {
		parse := p.begin(b, 'P')
		p.put_string(b, name)
		p.put_string(b, sql)
		p.put16(b, 0)
		p.finish(b, parse)
	}
	pos := p.begin(b, 'B')
	append(b, 0)
	p.put_string(b, name)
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
		name, oid := p.read_column(r)
		if r.bad do return Failure.Protocol
		col.name = strings.clone(name)
		col.oid = oid
	}
	if !p.done(r^) do return Failure.Protocol
	return nil
}

@(private)
read_row :: proc(res: ^Result, r: ^p.Reader, borrow := false) -> Error {
	if !borrow {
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
	if n != len(res.columns) || n > len(r.data)/4 do return Failure.Protocol
	for _ in 0..<n {
		data, is_null := p.read_field(r)
		if r.bad do return Failure.Protocol
		append(&res.cells, Cell{string(data), is_null})
	}
	if !p.done(r^) do return Failure.Protocol
	res.rows += 1
	return nil
}

// Leave broken set unless the server confirms the end of the extended query cycle.
@(private)
exchange :: proc(c: ^Connection, result: ^Result, collect: bool, stream: ^Stream) -> Error {
	c.broken = true
	send(c) or_return
	mark_active(c)
	failure: Error
	complete := false
	budget := 256*1024*1024
	for {
		kind, r := receive(c) or_return
		switch kind {
		case '1', '2', '3', 'n':
			if !p.done(r) do return Failure.Protocol
		case 'N', 'A', 'S':
		case 'I':
			if complete || !p.done(r) do return Failure.Protocol
			complete = true
		case 'T':
			if collect do describe(result, &r) or_return
		case 'D':
			if stream != nil {
				if stream.visit == nil do continue
				clear(&result.cells)
				read_row(result, &r, true) or_return
				stream.delivered += 1
				if !stream.visit(result.columns, result.cells[:], stream.data) do stream.visit = nil
			} else if collect {
				budget -= len(r.data) + size_of(Cell)*len(result.columns)
				if budget < 0 do return Failure.Result_Limit
				read_row(result, &r) or_return
			}
		case 'C':
			tag := p.read_string(&r)
			if complete || !p.done(r) || tag == "" do return Failure.Protocol
			complete = true
			result.tag = strings.clone(tag)
			if i := strings.last_index_byte(tag, ' '); i >= 0 {
				result.rows_affected, _ = strconv.parse_i64(tag[i+1:], 10)
			}
		case 'E':
			failure = server_error(&r)
			if failure == Error(Failure.Protocol) do return Failure.Protocol
			complete = true
		case 'Z':
			if !complete do return Failure.Protocol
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
run :: proc(c: ^Connection, sql: string, args: []Param, collect: bool, stream: ^Stream = nil) -> (Result, Error) {
	if c == nil || c.broken do return {}, Failure.State
	defer clear(&c.output)
	stmt := select_statement(c, sql, len(args))
	if err := prepare(&c.output, sql, args, stmt); err != nil do return {}, err
	result := Result{allocator = context.allocator}
	if c.query_timeout > 0 {
		context.allocator = c.allocator
		if !transport.arm(&c.socket, c.query_timeout) {
			c.broken = true
			return {}, Failure.IO
		}
	}
	err := exchange(c, &result, collect, stream)
	finish_activity(c, err)
	if transport.disarm(&c.socket) {
		c.broken = true
		err = Failure.Timeout
	}
	if stmt != nil do stmt.valid = err == nil
	if result.tag == "DISCARD ALL" || strings.has_prefix(result.tag, "DEALLOCATE") {
		for &item in c.statements do item.valid = false
	}
	if err != nil {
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
