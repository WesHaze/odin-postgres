package client

import "core:crypto/cert_store"
import "core:fmt"
import "core:mem"
import "core:mem/virtual"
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
	min_connections:                int,
	max_connections:                int,
	acquire_timeout:                time.Duration,
	idle_timeout:                   time.Duration,
	max_lifetime:                   time.Duration,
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
	socket:     transport.Socket,
	allocator:  mem.Allocator,
	input:      p.Buffer,
	output:     p.Buffer,
	header:     [5]byte,
	status:     byte,
	broken:     bool,
	born, idle: time.Tick,
}

@(private)
server_error :: proc(r: ^p.Reader) -> Error {
	e: Server_Error
	for !r.bad && len(r.data) > 0 {
		tag := p.take(r, 1)[0]
		if tag == 0 && p.done(r^) do return e
		value := p.read_string(r)
		data := transmute([]byte)value
		switch tag {
		case 'C':
			copy(e.code[:], data)
		case 'M':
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
	r := p.Reader{data = c.header[1:]}
	n := p.read32(&r) - 4
	if n < 0 || n > 64*1024*1024 do return 0, {}, Failure.Protocol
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
	c.input = make(p.Buffer, 0, 8192)
	c.output = make(p.Buffer, 0, 1024)
	port := cfg.port if cfg.port != 0 else 5432
	if !transport.connect(&c.socket, cfg.host, port) {
		delete(c.input)
		delete(c.output)
		free(c)
		return nil, Failure.Connect
	}
	if !cfg.disable_tls {
		name := cfg.server_name if cfg.server_name != "" else cfg.host
		if !transport.upgrade(&c.socket, name, cfg.roots) {
			disconnect(c)
			return nil, Failure.TLS
		}
	}
	if err := startup(c, cfg); err != nil {
		disconnect(c)
		return nil, err
	}
	c.born = time.tick_now()
	c.idle = c.born
	return c, nil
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
		case 'S', 'K', 'N':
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
