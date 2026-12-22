package client

import "core:strings"
import p "../protocol"

@(private)
valid_sql :: proc(sql: string) -> bool {
	return len(sql) <= p.MAX_PAYLOAD && strings.index_byte(sql, 0) < 0
}

@(private)
build_query :: proc(b: ^p.Buffer, sql: string, args: []Param, stmt: ^Statement, binary := false) -> Error {
	if len(args) > 65535 || !valid_sql(sql) do return Failure.Invalid_Parameter
	name := ""
	if stmt != nil {
		name = stmt.name
		if !stmt.valid do p.statement(b, 'C', name)
	}
	typed := has_binary(args)
	if stmt == nil || !stmt.valid {
		oids: []u32
		if typed {
			oids = make([]u32, len(args))
			for arg, i in args {
				if v, ok := arg.(Binary); ok do oids[i] = v.oid
			}
		}
		defer delete(oids)
		p.parse(b, name, sql, oids)
	}
	build_bind(b, "", name, args, typed, binary) or_return
	p.execute_portal(b)
	return nil
}

@(private)
run :: proc(c: ^Connection, sql: string, args: []Param, collect: bool, stream: ^Stream = nil, binary := false, prepared: ^Statement = nil) -> (Result, Error) {
	if c == nil || c.broken do return {}, Failure.State
	defer clear(&c.output)
	stmt := prepared
	if stmt == nil && !has_binary(args) do stmt = select_statement(c, sql, len(args))
	if err := build_query(&c.output, sql, args, stmt, binary); err != nil do return {}, err
	p.empty(&c.output, 'S')
	if err := start_exchange(c); err != nil do return {}, err
	result := Result{allocator = context.allocator}
	err := end_exchange(c, exchange(c, &result, collect, stream, binary))
	if stmt != nil && stmt != prepared && result.tag != "DISCARD ALL" && !strings.has_prefix(result.tag, "DEALLOCATE") {
		stmt.valid = err == nil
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
