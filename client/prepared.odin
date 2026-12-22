package client

import "core:strings"
import p "../protocol"

// Explicit names belong to the current session. Reserve the cache namespace.
@(private)
valid_name :: proc(name: string) -> bool {
	return name != "" && valid_sql(name) && !strings.has_prefix(name, "odin_pg_")
}

prepare :: proc(c: ^Connection, name, sql: string, oids: []u32 = nil) -> Error {
	if c == nil || c.broken do return Failure.State
	if !valid_name(name) || !valid_sql(sql) || len(oids) > 65535 do return Failure.Invalid_Parameter
	p.parse(&c.output, name, sql, oids)
	return statement_cycle(c, '1', nil)
}

describe_prepared :: proc(c: ^Connection, name: string) -> (Result, Error) {
	return describe_named(c, name, false)
}

@(private)
describe_named :: proc(c: ^Connection, name: string, portal: bool) -> (Result, Error) {
	if c == nil || c.broken do return {}, Failure.State
	if name == "" || !valid_sql(name) || !portal && !valid_name(name) do return {}, Failure.Invalid_Parameter
	p.statement(&c.output, 'D', name, portal)
	res := Result{allocator = context.allocator}
	if err := statement_cycle(c, 'T' if portal else 't', &res); err != nil {
		destroy(&res)
		return {}, err
	}
	return res, nil
}

close_prepared :: proc(c: ^Connection, name: string) -> Error {
	if c == nil || c.broken do return Failure.State
	if !valid_name(name) do return Failure.Invalid_Parameter
	p.statement(&c.output, 'C', name)
	return statement_cycle(c, '3', nil)
}

query_prepared :: proc(c: ^Connection, name: string, args: ..Param) -> (Result, Error) {
	return run_prepared(c, name, args, true, false)
}

query_prepared_binary :: proc(c: ^Connection, name: string, args: ..Param) -> (Result, Error) {
	return run_prepared(c, name, args, true, true)
}

exec_prepared :: proc(c: ^Connection, name: string, args: ..Param) -> (count: i64, err: Error) {
	result := run_prepared(c, name, args, false, false) or_return
	defer destroy(&result)
	return result.rows_affected, nil
}

@(private)
run_prepared :: proc(c: ^Connection, name: string, args: []Param, collect, binary: bool) -> (Result, Error) {
	if !valid_name(name) do return {}, Failure.Invalid_Parameter
	stmt := Statement{name = name, valid = true}
	return run(c, "", args, collect, binary = binary, prepared = &stmt)
}

@(private)
statement_cycle :: proc(c: ^Connection, expected: byte, result: ^Result) -> (err: Error) {
	p.empty(&c.output, 'S')
	start_exchange(c) or_return
	return end_exchange(c, read_statement(c, expected, result))
}

@(private)
read_statement :: proc(c: ^Connection, expected: byte, result: ^Result) -> Error {
	failure: Error
	want := expected
	for {
		kind, r := receive(c) or_return
		switch kind {
		case 'N', 'A', 'S':
			event(c, kind, &r) or_return
		case '1', '2', '3':
			if want != kind || !p.done(r) do return Failure.Protocol
			want = 'Z'
		case 't':
			if want != 't' do return Failure.Protocol
			n := p.read16(&r)
			if r.bad || len(r.data) != 4*n do return Failure.Protocol
			result.param_oids = make([]u32, n)
			for &oid in result.param_oids do oid = u32(p.read32(&r))
			want = 'T'
		case 'T', 'n':
			if want != 'T' do return Failure.Protocol
			if kind == 'T' {
				n := p.read16(&r)
				describe(result, &r, n, any_format = expected == 'T') or_return
			}
			if !p.done(r) do return Failure.Protocol
			want = 'Z'
		case 'E':
			if failure != nil do return Failure.Protocol
			failure = exchange_error(c, &r)
			if failure == Error(Failure.Protocol) do return Failure.Protocol
			want = 'Z'
		case 'Z':
			if want != 'Z' do return Failure.Protocol
			ready(c, r) or_return
			c.broken = false
			return failure
		case:
			return Failure.Protocol
		}
	}
}
