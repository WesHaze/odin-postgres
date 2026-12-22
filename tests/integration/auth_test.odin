package tests

import "core:os"
import "core:strings"
import "core:testing"
import pg "postgres:client"
import ssl "postgres:transport/openssl"

@(test)
openssl_channel_binding :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.disable_tls = false
	cfg.sslrootcert = os.get_env("PG_TEST_CERT", context.temp_allocator)
	standard, standard_err := pg.connect(cfg)
	if !testing.expectf(t, standard_err == nil, "root file %v", standard_err) do return
	pg.disconnect(standard)
	cfg.channel_binding = .Require
	missing, unsupported := pg.connect(cfg)
	pg.disconnect(missing)
	if !testing.expect(t, unsupported == pg.Error(pg.Failure.Unsupported)) do return
	lib: ssl.Context
	crypto := os.get_env("PG_TEST_CRYPTO", context.temp_allocator)
	library := os.get_env("PG_TEST_SSL", context.temp_allocator)
	if !testing.expect(t, ssl.init(&lib, crypto, library), "OpenSSL 3 unavailable") do return
	defer ssl.destroy(&lib)
	cfg.openssl = &lib
	wrong := cfg
	wrong.server_name = "wrong.example.test"
	rejected, mismatch := pg.connect(wrong)
	pg.disconnect(rejected)
	testing.expect(t, mismatch == pg.Error(pg.Failure.TLS))
	c, err := pg.connect(cfg)
	if !testing.expectf(t, err == nil, "OpenSSL and SCRAM PLUS %v", err) do return
	defer pg.disconnect(c)
	testing.expect(t, c.channel_bound)
	check_cancel(t, cfg)
	cfg.channel_binding = .Disable
	plain, plain_err := pg.connect(cfg)
	defer pg.disconnect(plain)
	testing.expect(t, plain_err == nil && !plain.channel_bound)
}

@(test)
password_methods :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.disable_tls = false
	cfg.sslrootcert = os.get_env("PG_TEST_CERT", context.temp_allocator)
	cfg.database = "postgres"
	for user in ([]string{"fixture_clear", "fixture_md5"}) {
		cfg.user = user
		cfg.allow_password, cfg.allow_md5 = false, false
		denied, e := pg.connect(cfg)
		pg.disconnect(denied)
		if !testing.expectf(t, e == pg.Error(pg.Failure.Unsupported), "default %s: %v", user, e) do return
		cfg.allow_password, cfg.allow_md5 = user == "fixture_clear", user == "fixture_md5"
		c, err := pg.connect(cfg)
		pg.disconnect(c)
		testing.expectf(t, err == nil, "opt-in %s: %v", user, err)
	}
	cfg.user = "fixture_unicode"
	cfg.password = strings.concatenate({"a\u00adb", cfg.password}, context.temp_allocator)
	c, err := pg.connect(cfg)
	defer pg.disconnect(c)
	testing.expectf(t, err == nil, "SASLprep %v", err)
}
