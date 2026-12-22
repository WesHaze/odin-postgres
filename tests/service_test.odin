package tests

import "core:testing"
import ci "postgres:conninfo"
import pg "postgres:client"

// fe-connect.c parseServiceFile stops at the next group and keeps the first
// value for each option. Explicit connection-string values take precedence.
@(test)
named_service :: proc(t: ^testing.T) {
	file :: "# Test configuration\r\n[ignored]\r\nunknown=bad\r\n  [app]\nuser=first\nuser=second\nhost=server\nport=5439\ndbname=from_file\npassword=from_file\napplication_name=service app\noptions=-c search_path=public\n[app]\nsslmode=disable\n"
	input := "postgresql://alice@explicit:5400/db?service=app&password="
	o, err := ci.parse_service(input, file)
	defer ci.destroy(o)
	if !testing.expect(t, err == .None) do return
	testing.expect(t, o.user == "alice" && o.password == "" && o.database == "db")
	testing.expect(t, o.endpoints[0].host == "explicit" && o.endpoints[0].port == 5400)
	cfg := pg.config_from_options(o)
	testing.expect(t, cfg.options == "-c search_path=public" && cfg.application_name == "service app" && !cfg.disable_tls)
	other, e := ci.parse_service("service=app", file)
	defer ci.destroy(other)
	if !testing.expect(t, e == .None) do return
	testing.expect(t, other.service == "app" && other.user == "first" && other.endpoints[0].port == 5439)
	for malformed in ([]string{"[other]\nuser=bad", "[app]\nno_equals", "[app]\nservice=recursive", "[app]\nunknown=bad", "[app]\nuser=u\x00x", "[app]\nclient_encoding=LATIN1"}) {
		bad, failure := ci.parse_service("service=app", malformed)
		ci.destroy(bad)
		testing.expect(t, bad == nil && failure != .None)
	}
	unresolved, reason := ci.parse("service=app")
	ci.destroy(unresolved)
	testing.expect(t, unresolved == nil && reason == .Service)
}
