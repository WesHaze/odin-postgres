package tests

import "core:os"
import "core:strconv"
import "core:testing"
import pg "postgres:client"
import ssl "postgres:transport/openssl"

@(test)
direct_tls :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.direct_tls = true
	invalid, disabled := pg.connect(cfg)
	pg.disconnect(invalid)
	if !testing.expect(t, disabled == pg.Error(pg.Failure.Invalid_Config)) do return
	cfg.disable_tls = false
	cfg.sslrootcert = os.get_env("PG_TEST_CERT", context.temp_allocator)
	cfg.require_auth.methods = {.SCRAM}
	major, valid := strconv.parse_int(os.get_env("PG_TEST_MAJOR", context.temp_allocator))
	if !testing.expect(t, valid) do return
	lib: ssl.Context
	a := context.temp_allocator
	if !testing.expect(t, ssl.init(&lib, os.get_env("PG_TEST_CRYPTO", a), os.get_env("PG_TEST_SSL", a))) do return
	defer ssl.destroy(&lib)
	for adapter in ([]^ssl.Context{nil, &lib}) {
		cfg.openssl = adapter
		cfg.channel_binding = .Require if adapter != nil else .Prefer
		c, err := pg.connect(cfg)
		defer pg.disconnect(c)
		if major < 17 {
			testing.expectf(t, err == pg.Error(pg.Failure.TLS) && c == nil, "pre-17 direct TLS %v", err)
			continue
		}
		if !testing.expectf(t, err == nil && c.auth_method == .SCRAM, "direct TLS %v", err) do return
		testing.expect(t, c.channel_bound == (adapter != nil))
		check_cancel(t, cfg)
		wrong := cfg
		wrong.server_name = "wrong.example.test"
		failed, name_err := pg.connect(wrong)
		pg.disconnect(failed)
		testing.expect(t, name_err == pg.Error(pg.Failure.TLS))
	}
}

@(test)
require_auth :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.disable_tls = false
	cfg.database = "postgres"
	cfg.sslrootcert = os.get_env("PG_TEST_CERT", context.temp_allocator)
	methods := []pg.Auth_Method{.SCRAM, .MD5, .Password}
	for user, i in ([]string{"postgres", "fixture_md5", "fixture_clear"}) {
		method := methods[i]
		cfg.user = user
		cfg.require_auth = {methods = {method}, exclude = true}
		rejected, denied := pg.connect(cfg)
		pg.disconnect(rejected)
		if !testing.expectf(t, denied == pg.Error(pg.Failure.Authentication), "deny %s %v", user, denied) do return
		cfg.require_auth = {methods = {method}}
		c, err := pg.connect(cfg)
		defer pg.disconnect(c)
		testing.expectf(t, err == nil && c.auth_method == method, "allow %s %v", user, err)
		if method != .SCRAM {
			cfg.require_auth = {methods = {.None}, exclude = true}
			legacy, policy_err := pg.connect(cfg)
			pg.disconnect(legacy)
			testing.expect(t, policy_err == pg.Error(pg.Failure.Unsupported))
		}
	}
}
