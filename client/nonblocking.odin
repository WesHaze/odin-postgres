package client

import "core:mem"
import "core:net"
import "core:strings"
import "core:sync"
import "core:time"
import p "../protocol"
import "../transport"
import "../transport/openssl"

Interest :: enum {Done, Read, Write, Again}
Completion :: union {^Connection, Result, []Outcome, Notification}

// Single event-loop owner. Never copy a live operation. finish consumes it,
// including on abandonment. Only the borrowed descriptor is for polling.
Pending :: struct {
	fd: net.TCP_Socket,
	interest: Interest,
	kind: enum {Connect, Query, Cancel, Script, Pipeline, Notify},
	phase: enum {Dial, Upgrade, Request, Accept, TLS, Start, Send, Receive, EOF, Done},
	conn: ^Connection,
	info: ^Cancel_Info,
	cfg: Config,
	start: time.Tick,
	limit: time.Duration,
	scratch: mem.Dynamic_Arena,
	startup: Startup,
	cached: ^Statement,
	script: Script_State,
	pipe: Pipeline_State,
	result: Result,
	response: Response,
	budget: int,
	offset: int,
	payload, synchronized: bool,
	err: Error,
	allocator: mem.Allocator,
}

@(private)
begin_dial :: proc(op: ^Pending) -> bool {
	state: transport.Progress
	if op.info.path != "" {
		state = transport.begin_local(&op.conn.socket, op.info.path, op.info.port)
	} else {
		state = transport.begin_connect(&op.conn.socket, op.info.peer)
	}
	if state == .Failed do return false
	op.fd = op.conn.socket.tcp
	if state == .Done do op.phase = .Upgrade
	return true
}

// DNS and endpoint selection belong to the caller. Never downgrade TLS.
begin_connect :: proc(cfg: Config) -> (^Pending, Error) {
	if !valid_config(cfg) do return nil, Failure.Invalid_Config
	if len(cfg.endpoints) != 0 || cfg.target != .Any do return nil, Failure.Unsupported
	if !cfg.disable_tls && cfg.openssl == nil do return nil, Failure.Unsupported
	if cfg.openssl != nil && cfg.roots != nil do return nil, Failure.Invalid_Config
	addr: net.Address
	if transport.local(cfg.host) {
		when ODIN_OS == .Windows do return nil, Failure.Unsupported
		if !cfg.disable_tls do return nil, Failure.Invalid_Config
	} else {
		addr = net.parse_address(cfg.host)
		if addr == nil do return nil, Failure.Unsupported
	}
	op := new(Pending)
	op.allocator, op.cfg = context.allocator, cfg
	op.start, op.limit = time.tick_now(), cfg.connect_timeout
	c := new_connection(cfg, op.allocator)
	op.conn, op.info = c, &c.cancel_info
	port := cfg.port if cfg.port != 0 else 5432
	if addr == nil {
		c.cancel_info.path, c.cancel_info.port = strings.clone(cfg.host), port
	} else {
		c.cancel_info.peer = {address = addr, port = port}
	}
	if !begin_dial(op) {
		delete(c.cancel_info.path)
		delete(c.input)
		delete(c.output)
		free(c)
		free(op)
		return nil, Failure.Connect
	}
	if !cfg.disable_tls {
		info := op.info
		info.name = strings.clone(cfg.server_name if cfg.server_name != "" else cfg.host)
		info.direct_tls = cfg.direct_tls
		info.external = {cfg.openssl, strings.clone(cfg.sslrootcert), strings.clone(cfg.sslcert), strings.clone(cfg.sslkey)}
	}
	mem.dynamic_arena_init(&op.scratch, op.allocator, op.allocator, block_size = 8192, out_band_size = 4096)
	return op, nil
}

begin_query :: proc(c: ^Connection, sql: string, args: ..Param) -> (^Pending, Error) {
	return begin_command(c, Command{sql = sql, args = args}, false)
}

@(private)
new_exchange :: proc(c: ^Connection) -> ^Pending {
	c.broken = true
	op := new(Pending)
	op.kind, op.phase, op.conn, op.fd = .Query, .Send, c, c.socket.tcp
	op.allocator, op.result.allocator = context.allocator, context.allocator
	op.budget = RESULT_BUDGET
	op.start, op.limit = time.tick_now(), c.query_timeout
	return op
}

