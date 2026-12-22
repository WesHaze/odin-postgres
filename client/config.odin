package client

import "core:crypto/cert_store"
import "core:strings"
import "core:time"
import "../conninfo"
import p "../protocol"
import "../transport/openssl"

Protocol_Version :: p.Version
Endpoint :: conninfo.Endpoint
Target :: conninfo.Target
Channel_Binding :: conninfo.Binding
Auth_Method :: conninfo.Auth_Method
Auth_Policy :: conninfo.Auth_Policy

Config :: struct {
	min_protocol_version, max_protocol_version: Protocol_Version,
	endpoints:                      []Endpoint,
	target:                         Target,
	channel_binding:                Channel_Binding,
	require_auth:                   Auth_Policy,
	sslcert, sslkey, sslrootcert:   string,
	openssl:                        ^openssl.Context,
	allow_password, allow_md5:      bool,
	application_name, options:      string,
	notice:                         Notice_Proc,
	notice_data:                    rawptr,
	host, user, database, password: string,
	port:                           int,
	disable_tls:                    bool,
	direct_tls:                     bool,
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

// The options own all strings and endpoints. Keep them alive for pool lifetime.
config_from_options :: proc(o: ^conninfo.Options) -> Config {
	if o == nil do return {}
	return {
		min_protocol_version = o.min_protocol_version,
		max_protocol_version = o.max_protocol_version,
		endpoints = o.endpoints,
		user = o.user,
		database = o.database,
		application_name = o.application_name,
		options = o.options,
		password = o.password,
		disable_tls = o.disable_tls,
		direct_tls = o.direct_tls,
		sslcert = o.sslcert,
		sslkey = o.sslkey,
		sslrootcert = o.sslrootcert,
		connect_timeout = o.timeout,
		target = o.target,
		channel_binding = o.channel_binding,
		require_auth = o.require_auth,
	}
}

@(private)
valid_config :: proc(cfg: Config) -> bool {
	_, _, ok := p.version_range(cfg.min_protocol_version, cfg.max_protocol_version)
	if !ok do return false
	if cfg.host == "" && len(cfg.endpoints) == 0 || cfg.user == "" || cfg.port < 0 || cfg.port > 65535 do return false
	if cfg.statement_cache_capacity < 0 || cfg.statement_cache_capacity > 1024 do return false
	if cfg.connect_timeout < 0 || cfg.query_timeout < 0 do return false
	if cfg.statement_timeout < 0 || cfg.statement_timeout > 2147483647*time.Millisecond do return false
	if cfg.disable_tls && (cfg.direct_tls || cfg.channel_binding == .Require || cfg.sslcert != "" || cfg.sslrootcert != "") do return false
	if (cfg.sslcert == "") != (cfg.sslkey == "") || cfg.sslrootcert != "" && cfg.roots != nil do return false
	for s in ([]string{cfg.host, cfg.user, cfg.password, cfg.database, cfg.server_name, cfg.application_name, cfg.options, cfg.sslcert, cfg.sslkey, cfg.sslrootcert}) {
		if strings.index_byte(s, 0) >= 0 do return false
	}
	for ep in cfg.endpoints {
		if ep.host == "" || ep.port < 0 || ep.port > 65535 do return false
		if strings.index_byte(ep.host, 0) >= 0 || strings.index_byte(ep.hostaddr, 0) >= 0 || strings.index_byte(ep.password, 0) >= 0 do return false
	}
	return true
}

// Like PQconnectPoll, exhaust hosts before falling back to any server for
// prefer-standby. Never send credentials to a second host after auth rejection.
connect :: proc(cfg: Config, allocator := context.allocator) -> (^Connection, Error) {
	if !valid_config(cfg) do return nil, Failure.Invalid_Config
	hosts := cfg.endpoints
	single := [1]Endpoint{{host = cfg.host, port = cfg.port}}
	if len(hosts) == 0 do hosts = single[:]
	target := cfg.target
	last: Error = Failure.Connect
	for {
		for host in hosts {
			attempt := cfg
			attempt.host = host.host
			if host.hostaddr != "" {
				attempt.host = host.hostaddr
				if attempt.server_name == "" do attempt.server_name = host.host
			}
			if host.port != 0 do attempt.port = host.port
			if host.password != "" do attempt.password = host.password
			start := time.tick_now()
			c, err := connect_one(attempt, allocator)
			if err != nil {
				if e, ok := err.(Server_Error); ok && string(e.code[:2]) == "28" do return nil, err
				if err == Error(Failure.Authentication) do return nil, err
				last = err
				continue
			}
			last = check_target(c, target, start, cfg.connect_timeout)
			if last == nil do return c, nil
			if last == Error(Failure.Protocol) || last == Error(Failure.Timeout) do c.broken = true
			disconnect(c)
		}
		if target != .Prefer_Standby do break
		target = .Any
	}
	return nil, last
}

// A target probe is part of connecting. Some servers and proxies do not
// report in_hot_standby or default_transaction_read_only during startup.
@(private)
check_target :: proc(c: ^Connection, target: Target, start: time.Tick, timeout: time.Duration) -> Error {
	if target == .Any do return nil
	standby, known := parameter(c, "in_hot_standby")
	read_only, reported := parameter(c, "default_transaction_read_only")
	check_write := target == .Read_Write || target == .Read_Only
	if known && standby != "on" && standby != "off" do return Failure.Protocol
	if reported && read_only != "on" && read_only != "off" do return Failure.Protocol
	matches: bool
	if !known || check_write && !reported {
		saved := c.query_timeout
		defer c.query_timeout = saved
		if timeout > 0 {
			left := timeout-time.tick_since(start)
			if left <= 0 do return Failure.Timeout
			if saved == 0 || left < saved do c.query_timeout = left
		}
		sql := "SHOW transaction_read_only" if check_write else "SELECT pg_catalog.pg_is_in_recovery()"
		res := query_connection(c, sql) or_return
		defer destroy(&res)
		if len(res.cells) != 1 || res.cells[0].is_null do return Failure.Protocol
		value := res.cells[0].text
		if check_write {
			if value != "on" && value != "off" do return Failure.Protocol
			matches = (value == "on") == (target == .Read_Only)
		} else {
			if value != "t" && value != "f" do return Failure.Protocol
			matches = (value == "t") == (target != .Primary)
		}
	} else if check_write {
		matches = (standby == "on" || read_only == "on") == (target == .Read_Only)
	} else {
		matches = (standby == "on") == (target != .Primary)
	}
	if !matches do return Failure.Target
	return nil
}
