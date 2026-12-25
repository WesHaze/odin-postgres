package client

import "core:crypto/cert_store"
import "core:fmt"
import "core:mem"
import "core:net"
import "core:os"
import "core:strings"
import "core:time"
import "../conninfo"
import p "../protocol"
import "../transport"

Failure :: enum {
	Invalid_Config, Connect, TLS, IO, Protocol, Authentication, Unsupported,
	Invalid_Parameter, Timeout, Closed, State, Conversion, Row_Count, Result_Limit, Target, Pipeline_Aborted,
}

Error_Name :: p.Field(63)
error_name :: p.field_text
error_field :: p.field_text
Server_Error :: p.Diagnostic

Error :: union {Failure, Server_Error}

Connection :: struct {
	protocol_version: Protocol_Version,
	lease_id: u64,
	owned_roots: ^cert_store.Store,
	channel_bound: bool,
	auth_method: Auth_Method,
	parameters: [dynamic]Parameter,
	notifications: [dynamic]Notification,
	notice: Notice_Proc,
	notice_data: rawptr,
	socket:         transport.Socket,
	allocator:      mem.Allocator,
	input:          p.Buffer,
	output:         p.Buffer,
	header:         [5]byte,
	status:         byte,
	broken:         bool,
	born, idle:     time.Tick,
	query_timeout:  time.Duration,
	cancel_info:    Cancel_Info,
	activity:       Activity,
	cache_capacity: int,
	statements:     [dynamic]Statement,
}

@(private)
server_error :: proc(r: ^p.Reader) -> Error {
	d := p.diagnostic(r)
	if r.bad do return Failure.Protocol
	return d
}

@(private)
receive :: proc(c: ^Connection) -> (byte, p.Reader, Error) {
	if !transport.read_all(&c.socket, c.header[:]) do return 0, {}, Failure.IO
	n, valid := p.payload_size(c.header[:])
	if !valid do return 0, {}, Failure.Protocol
	resize(&c.input, n)
	if !transport.read_all(&c.socket, c.input[:]) do return 0, {}, Failure.IO
	return c.header[0], {data = c.input[:]}, nil
}

@(private)
send :: proc(c: ^Connection) -> Error {
	ok := transport.write_all(&c.socket, c.output[:])
	clear(&c.output)
	if !ok do return Failure.IO
	return nil
}

@(private)
new_connection :: proc(cfg: Config, allocator: mem.Allocator) -> ^Connection {
	context.allocator = allocator
	c := new(Connection)
	c.allocator = allocator
	c.notice, c.notice_data = cfg.notice, cfg.notice_data
	c.cache_capacity = cfg.statement_cache_capacity
	c.input = make(p.Buffer, 0, 8192)
	c.output = make(p.Buffer, 0, 1024)
	c.query_timeout = cfg.query_timeout
	return c
}

@(private)
connect_one :: proc(cfg: Config, allocator: mem.Allocator) -> (^Connection, Error) {
	context.allocator = allocator
	if cfg.openssl == nil && (cfg.sslcert != "" || cfg.channel_binding == .Require) do return nil, Failure.Unsupported
	if cfg.openssl != nil && cfg.roots != nil do return nil, Failure.Invalid_Config
	if transport.local(cfg.host) {
		when ODIN_OS == .Windows do return nil, Failure.Unsupported
		if !cfg.disable_tls do return nil, Failure.Invalid_Config
	}
	c := new_connection(cfg, allocator)
	port := cfg.port if cfg.port != 0 else 5432
	start := time.tick_now()
	ok, expired := transport.open(&c.socket, cfg.host, port, cfg.connect_timeout)
	if !ok {
		delete(c.input)
		delete(c.output)
		free(c)
		return nil, Failure.Timeout if expired else Failure.Connect
	}
	if transport.local(cfg.host) {
		c.cancel_info.path = strings.clone(cfg.host)
		c.cancel_info.port = port
	} else {
		c.cancel_info.peer, _ = net.peer_endpoint(c.socket.tcp)
	}
	c.cancel_info.roots = cfg.roots
	if !cfg.disable_tls {
		c.cancel_info.name = strings.clone(cfg.server_name if cfg.server_name != "" else cfg.host)
	}
	left := cfg.connect_timeout
	if left > 0 {
		left -= time.tick_since(start)
		if left <= 0 || !transport.arm(&c.socket, left) {
			disconnect(c)
			return nil, Failure.Timeout
		}
	}
	err := handshake(c, cfg)
	if transport.disarm(&c.socket) do err = Failure.Timeout
	if err != nil {
		c.broken = true
		disconnect(c)
		return nil, err
	}
	c.born = time.tick_now()
	c.idle = c.born
	return c, nil
}

