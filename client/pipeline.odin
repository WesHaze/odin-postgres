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
	state: Pipeline_State
	defer clear(&c.output)
	defer delete(state.windows)
	if err := build_pipeline(c, target, commands, batch_mode, &state); err != nil do return nil, err
	err := start_exchange(c, state.windows[0].end)
	if err == nil do err = end_exchange(c, read_pipeline(c, &state))
	if err != nil {
		destroy_outcomes(state.items)
		return nil, err
	}
	return state.items, nil
}

@(private)
Pipeline_State :: struct {
	commands: []Command,
	items: []Outcome,
	windows: [dynamic]Window,
	batch, skipping, syncing: bool,
	index, window, budget: int,
	response: Response,
}

@(private)
build_pipeline :: proc(c: ^Connection, target: Executor, commands: []Command, batch_mode: bool, state: ^Pipeline_State) -> Error {
	if len(commands) > 65535 do return Failure.Invalid_Parameter
	if len(commands) > RESULT_BUDGET/size_of(Outcome) do return Failure.Result_Limit
	b := &c.output
	// Validate the full submission locally before writing any bytes. Bound
	// outstanding sends so a server blocked writing rows can make progress.
	start := 0
	for cmd, i in commands {
		before := len(b)
		stmt: ^Statement
		named: Statement
		if cmd.prepared != "" {
			if _, pooled := target.(^Pool); pooled do return Failure.State
			if cmd.sql != "" || !valid_name(cmd.prepared) do return Failure.Invalid_Parameter
			named = {name = cmd.prepared, valid = true}
			stmt = &named
		}
		if err := build_query(b, cmd.sql, cmd.args, stmt, cmd.binary); err != nil do return err
		if len(b) > 128*1024*1024 do return Failure.Invalid_Parameter
		if before > start && len(b)-start > 8192 {
			if !boundary(commands, i-1, batch_mode) {
				// Insert a Flush before the next Parse. Do not introduce a Sync.
				resize(b, len(b)+5)
				copy(b[before+5:], b[before:len(b)-5])
				copy(b[before:before+5], transmute([]byte)string("H\x00\x00\x00\x04"))
				before += 5
			}
			append(&state.windows, Window{before, i})
			start = before
		}
		if boundary(commands, i, batch_mode) do p.empty(b, 'S')
	}
	append(&state.windows, Window{len(b), len(commands)})
	items := make([]Outcome, len(commands))
	for &item in items do item.result.allocator = context.allocator
	state.items, state.commands, state.batch = items, commands, batch_mode
	state.budget = RESULT_BUDGET - len(items)*size_of(Outcome)
	return nil
}

// Move past commands skipped by a server error, stopping at Sync or the next
// send window. A skipped window still has to be written to reach its Sync.
@(private)
pipeline_skip :: proc(st: ^Pipeline_State) {
	for st.skipping && !st.syncing && st.index < st.windows[st.window].limit {
		st.items[st.index].err = Failure.Pipeline_Aborted
		st.syncing = boundary(st.commands, st.index, st.batch)
		if !st.syncing do st.index += 1
	}
}

@(private)
pipeline_frame :: proc(c: ^Connection, st: ^Pipeline_State, kind: byte, r: ^p.Reader) -> Error {
	item := &st.items[st.index]
	if st.syncing {
		// Deferred constraints can fail after CommandComplete.
		if kind == 'E' && !st.skipping {
			reset_result(&item.result)
			item.err = exchange_error(c, r)
			if item.err == Error(Failure.Protocol) do return Failure.Protocol
			st.skipping = true
			return nil
		}
		if kind != 'Z' do return Failure.Protocol
		ready(c, r^) or_return
		st.skipping, st.syncing = false, false
		st.index += 1
		return nil
	}
	if st.response.result == nil {
		st.response = {result = &item.result, collect = true, binary = st.commands[st.index].binary}
	}
	consume(c, &st.response, kind, r, &st.budget) or_return
	if st.response.complete {
		item.err = st.response.failure
		st.response = {}
		st.skipping = item.err != nil
		st.syncing = boundary(st.commands, st.index, st.batch)
		if !st.syncing do st.index += 1
		pipeline_skip(st)
	}
	return nil
}

@(private)
read_pipeline :: proc(c: ^Connection, st: ^Pipeline_State) -> Error {
	for window, w in st.windows {
		st.window = w
		if w != 0 && !transport.write_all(&c.socket, c.output[st.windows[w-1].end:window.end]) do return Failure.IO
		pipeline_skip(st)
		for st.index < window.limit {
			kind, r := next_response(c) or_return
			pipeline_frame(c, st, kind, &r) or_return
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
	state := Script_State{budget = RESULT_BUDGET}
	err := end_exchange(c, read_simple(c, &state))
	return script_result(&state, err)
}

@(private)
Script_State :: struct {
	items: [dynamic]Outcome,
	response: Response,
	budget: int,
}

@(private)
script_result :: proc(st: ^Script_State, err: Error) -> ([]Outcome, Error) {
	defer delete(st.items)
	if err != nil {
		for &item in st.items do destroy(&item.result)
		return nil, err
	}
	out := make([]Outcome, len(st.items))
	copy(out, st.items[:])
	return out, nil
}

@(private)
script_frame :: proc(c: ^Connection, st: ^Script_State, kind: byte, r: ^p.Reader) -> Error {
	if kind == 'Z' {
		if !st.response.complete do return Failure.Protocol
		return ready(c, r^)
	}
	if st.response.failure != nil do return Failure.Protocol
	if st.response.result == nil || st.response.complete {
		st.budget -= size_of(Outcome)
		if st.budget < 0 do return Failure.Result_Limit
		append(&st.items, Outcome{result = Result{allocator = context.allocator}})
		st.response = {result = &st.items[len(st.items)-1].result, collect = true, any_format = true}
	}
	consume(c, &st.response, kind, r, &st.budget) or_return
	if st.response.complete do st.items[len(st.items)-1].err = st.response.failure
	return nil
}

@(private)
read_simple :: proc(c: ^Connection, st: ^Script_State) -> Error {
	for {
		kind, r := next_response(c) or_return
		script_frame(c, st, kind, &r) or_return
		if kind == 'Z' {
			c.broken = false
			return nil
		}
	}
}
