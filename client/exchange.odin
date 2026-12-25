package client

import "core:strconv"
import "core:strings"
import p "../protocol"
import "../transport"

@(private)
RESULT_BUDGET :: 256*1024*1024

// The connection stays retired until the owner consumes the final ReadyForQuery.
// Deadline state belongs to the connection, result storage to the caller.
@(private)
start_exchange :: proc(c: ^Connection, prefix := -1) -> (failure: Error) {
	defer if failure != nil do publish_broken(c)
	c.broken = true
	context.allocator = c.allocator
	if !transport.arm(&c.socket, c.query_timeout) do return Failure.IO
	err: Error
	if prefix < 0 {
		err = send(c)
	} else if !transport.write_all(&c.socket, c.output[:prefix]) {
		err = Failure.IO
	}
	if err != nil {
		if transport.disarm(&c.socket) do return Failure.Timeout
		return err
	}
	mark_active(c)
	return nil
}

@(private)
end_exchange :: proc(c: ^Connection, err: Error) -> Error {
	defer finish_activity(c)
	if transport.disarm(&c.socket) {
		c.broken = true
		return Failure.Timeout
	}
	return err
}

@(private)
ready :: proc(c: ^Connection, r: p.Reader) -> Error {
	if len(r.data) != 1 || !strings.contains("ITE", string(r.data)) do return Failure.Protocol
	c.status = r.data[0]
	return nil
}

@(private)
command_tag :: proc(c: ^Connection, result: ^Result, r: ^p.Reader) -> Error {
	tag := p.read_string(r)
	if !p.done(r^) || tag == "" do return Failure.Protocol
	result.tag = strings.clone(tag, result.allocator)
	if i := strings.last_index_byte(tag, ' '); i >= 0 {
		result.rows_affected, _ = strconv.parse_i64(tag[i+1:], 10)
	}
	if tag == "DISCARD ALL" || strings.has_prefix(tag, "DEALLOCATE") {
		for &item in c.statements do item.valid = false
	}
	return nil
}

@(private)
Response :: struct {
	result: ^Result,
	collect, binary, any_format: bool,
	portal_limit: int,
	stream: ^Stream,
	described, no_data, complete: bool,
	columns: int,
	failure: Error,
}

// Consume one result. Frontend-specific code owns Sync and ReadyForQuery.
@(private)
consume :: proc(c: ^Connection, state: ^Response, kind: byte, r: ^p.Reader, budget: ^int) -> Error {
	if state.complete && kind != 'E' do return Failure.Protocol
	result := state.result
	switch kind {
	case '1', '2', '3':
		if state.described || state.no_data || !p.done(r^) do return Failure.Protocol
	case 'n':
		if state.described || state.no_data || !p.done(r^) do return Failure.Protocol
		state.no_data = true
	case 'I':
		if !p.done(r^) do return Failure.Protocol
		state.complete = true
	case 'T':
		if state.described || state.no_data do return Failure.Protocol
		state.described = true
		state.columns = p.read16(r)
		if state.collect {
			budget^ -= len(r.data) + size_of(Column)*state.columns
			if budget^ < 0 do return Failure.Result_Limit
		}
		describe(result if state.collect else nil, r, state.columns, state.binary, state.any_format) or_return
	case 'D':
		if !state.described do return Failure.Protocol
		stream := state.stream
		if !state.collect || stream != nil && stream.visit == nil {
			read_row(nil, r, state.columns) or_return
		} else if stream != nil {
			clear(&result.cells)
			read_row(result, r, state.columns, true) or_return
			stream.delivered += 1
			if !stream.visit(result.columns, result.cells[:], stream.data) do stream.visit = nil
		} else {
			budget^ -= len(r.data) + size_of(Cell)*len(result.columns)
			if budget^ < 0 do return Failure.Result_Limit
			read_row(result, r, state.columns) or_return
		}
	case 's':
		if state.portal_limit <= 0 || !state.described || result.rows != state.portal_limit || !p.done(r^) do return Failure.Protocol
		result.suspended = true
		state.complete = true
	case 'C':
		budget^ -= len(r.data)
		if budget^ < 0 do return Failure.Result_Limit
		command_tag(c, result, r) or_return
		state.complete = true
	case 'E':
		if state.failure != nil do return Failure.Protocol
		// Match libpq's error handling: discard partial buffered rows.
		if state.collect do reset_result(result)
		state.failure = exchange_error(c, r)
		if state.failure == Error(Failure.Protocol) do return Failure.Protocol
		state.complete = true
	case 'G', 'H', 'W':
		return Failure.Unsupported
	case:
		return Failure.Protocol
	}
	return nil
}

@(private)
exchange :: proc(c: ^Connection, result: ^Result, collect: bool, stream: ^Stream, binary: bool, portal_limit := -1) -> Error {
	state := Response{
		result = result, collect = collect, stream = stream, binary = binary,
		portal_limit = portal_limit, any_format = portal_limit >= 0,
	}
	budget := RESULT_BUDGET
	for {
		kind, r := receive(c) or_return
		response_frame(c, &state, kind, &r, &budget) or_return
		if kind == 'Z' {
			c.broken = false
			return state.failure
		}
	}
}

@(private)
response_frame :: proc(c: ^Connection, state: ^Response, kind: byte, r: ^p.Reader, budget: ^int) -> Error {
	switch kind {
	case 'N', 'A', 'S':
		return event(c, kind, r)
	case 'Z':
		if !state.complete do return Failure.Protocol
		return ready(c, r^)
	case:
		return consume(c, state, kind, r, budget)
	}
}
