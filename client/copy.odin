package client

import p "../protocol"

// The source owns each chunk through the next call. An empty chunk ends input.
// Sink slices are valid only until the callback returns.
Copy_Source :: #type proc(data: rawptr) -> ([]byte, Error)
Copy_Sink :: #type proc(chunk: []byte, data: rawptr) -> Error

copy_in :: proc(target: Executor, sql: string, source: Copy_Source, data: rawptr = nil) -> (i64, Error) {
	if source == nil do return 0, Failure.Invalid_Parameter
	return copy_transfer(target, sql, source, nil, data)
}

copy_out :: proc(target: Executor, sql: string, sink: Copy_Sink, data: rawptr = nil) -> (i64, Error) {
	if sink == nil do return 0, Failure.Invalid_Parameter
	return copy_transfer(target, sql, nil, sink, data)
}

@(private)
copy_transfer :: proc(target: Executor, sql: string, source: Copy_Source, sink: Copy_Sink, data: rawptr) -> (i64, Error) {
	c, lease_err := borrow(target)
	if lease_err != nil do return 0, lease_err
	defer return_lease(target, c)
	defer clear(&c.output)
	if err := build_query(&c.output, sql, nil, nil); err != nil do return 0, err
	// PostgreSQL ignores this Sync during COPY IN. COPY OUT and errors
	// before entering copy mode can finish without a second write.
	p.empty(&c.output, 'S')
	if err := start_exchange(c); err != nil do return 0, err
	count, failure := copy_cycle(c, source, sink, data)
	err := end_exchange(c, failure)
	if err != nil do return 0, err
	return count, nil
}

@(private)
send_copy :: proc(c: ^Connection, source: Copy_Source, data: rawptr, local: ^Error) -> Error {
	b := &c.output
	if source == nil do local^ = Failure.Invalid_Parameter
	for local^ == nil {
		chunk, err := source(data)
		local^ = err
		if err != nil || len(chunk) == 0 do break
		// Cap the reusable output buffer even for a very large caller slice.
		for rest := chunk; len(rest) > 0; {
			n := min(65536, len(rest))
			if len(b)+n > 65536 do send(c) or_return
			pos := p.begin(b, 'd')
			append(b, ..rest[:n])
			p.finish(b, pos)
			rest = rest[n:]
		}
	}
	if local^ == nil {
		p.empty(b, 'c')
	} else {
		// Never include user data or a local error in server logs.
		clear(b)
		p.cstring_message(b, 'f', "client aborted COPY")
	}
	return nil
}

@(private)
copy_cycle :: proc(c: ^Connection, source: Copy_Source, sink: Copy_Sink, data: rawptr) -> (count: i64, err: Error) {
	result := Result{allocator = context.allocator}
	defer destroy(&result)
	state := Response{result = &result}
	budget := RESULT_BUDGET
	local: Error
	direction: byte
	done := false
	for {
		kind, r := receive(c) or_return
		switch kind {
		case 'N', 'A', 'S':
			event(c, kind, &r) or_return
		case 'G', 'H':
			if direction != 0 || state.complete || state.described do return 0, Failure.Protocol
			_, _ = p.copy_response(&r)
			if !p.done(r) do return 0, Failure.Protocol
			direction = kind
			if kind == 'G' {
				send_copy(c, source, data, &local) or_return
				p.empty(&c.output, 'S')
				send(c) or_return
				done = true
			} else if sink == nil {
				local = Failure.Invalid_Parameter
			}
		case 'd':
			if direction != 'H' || done || state.complete do return 0, Failure.Protocol
			// A stopped consumer still drains to ReadyForQuery for safe reuse.
			if local == nil do local = sink(r.data, data)
		case 'c':
			if direction != 'H' || done || state.complete || !p.done(r) do return 0, Failure.Protocol
			done = true
		case 'Z':
			if !state.complete do return 0, Failure.Protocol
			ready(c, r) or_return
			c.broken = false
			if local != nil do return 0, local
			if state.failure != nil do return 0, state.failure
			if direction == 0 do return 0, Failure.Invalid_Parameter
			return result.rows_affected, nil
		case:
			if direction != 0 && kind != 'E' && (kind != 'C' || !done) do return 0, Failure.Protocol
			consume(c, &state, kind, &r, &budget) or_return
		}
	}
}