@(private)
handshake :: proc(c: ^Connection, cfg: Config) -> Error {
	if !cfg.disable_tls {
		info := &c.cancel_info
		info.direct_tls = cfg.direct_tls
		if cfg.openssl != nil {
			info.external = {cfg.openssl, strings.clone(cfg.sslrootcert), strings.clone(cfg.sslcert), strings.clone(cfg.sslkey)}
		} else if cfg.sslrootcert != "" {
			pem, err := os.read_entire_file(cfg.sslrootcert, c.allocator)
			if err != nil do return Failure.TLS
			defer delete(pem)
			c.owned_roots = new(cert_store.Store)
			cert_store.init(c.owned_roots)
			if cert_store.append_pem(c.owned_roots, pem) != nil do return Failure.TLS
			info.roots = c.owned_roots
		}
		if !transport.upgrade(&c.socket, info.name, info.roots, info.external, info.direct_tls) do return Failure.TLS
	}
	return startup(c, cfg)
}

disconnect :: proc(c: ^Connection) {
	if c == nil do return
	context.allocator = c.allocator
	if !c.broken && c.status != 0 {
		pos := p.begin(&c.output, 'X')
		p.finish(&c.output, pos)
		_ = send(c)
	}
	transport.close(&c.socket)
	delete(c.cancel_info.name)
	delete(c.cancel_info.path)
	delete(c.cancel_info.external.ca)
	delete(c.cancel_info.external.cert)
	delete(c.cancel_info.external.key)
	if c.owned_roots != nil {
		cert_store.destroy(c.owned_roots)
		free(c.owned_roots)
	}
	clear_statements(c)
	clear_notifications(c)
	delete(c.notifications)
	for item in c.parameters {
		delete(item.name)
		delete(item.value)
	}
	delete(c.parameters)
	delete(c.input)
	delete(c.output)
	free(c)
}

@(private)
startup :: proc(c: ^Connection, cfg: Config) -> Error {
	scratch: mem.Dynamic_Arena
	mem.dynamic_arena_init(&scratch, c.allocator, c.allocator, block_size = 8192, out_band_size = 4096)
	defer mem.dynamic_arena_destroy(&scratch)
	context.allocator = mem.dynamic_arena_allocator(&scratch)
	state: Startup
	build_startup(c, cfg, &state)
	send(c) or_return
	for c.status == 0 {
		kind, r := receive(c) or_return
		startup_frame(c, cfg, &state, kind, r) or_return
		if len(c.output) > 0 do send_auth(c) or_return
	}
	return nil
}

@(private)
Startup :: struct {
	auth: Scram,
	authorized, can_negotiate: bool,
	minimum, requested: Protocol_Version,
}

@(private)
build_startup :: proc(c: ^Connection, cfg: Config, state: ^Startup) {
	b := &c.output
	pos := p.begin(b)
	minimum, requested, _ := p.version_range(cfg.min_protocol_version, cfg.max_protocol_version)
	state.minimum, state.requested, state.can_negotiate = minimum, requested, true
	c.protocol_version = requested
	p.put32(b, int(requested))
	p.put_string(b, "user")
	p.put_string(b, cfg.user)
	p.put_string(b, "database")
	p.put_string(b, cfg.database if cfg.database != "" else cfg.user)
	p.put_string(b, "client_encoding")
	p.put_string(b, "UTF8")
	p.put_string(b, "application_name")
	p.put_string(b, cfg.application_name if cfg.application_name != "" else "odin-postgres")
	if cfg.options != "" {
		p.put_string(b, "options")
		p.put_string(b, cfg.options)
	}
	if cfg.statement_timeout > 0 {
		ms := (cfg.statement_timeout + time.Millisecond - 1) / time.Millisecond
		p.put_string(b, "statement_timeout")
		p.put_string(b, fmt.aprintf("%d", i64(ms)))
	}
	append(b, 0)
	p.finish(b, pos)
}

@(private)
startup_frame :: proc(c: ^Connection, cfg: Config, state: ^Startup, kind: byte, frame: p.Reader) -> Error {
	r := frame
	if kind == 'v' {
		if !state.can_negotiate do return Failure.Protocol
		version, ok := p.negotiated_version(&r, state.requested)
		if !ok do return Failure.Protocol
		if version < state.minimum do return Failure.Unsupported
		c.protocol_version = version
		state.can_negotiate = false
		return nil
	}
	state.can_negotiate = false
	switch kind {
	case 'R':
		code := p.read32(&r)
		if state.authorized || r.bad do return Failure.Protocol
		if code == 0 {
			if !p.done(r) || state.auth.client.stage != .Initial && state.auth.client.stage != .Verified do return Failure.Authentication
			if !conninfo.permits(cfg.require_auth, c.auth_method) do return Failure.Authentication
			if cfg.channel_binding == .Require && !c.channel_bound do return Failure.Authentication
			state.authorized = true
		} else {
			authenticate(c, &state.auth, code, &r, cfg) or_return
		}
	case 'K':
		if !state.authorized || c.cancel_info.key.length != 0 do return Failure.Protocol
		key, ok := p.backend_key(r.data, c.protocol_version)
		if !ok do return Failure.Protocol
		c.cancel_info.key = key
	case 'S', 'N':
		event(c, kind, &r) or_return
	case 'E':
		return server_error(&r)
	case 'Z':
		if !state.authorized || string(r.data) != "I" do return Failure.Protocol
		c.status = 'I'
		c.activity.last_status = .Idle
		return nil
	case:
		return Failure.Protocol
	}
	return nil
}
