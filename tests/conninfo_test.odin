package tests

import "core:testing"
import "core:time"
import "core:fmt"
import "core:os"
import "core:strings"
import ci "postgres:conninfo"
import pg "postgres:client"

// Adapted from PostgreSQL src/interfaces/libpq/t/001_uri.pl.
@(test)
connection_strings :: proc(t: ^testing.T) {
	o, err := ci.parse("postgresql://db%20user:p%40ss@%68ost:12345,[::1],third:5433/d%2Fb?u%73er=new&application_name=a+b&connect_timeout=3&target_session_attrs=prefer-standby")
	defer ci.destroy(o)
	if !testing.expect(t, err == .None && len(o.endpoints) == 3) do return
	testing.expect(t, o.user == "new" && o.password == "p@ss" && o.database == "d/b" && o.application_name == "a+b")
	testing.expect(t, o.endpoints[0].host == "host" && o.endpoints[0].port == 12345 && o.endpoints[1].host == "::1")
	testing.expect(t, o.endpoints[1].port == 5432 && o.endpoints[2].port == 5433)
	cfg := pg.config_from_options(o)
	testing.expect(t, cfg.connect_timeout == 3*time.Second && cfg.target == .Prefer_Standby && !cfg.disable_tls)
	spaced, spacing := ci.parse("postgresql://host/db?  user = alice & port = 5433 & application_name = %20a%20b%20 ")
	defer ci.destroy(spaced)
	testing.expect(t, spacing == .None && spaced.user == "alice" && spaced.endpoints[0].port == 5433 && spaced.application_name == " a b ")
	k, e := ci.parse("host = a,b port=6000 user=one user='two words' password='p\\'wd\\\\' application_name=test\\ run sslmode=disable")
	defer ci.destroy(k)
	if !testing.expect(t, e == .None && len(k.endpoints) == 2) do return
	testing.expect(t, k.endpoints[1].port == 6000 && k.user == "two words" && k.database == k.user)
	testing.expect(t, k.application_name == "test run" && k.password == "p'wd\\" && k.disable_tls)
	for s in ([]string{"postgres://h/d b", "postgres://h?application_name=a b", "postgres://[::1", "postgres://[]", "postgres://[::1]x", "postgres://h?user=x=y",
		"postgresql://a%00b", "postgres://%ff%2", "postgres://h?unknown", "postgres://h?x=3",
		"host=a,b port=1,2,3", "user='oops", "host=a\x00", "port=0", "sslmode=typo", "port=65536", "user=x\\"}) {
		bad, failure := ci.parse(s)
		testing.expectf(t, bad == nil && failure != .None, "expected rejection of %q", s)
		ci.destroy(bad)
	}
}

@(test)
connection_addresses :: proc(t: ^testing.T) {
	o, err := ci.parse("host=first,second hostaddr=127.0.0.1,::1 port=5433,5434 user=u")
	defer ci.destroy(o)
	if !testing.expect(t, err == .None && len(o.endpoints) == 2) do return
	testing.expect(t, o.endpoints[0].host == "first" && o.endpoints[0].hostaddr == "127.0.0.1")
	testing.expect(t, o.endpoints[1].host == "second" && o.endpoints[1].hostaddr == "::1" && o.endpoints[1].port == 5434)
	a, e := ci.parse("hostaddr=127.0.0.1,::1 user=u")
	defer ci.destroy(a)
	if testing.expect(t, e == .None && len(a.endpoints) == 2) do testing.expect(t, a.endpoints[1].host == "::1")
	for s in ([]string{"host=a,b hostaddr=127.0.0.1", "hostaddr=example.com", "port=99999999999999999999999999999999999"}) {
		bad, failure := ci.parse(s)
		testing.expectf(t, bad == nil && failure != .None, "expected rejection of %q", s)
		ci.destroy(bad)
	}
}

@(test)
password_file_loading :: proc(t: ^testing.T) {
	f, err := os.create_temp_file("", "odin-pg-pass-*")
	if !testing.expect(t, err == nil) do return
	path := strings.clone(os.name(f))
	defer delete(path)
	defer os.remove(path)
	_, write_err := os.write_string(f, "first:5432:db:u:firstpass\nsecond:5432:db:u:secondpass\n")
	os.close(f)
	if !testing.expect(t, write_err == nil) do return
	when ODIN_OS != .Windows do testing.expect(t, os.chmod(path, {.Read_User, .Write_User}) == nil)
	escaped, allocated := strings.replace_all(path, "\\", "\\\\")
	defer if allocated do delete(escaped)
	input := fmt.aprintf("host=first,second port=5432 hostaddr='' service='' client_encoding=UTF8 min_protocol_version=3.0 max_protocol_version=3.0 user=u dbname=db sslmode=verify-full sslcert='' sslkey='' connect_timeout=3 channel_binding=prefer target_session_attrs=any password='' passfile='%s'", escaped)
	defer delete(input)
	o, load_err := ci.load(input)
	defer ci.destroy(o)
	if !testing.expect(t, load_err == .None && len(o.endpoints) == 2) do return
	testing.expect(t, o.endpoints[0].password == "firstpass" && o.endpoints[1].password == "secondpass")
	when ODIN_OS != .Windows {
		testing.expect(t, os.chmod(path, {.Read_User, .Write_User, .Read_Group}) == nil)
		insecure, insecure_err := ci.load(input)
		defer ci.destroy(insecure)
		if testing.expect(t, insecure_err == .None) do testing.expect(t, insecure.endpoints[0].password == "")
	}
}

@(test)
password_matching :: proc(t: ^testing.T) {
	data := "# ignore\nhost:5432:db:other:wrong\n\\:\\:1:*:db:user:p\\:ass\\\\1\r\n*:*:*:*:fallback\n"
	pass, ok := ci.match_password(data, "::1", 5432, "db", "user")
	defer delete(pass)
	testing.expect(t, ok && pass == "p:ass\\1")
	fallback, found := ci.match_password(data, "host", 5432, "other", "user")
	defer delete(fallback)
	testing.expect(t, found && fallback == "fallback")
	trailing, trailing_found := ci.match_password("*:*:*:*:abc:def", "h", 1, "d", "u")
	defer delete(trailing)
	testing.expect(t, trailing_found && trailing == "abc")
}
