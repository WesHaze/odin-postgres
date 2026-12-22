package client

import p "../protocol"
import "../transport"

Command :: struct {
	sql, prepared: string,
	args: []Param,
	sync_after: bool,
	binary: bool,
}

Outcome :: struct {
	result: Result,
	err: Error,
}

destroy_outcomes :: proc(items: []Outcome) {
	if len(items) == 0 do return
	allocator := items[0].result.allocator
	for &item in items do destroy(&item.result)
	delete(items, allocator)
}

// Sync ends an implicit transaction. Commands after a failure up to Sync are
// skipped, even when the error comes from a different transport window.
@(private)
boundary :: proc(commands: []Command, i: int, batch_mode: bool) -> bool {
	return batch_mode || commands[i].sync_after || i == len(commands)-1
}

pipeline :: proc(target: Executor, commands: []Command) -> ([]Outcome, Error) {
	return run_many(target, commands, false)
}

// Independent Sync points keep subsequent commands eligible after an error.
batch :: proc(target: Executor, commands: []Command) -> ([]Outcome, Error) {
	return run_many(target, commands, true)
}

@(private)
Window :: struct {
	end: int,
	limit: int,
}

@(private)
run_many :: proc(target: Executor, commands: []Command, batch_mode: bool) -> ([]Outcome, Error) {
	c, lease_err := borrow(target)
	if lease_err != nil do return nil, lease_err
	defer return_lease(target, c)
	if len(commands) == 0 do return nil, nil
	if len(commands) > 65535 do return nil, Failure.Invalid_Parameter
	if len(commands) > RESULT_BUDGET/size_of(Outcome) do return nil, Failure.Result_Limit
	b := &c.output
	defer clear(b)
	windows: [dynamic]Window
	defer delete(windows)
	// Validate the full submission locally before writing any bytes. Bound
	// outstanding sends so a server blocked writing rows can make progress.
	start := 0
	for cmd, i in commands {
		before := len(b)
		stmt: ^Statement
		named: Statement
		if cmd.prepared != "" {
			if _, pooled := target.(^Pool); pooled do return nil, Failure.State
			if cmd.sql != "" || !valid_name(cmd.prepared) do return nil, Failure.Invalid_Parameter
			named = {name = cmd.prepared, valid = true}
			stmt = &named
		}
		if err := build_query(b, cmd.sql, cmd.args, stmt, cmd.binary); err != nil do return nil, err
		if len(b) > 128*1024*1024 do return nil, Failure.Invalid_Parameter
		if before > start && len(b)-start > 8192 {
			if !boundary(commands, i-1, batch_mode) {
				// Insert a Flush before the next Parse. Do not introduce a Sync.
				resize(b, len(b)+5)
				copy(b[before+5:], b[before:len(b)-5])
				copy(b[before:before+5], transmute([]byte)string("H\x00\x00\x00\x04"))
				before += 5
			}
			append(&windows, Window{before, i})
			start = before
		}
		if boundary(commands, i, batch_mode) do p.empty(b, 'S')
	}
	append(&windows, Window{len(b), len(commands)})
	items := make([]Outcome, len(commands))
	for &item in items do item.result.allocator = context.allocator
	err := start_exchange(c, windows[0].end)
	if err == nil do err = end_exchange(c, read_pipeline(c, commands, items, windows[:], batch_mode))
	if err != nil {
		destroy_outcomes(items)
		return nil, err
	}
	return items, nil
}

@(private)
read_pipeline :: proc(c: ^Connection, commands: []Command, items: []Outcome, windows: []Window, batch_mode: bool) -> Error {
	budget := RESULT_BUDGET - len(items)*size_of(Outcome)
	skipping := false
	i := 0
	for window, w in windows {
		if w != 0 && !transport.write_all(&c.socket, c.output[windows[w-1].end:window.end]) do return Failure.IO
		for i < window.limit {
			item := &items[i]
			if skipping {
				item.err = Failure.Pipeline_Aborted
			} else {
				state := Response{result = &item.result, collect = true, binary = commands[i].binary}
				for !state.complete {
					kind, r := next_response(c) or_return
					consume(c, &state, kind, &r, &budget) or_return
				}
				item.err = state.failure
				skipping = item.err != nil
			}
			if boundary(commands, i, batch_mode) {
				kind, r := next_response(c) or_return
				// A deferred constraint may fail at implicit commit, after CommandComplete.
				if kind == 'E' && !skipping {
					reset_result(&item.result)
					item.err = exchange_error(c, &r)
					if item.err == Error(Failure.Protocol) do return Failure.Protocol
					kind, r = next_response(c) or_return
				}
				if kind != 'Z' do return Failure.Protocol
				ready(c, r) or_return
				skipping = false
			}
			i += 1
		}
	}
	c.broken = false
	return nil
}

@(private)
next_response :: proc(c: ^Connection) -> (kind: byte, r: p.Reader, err: Error) {
	for {
		kind, r = receive(c) or_return
		switch kind {
		case 'N', 'A', 'S': event(c, kind, &r) or_return
		case: return
		}
	}
}

// Simple query protocol is for trusted SQL scripts. It has no Bind step.
// Keep completed results before a server error, and stop at ReadyForQuery.
simple :: proc(target: Executor, sql: string) -> ([]Outcome, Error) {
	c, lease_err := borrow(target)
	if lease_err != nil do return nil, lease_err
	defer return_lease(target, c)
	if !valid_sql(sql) do return nil, Failure.Invalid_Parameter
	p.cstring_message(&c.output, 'Q', sql)
	if err := start_exchange(c); err != nil do return nil, err
	items: [dynamic]Outcome
	defer delete(items)
	err := end_exchange(c, read_simple(c, &items))
	if err != nil {
		for &item in items do destroy(&item.result)
		return nil, err
	}
	out := make([]Outcome, len(items))
	copy(out, items[:])
	return out, nil
}

@(private)
read_simple :: proc(c: ^Connection, items: ^[dynamic]Outcome) -> Error {
	budget := RESULT_BUDGET
	state: Response
	for {
		kind, r := next_response(c) or_return
		if kind == 'Z' {
			if !state.complete do return Failure.Protocol
			ready(c, r) or_return
			c.broken = false
			return nil
		}
		if state.failure != nil do return Failure.Protocol
		if state.result == nil || state.complete {
			budget -= size_of(Outcome)
			if budget < 0 do return Failure.Result_Limit
			append(items, Outcome{result = Result{allocator = context.allocator}})
			state = Response{result = &items[len(items)-1].result, collect = true, any_format = true}
		}
		consume(c, &state, kind, &r, &budget) or_return
		if state.complete do items[len(items)-1].err = state.failure
	}
}