// The worker-compatible API preserves the session statement cache.
begin_command :: proc(c: ^Connection, cmd: Command, cache := true) -> (^Pending, Error) {
	if c == nil || c.broken do return nil, Failure.State
	if c.socket.secure != nil do return nil, Failure.Unsupported
	named: Statement
	stmt: ^Statement
	if cmd.prepared != "" {
		if cmd.sql != "" || !valid_name(cmd.prepared) do return nil, Failure.Invalid_Parameter
		named = {name = cmd.prepared, valid = true}
		stmt = &named
	} else if cache && !has_binary(cmd.args) {
		stmt = select_statement(c, cmd.sql, len(cmd.args))
	}
	if err := build_query(&c.output, cmd.sql, cmd.args, stmt, cmd.binary); err != nil {
		clear(&c.output)
		return nil, err
	}
	p.empty(&c.output, 'S')
	op := new_exchange(c)
	if cmd.prepared == "" do op.cached = stmt
	op.response = {result = &op.result, collect = true, binary = cmd.binary}
	return op, nil
}

begin_script :: proc(c: ^Connection, sql: string) -> (^Pending, Error) {
	if c == nil || c.broken do return nil, Failure.State
	if c.socket.secure != nil do return nil, Failure.Unsupported
	if !valid_sql(sql) do return nil, Failure.Invalid_Parameter
	p.cstring_message(&c.output, 'Q', sql)
	op := new_exchange(c)
	op.kind, op.script.budget = .Script, RESULT_BUDGET
	return op, nil
}

begin_pipeline :: proc(c: ^Connection, commands: []Command, batch_mode: bool) -> (^Pending, Error) {
	if c == nil || c.broken do return nil, Failure.State
	if c.socket.secure != nil do return nil, Failure.Unsupported
	if len(commands) == 0 do return nil, Failure.Invalid_Parameter
	st: Pipeline_State
	if err := build_pipeline(c, c, commands, batch_mode, &st); err != nil {
		clear(&c.output)
		delete(st.windows)
		return nil, err
	}
	op := new_exchange(c)
	op.kind, op.pipe = .Pipeline, st
	return op, nil
}

begin_notification :: proc(c: ^Connection, timeout: time.Duration) -> (^Pending, Error) {
	if c == nil || c.broken do return nil, Failure.State
	if c.socket.secure != nil do return nil, Failure.Unsupported
	if timeout < 0 do return nil, Failure.Invalid_Parameter
	op := new_exchange(c)
	op.kind, op.limit, op.phase = .Notify, timeout, .Receive
	if len(c.notifications) > 0 do op.phase = .Done
	return op, nil
}

// Start only after the query has flushed. Drive the secondary descriptor
// through EOF before releasing the original session.
begin_cancel :: proc(query: ^Pending, timeout := 5*time.Second) -> (^Pending, Error) {
	if timeout <= 0 do return nil, Failure.Invalid_Config
	if query == nil || query.kind != .Query && query.kind != .Pipeline && query.kind != .Script || query.phase != .Receive do return nil, Failure.State
	return begin_active_cancel(query.conn, timeout)
}

begin_active_cancel :: proc(c: ^Connection, timeout: time.Duration) -> (^Pending, Error) {
	if c == nil || timeout <= 0 do return nil, Failure.Invalid_Config
	if c.socket.secure != nil do return nil, Failure.Unsupported
	sync.mutex_lock(&c.activity.mutex)
	defer sync.mutex_unlock(&c.activity.mutex)
	if !c.activity.active || c.activity.requested do return nil, Failure.State
	info := &c.cancel_info
	if info.key.length == 0 || info.peer.address == nil && info.path == "" do return nil, Failure.Unsupported
	op := new(Pending)
	op.kind, op.allocator, op.info = .Cancel, context.allocator, info
	op.start, op.limit = time.tick_now(), timeout
	op.conn = new_connection({}, op.allocator)
	if !begin_dial(op) {
		delete(op.conn.input)
		delete(op.conn.output)
		free(op.conn)
		free(op)
		return nil, Failure.Connect
	}
	c.activity.requested = true
	return op, nil
}

