package conninfo

import "core:strings"

// None means AuthenticationOk without a preceding challenge, including
// trust and certificate-only logins. SCRAM covers both SCRAM variants.
Auth_Method :: enum {None, SCRAM, Password, MD5}
Auth_Policy :: struct {
	methods: bit_set[Auth_Method],
	exclude: bool,
}

// The zero policy imposes no extra restriction. Legacy password methods
// still require an explicit opt-in and verified TLS in the client.
permits :: proc(policy: Auth_Policy, method: Auth_Method) -> bool {
	return policy.methods == {} || (method in policy.methods) != policy.exclude
}

// Mirror fe-connect.c's require_auth list rules for supported methods.
// A list may contain either inclusions or exclusions, and no duplicates.
parse_auth :: proc(input: string) -> (policy: Auth_Policy, err: Error) {
	if input == "" do return
	policy.exclude = input[0] == '!'
	remaining := input
	for {
		item, comma, rest := strings.partition(remaining, ",")
		if item == "" || (item[0] == '!') != policy.exclude do return {}, .Invalid_Value
		if policy.exclude do item = item[1:]
		method: Auth_Method
		switch item {
		case "none": method = .None
		case "scram-sha-256": method = .SCRAM
		case "password": method = .Password
		case "md5": method = .MD5
		case: return {}, .Invalid_Value
		}
		if method in policy.methods do return {}, .Invalid_Value
		policy.methods += {method}
		if comma == "" do return
		remaining = rest
	}
}
