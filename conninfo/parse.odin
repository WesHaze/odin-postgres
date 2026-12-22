// PostgreSQL connection strings. Parsing does no I/O. Use load for environment
// defaults, named services and password files. All returned strings live until destroy.
package conninfo

import "core:mem"
import "core:net"
import "core:strings"
import "core:time"
import p "../protocol"

Endpoint :: struct {
	host, hostaddr: string,
	port: int,
	password: string,
}

Target :: enum {Any, Read_Write, Read_Only, Primary, Standby, Prefer_Standby}
Binding :: enum {Prefer, Require, Disable}

Options :: struct {
	endpoints: []Endpoint,
	service, options: string,
	min_protocol_version, max_protocol_version: p.Version,
	user, database, password, application_name, passfile: string,
	sslcert, sslkey, sslrootcert: string,
	disable_tls, direct_tls: bool,
	timeout: time.Duration,
	target: Target,
	channel_binding: Binding,
	require_auth: Auth_Policy,
	arena: mem.Dynamic_Arena,
	allocator: mem.Allocator,
}

Error :: enum {None, Syntax, Encoding, Unknown_Option, Invalid_Value, Passfile, Service}

destroy :: proc(o: ^Options) {
	if o == nil do return
	mem.dynamic_arena_destroy(&o.arena)
	free(o, o.allocator)
}

@(private)
Fields :: struct {
	service, options, client_encoding, fallback_application_name: string,
	specified: map[string]bool,
	host, hostaddr, port, user, password, dbname, application_name, passfile: string,
	connect_timeout, sslmode, sslnegotiation, target_session_attrs, channel_binding, require_auth: string,
	min_protocol_version, max_protocol_version: string,
	sslcert, sslkey, sslrootcert: string,
}

@(private)
set :: proc(f: ^Fields, key, value: string) -> Error {
	f.specified[key] = true
	switch key {
	case "service": f.service = value
	case "options": f.options = value
	case "client_encoding": f.client_encoding = value
	case "fallback_application_name": f.fallback_application_name = value
	case "min_protocol_version": f.min_protocol_version = value
	case "max_protocol_version": f.max_protocol_version = value
	case "host": f.host = value
	case "hostaddr": f.hostaddr = value
	case "port": f.port = value
	case "user": f.user = value
	case "password": f.password = value
	case "dbname": f.dbname = value
	case "application_name": f.application_name = value
	case "passfile": f.passfile = value
	case "require_auth": f.require_auth = value
	case "sslmode": f.sslmode = value
	case "sslnegotiation": f.sslnegotiation = value
	case "sslcert": f.sslcert = value
	case "sslkey": f.sslkey = value
	case "sslrootcert": f.sslrootcert = value
	case "connect_timeout": f.connect_timeout = value
	case "target_session_attrs": f.target_session_attrs = value
	case "channel_binding": f.channel_binding = value
	case: return .Unknown_Option
	}
	return .None
}

@(private)
decimal :: proc(s: string, limit: int) -> (n: int, err: Error) {
	if s == "" do return 0, .Invalid_Value
	for ch in s {
		if ch < '0' || ch > '9' do return 0, .Invalid_Value
		digit := int(ch-'0')
		if n > (limit-digit)/10 do return 0, .Invalid_Value
		n = n*10 + digit
	}
	return
}

