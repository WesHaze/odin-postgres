package client

import "core:crypto/cert_store"
import "core:fmt"
import "core:mem"
import "core:mem/virtual"
import "core:net"
import "core:strings"
import "core:time"
import p "../protocol"
import "../transport"

Config :: struct {
	host, user, database, password: string,
	port:                           int,
	disable_tls:                    bool,
	server_name:                    string,
	roots:                          ^cert_store.Store,
	statement_cache_capacity:       int,
	min_connections:                int,
	max_connections:                int,
	acquire_timeout:                time.Duration,
	idle_timeout:                   time.Duration,
	max_lifetime:                   time.Duration,
	connect_timeout, query_timeout: time.Duration,
	statement_timeout:              time.Duration,
}

Failure :: enum {
	Invalid_Config, Connect, TLS, IO, Protocol, Authentication, Unsupported,
	Invalid_Parameter, Timeout, Closed, State, Conversion, Row_Count, Result_Limit,
}

// PostgreSQL identifiers use up to 63 bytes in standard builds.
// Inline storage lets diagnostics outlive both the input buffer and connection.
Error_Name :: struct {
	data:   [63]byte,
	length: int,
}

error_name :: proc(name: ^Error_Name) -> string {
	return string(name.data[:name.length])
}

Server_Error :: struct {
	code:    [5]byte,
	message: [512]byte,
	length:  int,
	schema, table, column, data_type, constraint: Error_Name,
}

Error :: union {Failure, Server_Error}

Connection :: struct {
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
	e: Server_Error
	has_message := false
	for !r.bad && len(r.data) > 0 {
		tag := p.take(r, 1)[0]
		if tag == 0 {
			if !p.done(r^) || e.code[0] == 0 || !has_message do return Failure.Protocol
			return e
		}
		value := p.read_string(r)
		data := transmute([]byte)value
		switch tag {
		case 'C':
			if len(data) != 5 do return Failure.Protocol
			copy(e.code[:], data)
		case 'M':
			has_message = true
			e.length = copy(e.message[:], data)
		case 's':
			e.schema.length = copy(e.schema.data[:], data)
		case 't':
			e.table.length = copy(e.table.data[:], data)
		case 'c':
			e.column.length = copy(e.column.data[:], data)
		case 'd':
			e.data_type.length = copy(e.data_type.data[:], data)
		case 'n':
			e.constraint.length = copy(e.constraint.data[:], data)
		}
	}
	return Failure.Protocol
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
valid_config :: proc(cfg: Config) -> bool {
	if cfg.host == "" || cfg.user == "" || cfg.port < 0 || cfg.port > 65535 do return false
	if cfg.statement_cache_capacity < 0 || cfg.statement_cache_capacity > 1024 do return false
	if cfg.connect_timeout < 0 || cfg.query_timeout < 0 do return false
	if cfg.statement_timeout < 0 || cfg.statement_timeout > 2147483647*time.Millisecond do return false
	for s in ([]string{cfg.host, cfg.user, cfg.password, cfg.database, cfg.server_name}) {
		if strings.index_byte(s, 0) >= 0 do return false
	}
	return true
}

connect :: proc(cfg: Config, allocator := context.allocator) -> (^Connection, Error) {
	context.allocator = allocator
	if !valid_config(cfg) do return nil, Failure.Invalid_Config
	c := new(Connection)
	c.allocator = allocator
	c.cache_capacity = cfg.statement_cache_capacity
	c.input = make(p.Buffer, 0, 8192)
	c.output = make(p.Buffer, 0, 1024)
	port := cfg.port if cfg.port != 0 else 5432
	start := time.tick_now()
	ok, expired := transport.open(&c.socket, cfg.host, port, cfg.connect_timeout)
	if !ok {
		delete(c.input)
		delete(c.output)
		free(c)
		return nil, Failure.Timeout if expired else Failure.Connect
	}
	c.query_timeout = cfg.query_timeout
	c.cancel_info.peer, _ = net.peer_endpoint(c.socket.tcp)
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
	if !cfg.disable_tls && !transport.upgrade(&c.socket, c.cancel_info.name, cfg.roots) do return Failure.TLS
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
	clear_statements(c)
	delete(c.input)
	delete(c.output)
	free(c)
}

@(private)
startup :: proc(c: ^Connection, cfg: Config) -> Error {
	scratch: virtual.Arena
	defer virtual.arena_destroy(&scratch)
	context.allocator = virtual.arena_allocator(&scratch)
	b := &c.output
	pos := p.begin(b)
	p.put32(b, 196608)
	p.put_string(b, "user")
	p.put_string(b, cfg.user)
	p.put_string(b, "database")
	p.put_string(b, cfg.database if cfg.database != "" else cfg.user)
	p.put_string(b, "client_encoding")
	p.put_string(b, "UTF8")
	p.put_string(b, "application_name")
	p.put_string(b, "odin-postgres")
	if cfg.statement_timeout > 0 {
		ms := (cfg.statement_timeout + time.Millisecond - 1) / time.Millisecond
		p.put_string(b, "statement_timeout")
		p.put_string(b, fmt.aprintf("%d", i64(ms)))
	}
	append(b, 0)
	p.finish(b, pos)
	send(c) or_return

	auth: Scram
	authorized := false
	for {
		kind, r := receive(c) or_return
		switch kind {
		case 'R':
			code := p.read32(&r)
			if authorized || r.bad do return Failure.Protocol
			if code == 0 {
				if !p.done(r) || auth.stage != 0 && auth.stage != 3 do return Failure.Authentication
				authorized = true
			} else {
				authenticate(c, &auth, code, &r, cfg.password) or_return
			}
		case 'K':
			if !authorized || c.cancel_info.available || len(r.data) != 8 do return Failure.Protocol
			copy(c.cancel_info.key[:], r.data)
			c.cancel_info.available = true
		case 'S', 'N':
		case 'E':
			return server_error(&r)
		case 'Z':
			if !authorized || string(r.data) != "I" do return Failure.Protocol
			c.status = 'I'
			return nil
		case:
			return Failure.Protocol
		}
	}
}
