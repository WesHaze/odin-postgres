package tests

import "core:testing"
import ci "postgres:conninfo"

@(test)
auth_options :: proc(t: ^testing.T) {
	parsed, err := ci.parse("postgresql://db/app?require_auth=scram-sha-256,none&sslnegotiation=direct&sslmode=verify-full")
	defer ci.destroy(parsed)
	if !testing.expect(t, err == .None && parsed.direct_tls) do return
	testing.expect(t, ci.permits(parsed.require_auth, .SCRAM) && ci.permits(parsed.require_auth, .None))
	testing.expect(t, !ci.permits(parsed.require_auth, .Password) && !ci.permits(parsed.require_auth, .MD5))
	for spec in ([]string{"!none,!md5", "scram-sha-256,password"}) {
		policy, e := ci.parse_auth(spec)
		testing.expect(t, e == .None && ci.permits(policy, .SCRAM) && ci.permits(policy, .Password))
		testing.expect(t, !ci.permits(policy, .None) && !ci.permits(policy, .MD5))
	}
	for spec in ([]string{"none,none", "password,!md5", "!password,none", "!md5,!md5", "!", ",none", "none,", "bad", "scram-sha-256, md5"}) {
		_, e := ci.parse_auth(spec)
		testing.expectf(t, e == .Invalid_Value, "invalid require_auth %q", spec)
	}
	for spec in ([]string{"sslnegotiation=unknown", "sslmode=disable sslnegotiation=direct", "require_auth=md5,md5"}) {
		o, e := ci.parse(spec)
		ci.destroy(o)
		testing.expect(t, e == .Invalid_Value)
	}
}
