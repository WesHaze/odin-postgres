package client

import "core:crypto"
import "core:crypto/hash"
import "core:crypto/hmac"
import "core:crypto/pbkdf2"
import "core:encoding/base64"
import "core:fmt"
import "core:strconv"
import "core:strings"
import p "../protocol"

@(private)
Scram :: struct {
	stage:     int,
	nonce:     string,
	first:     string,
	signature: [32]byte,
}

// PostgreSQL uses the startup user, so the SCRAM username is empty.
@(private)
authenticate :: proc(c: ^Connection, a: ^Scram, code: int, r: ^p.Reader, password: string) -> Error {
	b := &c.output
	switch code {
	case 10:
		if a.stage != 0 || password == "" do return Failure.Authentication
		found, terminated := false, false
		for len(r.data) > 0 && !r.bad {
			method := p.read_string(r)
			if method == "" {
				terminated = true
				break
			}
			if method == "SCRAM-SHA-256" do found = true
		}
		if !terminated || !p.done(r^) do return Failure.Protocol
		if !found do return Failure.Unsupported
		random: [18]byte
		crypto.rand_bytes(random[:])
		a.nonce = base64.encode(random[:])
		a.first = fmt.aprintf("n=,r=%s", a.nonce)
		first := fmt.aprintf("n,,%s", a.first)
		pos := p.begin(b, 'p')
		p.put_string(b, "SCRAM-SHA-256")
		p.put32(b, len(first))
		append(b, ..transmute([]byte)first)
		p.finish(b, pos)
		a.stage = 1
		return send(c)
	case 11:
		if a.stage != 1 || len(r.data) > 8192 do return Failure.Authentication
		challenge := string(r.data)
		parts := strings.split(challenge, ",")
		if len(parts) != 3 || !strings.has_prefix(parts[0], "r=") ||
		   !strings.has_prefix(parts[1], "s=") || !strings.has_prefix(parts[2], "i=") {
			return Failure.Authentication
		}
		nonce := parts[0][2:]
		if !strings.has_prefix(nonce, a.nonce) || len(nonce) <= len(a.nonce) do return Failure.Authentication
		salt, err := base64.decode(parts[1][2:])
		count, ok := strconv.parse_int(parts[2][2:], 10)
		if err != nil || len(salt) == 0 || !ok || count < 4096 || count > 1000000 do return Failure.Authentication
		last := fmt.aprintf("c=biws,r=%s", nonce)
		message := fmt.aprintf("%s,%s,%s", a.first, challenge, last)
		salted, client, stored, server, proof: [32]byte
		defer crypto.zero_explicit(&salted, 32)
		defer crypto.zero_explicit(&client, 32)
		defer crypto.zero_explicit(&server, 32)
		pbkdf2.derive(.SHA256, transmute([]byte)password, salt, u32(count), salted[:])
		hmac.sum(.SHA256, client[:], transmute([]byte)string("Client Key"), salted[:])
		_ = hash.hash_bytes_to_buffer(.SHA256, client[:], stored[:])
		hmac.sum(.SHA256, proof[:], transmute([]byte)message, stored[:])
		for v, i in client do proof[i] ~= v
		hmac.sum(.SHA256, server[:], transmute([]byte)string("Server Key"), salted[:])
		hmac.sum(.SHA256, a.signature[:], transmute([]byte)message, server[:])
		response := fmt.aprintf("%s,p=%s", last, base64.encode(proof[:]))
		pos := p.begin(b, 'p')
		append(b, ..transmute([]byte)response)
		p.finish(b, pos)
		a.stage = 2
		return send(c)
	case 12:
		if a.stage != 2 || len(r.data) != 46 || string(r.data[:2]) != "v=" do return Failure.Authentication
		sig, err := base64.decode(string(r.data[2:]))
		if err != nil || crypto.compare_constant_time(a.signature[:], sig) != 1 do return Failure.Authentication
		a.stage = 3
		return nil
	case:
		return Failure.Unsupported
	}
}