// Zero limit means unlimited. Include this duration in the event loop timer.
remaining :: proc(op: ^Pending) -> time.Duration {
	if op.limit == 0 do return 0
	return max(0, op.limit - time.tick_since(op.start))
}

@(private)
next_frame :: proc(op: ^Pending) -> (progress: transport.Progress, failure: Error) {
	c := op.conn
	if !op.payload {
		state := transport.read_step(&c.socket, c.header[:], &op.offset)
		if state != .Done do return state, nil
		n, valid := p.payload_size(c.header[:])
		if !valid do return .Failed, Failure.Protocol
		resize(&c.input, n)
		op.payload, op.offset = true, 0
	}
	state := transport.read_step(&c.socket, c.input[:], &op.offset)
	if state != .Done do return state, nil
	op.payload, op.offset = false, 0
	kind, r := c.header[0], p.Reader{data = c.input[:]}
	if op.kind == .Notify {
		if kind == 'E' do return .Failed, server_error(&r)
		event(c, kind, &r) or_return
		if len(c.notifications) > 0 do op.phase = .Done
		return .Done, nil
	}
	if op.kind == .Script || op.kind == .Pipeline {
		if kind == 'N' || kind == 'A' || kind == 'S' do return .Done, event(c, kind, &r)
		if op.kind == .Script {
			script_frame(c, &op.script, kind, &r) or_return
		} else {
			pipeline_frame(c, &op.pipe, kind, &r) or_return
			next_window(op)
			return .Done, nil
		}
	} else if op.kind == .Connect {
		context.allocator = mem.dynamic_arena_allocator(&op.scratch)
		startup_frame(c, op.cfg, &op.startup, kind, r) or_return
		if len(c.output) > 0 do op.phase = .Send
	} else {
		response_frame(c, &op.response, kind, &r, &op.budget) or_return
	}
	if kind == 'Z' {
		op.synchronized = true
		op.phase = .Done
		return .Done, op.response.failure
	}
	return .Done, nil
}

@(private)
next_window :: proc(op: ^Pending) {
	st := &op.pipe
	if st.index == len(st.items) {
		op.phase, op.synchronized = .Done, true
	} else if st.index == st.windows[st.window].limit {
		op.offset = st.windows[st.window].end
		st.window += 1
		op.phase = .Send
	}
}

@(private)
step :: proc(op: ^Pending) -> (transport.Progress, Error) {
	c := op.conn
	s, info := &c.socket, op.info
	switch op.phase {
	case .Dial:
		state := transport.finish_connect(s)
		if state == .Failed do return state, Failure.Connect
		if state == .Done do op.phase = .Upgrade
		return state, nil
	case .Upgrade:
		if info.name == "" {
			op.phase = .Start
		} else if info.direct_tls {
			op.phase = .TLS
		} else {
			append(&c.output, transport.SSL_REQUEST)
			op.phase = .Request
		}
	case .Request, .Send:
		end := len(c.output)
		if op.kind == .Pipeline do end = op.pipe.windows[op.pipe.window].end
		state := transport.write_step(s, c.output[:end], &op.offset)
		if state != .Done do return state, nil
		op.offset = 0
		if op.kind == .Pipeline {
			if op.pipe.window == 0 do mark_active(c)
			op.phase = .Receive
			pipeline_skip(&op.pipe)
			next_window(op)
		} else if op.kind == .Query || op.kind == .Script {
			clear(&c.output)
			mark_active(c)
			op.phase = .Receive
		} else {
			clear_auth(c)
			if op.phase == .Request {
				op.phase = .Accept
			} else {
				op.phase = .EOF if op.kind == .Cancel else .Receive
			}
		}
	case .Accept:
		state := transport.read_step(s, c.header[:1], &op.offset)
		if state != .Done do return state, nil
		if c.header[0] != 'S' || s.start != s.end do return .Failed, Failure.TLS
		op.offset, op.phase = 0, .TLS
	case .TLS:
		if s.external.handle == nil && !openssl.prepare(&s.external, s.tcp, info.name, info.external) do return .Failed, Failure.TLS
		state := openssl.negotiate(&s.external, info.direct_tls)
		if state == .Failed || state == .Closed do return state, Failure.TLS
		if state == .Done do op.phase = .Start
		return state, nil
	case .Start:
		if op.kind == .Cancel {
			if !p.cancel_request(&c.output, &info.key) do return .Failed, Failure.Protocol
		} else {
			context.allocator = mem.dynamic_arena_allocator(&op.scratch)
			build_startup(c, op.cfg, &op.startup)
		}
		op.phase = .Send
	case .Receive:
		return next_frame(op)
	case .EOF:
		state := transport.read_step(s, c.header[:1], &op.offset)
		if state == .Done do return state, Failure.Protocol
		if state == .Closed {
			op.phase = .Done
			return .Done, nil
		}
		return state, nil
	case .Done:
	}
	return .Done, nil
}

