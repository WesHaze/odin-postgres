package client

import p "../protocol"

// A named portal belongs to the current transaction. Bind captures parameters
// and the output format on the server without starting execution.
bind_portal :: proc(c: ^Connection, portal, prepared: string, args: []Param = nil, binary := false) -> Error {
	if c == nil || c.broken || c.status != 'T' do return Failure.State
	if portal == "" || !valid_sql(portal) || !valid_name(prepared) || len(args) > 65535 do return Failure.Invalid_Parameter
	defer clear(&c.output)
	build_bind(&c.output, portal, prepared, args, has_binary(args), binary) or_return
	return statement_cycle(c, '2', nil)
}

// Describing a portal returns its actual output formats. It does not execute
// the query or advance its position.
describe_portal :: proc(c: ^Connection, name: string) -> (Result, Error) {
	return describe_named(c, name, true)
}

// A positive limit permits PortalSuspended. Call again while suspended, even
// if a page contained exactly the expected number of rows. Zero runs to EOF.
fetch_portal :: proc(c: ^Connection, name: string, limit: int = 0) -> (Result, Error) {
	if c == nil || c.broken || c.status != 'T' do return {}, Failure.State
	if name == "" || !valid_sql(name) || limit < 0 || limit > int(max(i32)) do return {}, Failure.Invalid_Parameter
	p.execute_portal(&c.output, name, limit)
	p.empty(&c.output, 'S')
	if err := start_exchange(c); err != nil do return {}, err
	result := Result{allocator = context.allocator}
	err := end_exchange(c, exchange(c, &result, true, nil, false, portal_limit = limit))
	if err != nil {
		destroy(&result)
		return {}, err
	}
	return result, nil
}

close_portal :: proc(c: ^Connection, name: string) -> Error {
	if c == nil || c.broken do return Failure.State
	if name == "" || !valid_sql(name) do return Failure.Invalid_Parameter
	p.statement(&c.output, 'C', name, portal = true)
	return statement_cycle(c, '3', nil)
}
