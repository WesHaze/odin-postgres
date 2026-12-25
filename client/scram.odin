package client

import "core:crypto"
import "core:crypto/legacy/md5"
import "core:encoding/hex"
import "core:fmt"
import "../conninfo"
import "../transport"
import p "../protocol"
import "../protocol/scram"

@(private)
Scram :: struct {
	client: scram.Client,
	plus: bool,
}

// Only available over verified TLS and by explicit request.
@(private)
legacy_password :: proc(cfg: Config, salt: []byte) -> string {
	ctx: md5.Context
	digest: [16]byte
	defer crypto.zero_explicit(&digest, 16)
	md5.init(&ctx)
	md5.update(&ctx, transmute([]byte)cfg.password)
	md5.update(&ctx, transmute([]byte)cfg.user)
	md5.final(&ctx, digest[:])
	inner := hex.encode(digest[:])
	defer crypto.zero_explicit(raw_data(inner), len(inner))
	md5.init(&ctx)
	md5.update(&ctx, inner)
	md5.update(&ctx, salt)
	md5.final(&ctx, digest[:])
	return fmt.aprintf("md5%s", string(hex.encode(digest[:])))
}

@(private)
authenticate :: proc(c: ^Connection, a: ^Scram, code: int, r: ^p.Reader, cfg: Config) -> Error {
	if c.auth_method == .Password || c.auth_method == .MD5 do return Failure.Authentication
	b := &c.output
	switch code {
	case 3, 5:
		if a.client.stage != .Initial || cfg.password == "" || cfg.disable_tls || cfg.channel_binding == .Require do return Failure.Authentication
		method := Auth_Method.Password if code == 3 else Auth_Method.MD5
		if !conninfo.permits(cfg.require_auth, method) do return Failure.Authentication
		// An exclusion list can narrow the default policy, never enable a
		// password challenge that the caller did not explicitly opt into.
		opt_in := cfg.allow_password if code == 3 else cfg.allow_md5
		if !opt_in && (cfg.require_auth.exclude || method not_in cfg.require_auth.methods) do return Failure.Unsupported
		if code == 3 && !p.done(r^) || code == 5 && len(r.data) != 4 do return Failure.Protocol
		password := cfg.password
		if code == 5 do password = legacy_password(cfg, r.data)
		p.cstring_message(b, 'p', password)
		c.auth_method = method
		return nil
	case 10:
		if a.client.stage != .Initial || cfg.password == "" do return Failure.Authentication
		if !conninfo.permits(cfg.require_auth, .SCRAM) do return Failure.Authentication
		found, plus, terminated := false, false, false
		for len(r.data) > 0 && !r.bad {
			method := p.read_string(r)
			if method == "" {
				terminated = true
				break
			}
			if method == "SCRAM-SHA-256" do found = true
			if method == "SCRAM-SHA-256-PLUS" do plus = true
		}
		if !terminated || !p.done(r^) do return Failure.Protocol
		if plus && cfg.disable_tls do return Failure.Authentication
		tls := &c.socket.external
		support := tls.length > 0 && cfg.channel_binding != .Disable
		a.plus = plus && support
		if cfg.channel_binding == .Require && !a.plus do return Failure.Authentication
		if !a.plus && !found do return Failure.Unsupported
		digest: []byte
		if a.plus do digest = tls.digest[:tls.length]
		first := scram.first(&a.client, digest, support)
		pos := p.begin(b, 'p')
		p.put_string(b, "SCRAM-SHA-256-PLUS" if a.plus else "SCRAM-SHA-256")
		p.put32(b, len(first))
		append(b, ..transmute([]byte)first)
		p.finish(b, pos)
		return nil
	case 11:
		response, ok := scram.proof(&a.client, string(r.data), cfg.password)
		if !ok do return Failure.Authentication
		pos := p.begin(b, 'p')
		append(b, ..transmute([]byte)response)
		p.finish(b, pos)
		return nil
	case 12:
		if !scram.verify(&a.client, string(r.data)) do return Failure.Authentication
		c.auth_method = .SCRAM
		c.channel_bound = a.plus
		return nil
	case:
		return Failure.Unsupported
	}
}

@(private)
clear_auth :: proc(c: ^Connection) {
	if len(c.output) > 0 do crypto.zero_explicit(raw_data(c.output), len(c.output))
	clear(&c.output)
}

@(private)
send_auth :: proc(c: ^Connection) -> Error {
	defer clear_auth(c)
	if !transport.write_all(&c.socket, c.output[:]) do return Failure.IO
	return nil
}