@(private)
resolve :: proc(o: ^Options, f: Fields) -> Error {
	o.user, o.password, o.database = f.user, f.password, f.dbname
	o.application_name, o.passfile = f.application_name, f.passfile
	if o.application_name == "" do o.application_name = f.fallback_application_name
	o.service, o.options = f.service, f.options
	if f.client_encoding != "" && !strings.equal_fold(f.client_encoding, "utf8") && !strings.equal_fold(f.client_encoding, "utf-8") do return .Invalid_Value
	o.sslcert, o.sslkey, o.sslrootcert = f.sslcert, f.sslkey, f.sslrootcert
	if o.database == "" do o.database = o.user
	lo, lo_ok := p.parse_version(f.min_protocol_version)
	hi, hi_ok := p.parse_version(f.max_protocol_version)
	_, _, valid_range := p.version_range(lo, hi)
	if !lo_ok || !hi_ok || !valid_range do return .Invalid_Value
	o.min_protocol_version, o.max_protocol_version = lo, hi
	o.require_auth = parse_auth(f.require_auth) or_return
	switch f.sslmode {
	case "", "verify-full", "require":
	case "disable": o.disable_tls = true
	case: return .Invalid_Value
	}
	switch f.sslnegotiation {
	case "", "postgres":
	case "direct":
		if o.disable_tls do return .Invalid_Value
		o.direct_tls = true
	case: return .Invalid_Value
	}
	if (f.sslcert == "") != (f.sslkey == "") do return .Invalid_Value
	switch f.channel_binding {
	case "", "prefer":
	case "require": o.channel_binding = .Require
	case "disable": o.channel_binding = .Disable
	case: return .Invalid_Value
	}
	switch f.target_session_attrs {
	case "", "any":
	case "read-write": o.target = .Read_Write
	case "read-only": o.target = .Read_Only
	case "primary": o.target = .Primary
	case "standby": o.target = .Standby
	case "prefer-standby": o.target = .Prefer_Standby
	case: return .Invalid_Value
	}
	if f.connect_timeout != "" {
		seconds := decimal(f.connect_timeout, 2147483647) or_return
		o.timeout = time.Duration(seconds)*time.Second
	}
	hosts := strings.split(f.host if f.host != "" else "localhost", ",")
	addrs := strings.split(f.hostaddr, ",")
	if f.host == "" && f.hostaddr != "" {
		hosts = make([]string, len(addrs))
		for &host, i in hosts do host = addrs[i]
	} else if f.hostaddr != "" && len(addrs) != len(hosts) {
		return .Invalid_Value
	}
	ports := strings.split(f.port if f.port != "" else "5432", ",")
	if len(ports) != 1 && len(ports) != len(hosts) do return .Invalid_Value
	o.endpoints = make([]Endpoint, len(hosts))
	for &ep, i in o.endpoints {
		ep.host = hosts[i] if hosts[i] != "" else "localhost"
		if f.hostaddr != "" do ep.hostaddr = addrs[i]
		if ep.hostaddr != "" {
			valid := false
			if strings.index_byte(ep.hostaddr, ':') >= 0 {
				_, valid = net.parse_ip6_address(ep.hostaddr)
			} else {
				_, valid = net.parse_ip4_address(ep.hostaddr)
			}
			if !valid do return .Invalid_Value
		}
		raw := ports[i%len(ports)]
		ep.port = 5432
		if raw != "" do ep.port = decimal(raw, 65535) or_return
		if ep.port == 0 do return .Invalid_Value
		ep.password = o.password
	}
	return .None
}

parse :: proc(input: string, allocator := context.allocator) -> (^Options, Error) {
	return parse_internal(input, false, allocator)
}

@(private)
parse_internal :: proc(input: string, defaults: bool, allocator: mem.Allocator, services := "") -> (out: ^Options, err: Error) {
	if len(input) > 1024*1024 || strings.index_byte(input, 0) >= 0 do return nil, .Syntax
	o := new(Options, allocator)
	o.allocator = allocator
	defer if err != .None do destroy(o)
	mem.dynamic_arena_init(&o.arena, allocator, allocator, block_size = 8192, out_band_size = 4096)
	context.allocator = mem.dynamic_arena_allocator(&o.arena)
	f: Fields
	f.specified = make(map[string]bool)
	if defaults do environment(&f)
	s := strings.clone(input)
	if strings.has_prefix(s, "postgresql://") {
		uri(&f, s[13:]) or_return
	} else if strings.has_prefix(s, "postgres://") {
		uri(&f, s[11:]) or_return
	} else {
		keywords(&f, s) or_return
	}
	if f.service != "" {
		if defaults {
			load_service(&f) or_return
		} else {
			found := service_section(&f, services) or_return
			if !found do return nil, .Service
		}
	}
	resolve(o, f) or_return
	if defaults && o.password == "" do passwords(o) or_return
	return o, .None
}

@(private)
space :: proc(ch: byte) -> bool {
	return ch == ' ' || ch >= 9 && ch <= 13
}

// Like fe-connect.c conninfo_parse, unescape both quoted and bare values.
@(private)
keywords :: proc(f: ^Fields, s: string) -> Error {
	for i := 0; i < len(s); {
		for i < len(s) && space(s[i]) do i += 1
		if i == len(s) do break
		start := i
		for i < len(s) && !space(s[i]) && s[i] != '=' do i += 1
		key := s[start:i]
		for i < len(s) && space(s[i]) do i += 1
		if key == "" || i == len(s) || s[i] != '=' do return .Syntax
		i += 1
		for i < len(s) && space(s[i]) do i += 1
		quoted := i < len(s) && s[i] == '\''
		if quoted do i += 1
		value: [dynamic]byte
		for i < len(s) {
			if quoted && s[i] == '\'' || !quoted && space(s[i]) do break
			if s[i] == '\\' {
				i += 1
				if i == len(s) do return .Syntax
			}
			append(&value, s[i])
			i += 1
		}
		if quoted {
			if i == len(s) do return .Syntax
			i += 1
		}
		set(f, key, string(value[:])) or_return
	}
	return .None
}