// Bound work on hot sessions. Again means reschedule without waiting for
// another kernel event, since complete frames may already be buffered.
advance :: proc(op: ^Pending) -> (interest: Interest) {
	defer op.interest = interest
	context.allocator = op.allocator
	for _ in 0..<64 {
		if op.phase == .Done do return .Done
		if op.limit > 0 && remaining(op) == 0 {
			op.err, op.phase = Failure.Timeout, .Done
			return .Done
		}
		state, err := step(op)
		if op.limit > 0 && remaining(op) == 0 {
			op.synchronized = false
			err = Failure.Timeout
		}
		if err != nil {
			op.err, op.phase = err, .Done
			return .Done
		}
		switch state {
		case .Read: return .Read
		case .Write: return .Write
		case .Again: return .Again
		case .Done:
		case .Closed, .Failed:
			op.err, op.phase = Failure.IO, .Done
			return .Done
		}
	}
	return .Again
}

finish :: proc(op: ^Pending) -> (Completion, Error) {
	if op == nil do return nil, Failure.State
	context.allocator = op.allocator
	defer free(op)
	c := op.conn
	err := op.err
	if op.phase != .Done do err = Failure.State
	if op.kind == .Notify {
		c.broken = err != nil && !(err == Error(Failure.Timeout) && !op.payload && op.offset == 0)
		if c.broken do publish_broken(c)
		if err != nil do return nil, err
		n, ok := next_notification(c)
		if !ok do return nil, Failure.State
		return n, nil
	}
	if op.kind == .Query || op.kind == .Script || op.kind == .Pipeline {
		clear(&c.output)
		c.broken = !op.synchronized
		finish_activity(c)
		if op.kind == .Script {
			items, failure := script_result(&op.script, err)
			return items, failure
		}
		if op.kind == .Pipeline {
			delete(op.pipe.windows)
			if err != nil {
				destroy_outcomes(op.pipe.items)
				return nil, err
			}
			return op.pipe.items, nil
		}
		if op.cached != nil && op.result.tag != "DISCARD ALL" && !strings.has_prefix(op.result.tag, "DEALLOCATE") {
			op.cached.valid = err == nil
		}
		if err != nil {
			destroy(&op.result)
			return nil, err
		}
		return op.result, nil
	}
	clear_auth(c)
	if op.kind == .Connect {
		mem.dynamic_arena_destroy(&op.scratch)
		if err == nil {
			c.born = time.tick_now()
			c.idle = c.born
			return c, nil
		}
	}
	c.broken = true
	disconnect(c)
	return nil, err
}

// Optional level-triggered wait for callers without a reactor. Advance each
// operation before waiting and again after wakeup. A zero limit has no cap.
wait_any :: proc(ops: []^Pending, limit: time.Duration = 0) -> Error {
	if len(ops) == 0 || limit < 0 do return Failure.Invalid_Parameter
	items := make([]transport.Poll_FD, len(ops))
	defer delete(items)
	timeout := limit
	for op, i in ops {
		if op == nil do return Failure.State
		if op.interest == .Done || op.interest == .Again do return nil
		if op.limit > 0 {
			left := remaining(op)
			if left == 0 do return nil
			if timeout == 0 || left < timeout do timeout = left
		}
		items[i] = transport.poll_fd(op.fd, op.interest == .Write)
	}
	ms := i32(-1)
	if timeout > 0 do ms = transport.poll_timeout(timeout)
	if transport.poll_many(items, ms) < 0 do return Failure.IO
	return nil
}
