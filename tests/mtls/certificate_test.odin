package tests

import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import pg "postgres:client"
import ssl "postgres:transport/openssl"

@(test)
client_certificate :: proc(t: ^testing.T) {
	a := context.temp_allocator
	lib: ssl.Context
	if !testing.expect(t, ssl.init(&lib, os.get_env("PG_TEST_CRYPTO", a), os.get_env("PG_TEST_SSL", a))) do return
	defer ssl.destroy(&lib)
	port, valid := strconv.parse_int(os.get_env("PG_TEST_PORT", a))
	if !testing.expect(t, valid) do return
	cfg := pg.Config{
		host = "127.0.0.1",
		port = port,
		user = "fixture_cert",
		database = "postgres",
		server_name = "db.example.test",
		openssl = &lib,
		sslrootcert = os.get_env("PG_TEST_CERT", a),
	}
	denied, no_cert := pg.connect(cfg)
	pg.disconnect(denied)
	testing.expect(t, no_cert != nil)
	cfg.sslcert = os.get_env("PG_TEST_CLIENT_CERT", a)
	cfg.sslkey = os.get_env("PG_TEST_CLIENT_KEY", a)
	c, err := pg.connect(cfg)
	if !testing.expectf(t, err == nil, "certificate authentication: %v", err) do return
	defer pg.disconnect(c)
	res, query_err := pg.query(c, "SELECT client_dn FROM pg_stat_ssl WHERE pid = pg_backend_pid()")
	defer pg.destroy(&res)
	testing.expect(t, query_err == nil && res.rows == 1 && strings.contains(res.cells[0].text, "CN=fixture_cert"))
	cfg.require_auth = {methods = {.None}, exclude = true}
	denied_cert, no_challenge := pg.connect(cfg)
	pg.disconnect(denied_cert)
	testing.expect(t, no_challenge == pg.Error(pg.Failure.Authentication))
	cfg.require_auth = {methods = {.None}}
	cfg.channel_binding = .Require
	other, unbound := pg.connect(cfg)
	pg.disconnect(other)
	testing.expect(t, unbound == pg.Error(pg.Failure.Authentication))
}
