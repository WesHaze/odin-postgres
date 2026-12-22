// SCRAM-SHA-256 proof construction, independent of sockets and PostgreSQL
// message framing. Use a scratch allocator for the entire authentication.
package scram

import "core:crypto"
import "core:crypto/hash"
import "core:crypto/hmac"
import "core:crypto/pbkdf2"
import "core:encoding/base64"
import "core:fmt"
import "core:strconv"
import "core:strings"
import "../../saslprep"

Stage :: enum {Initial, Nonce_Sent, Proof_Sent, Verified, Failed}

Client :: struct {
	stage: Stage,
	nonce, first, binding: string,
	signature: [32]byte,
}

// PostgreSQL already sent the username in StartupMessage.
first :: proc(a: ^Client, digest: []byte = nil, support := false) -> string {
	a^ = {stage = .Nonce_Sent}
	random: [18]byte
	crypto.rand_bytes(random[:])
	a.nonce = base64.encode(random[:])
	a.first = fmt.aprintf("n=,r=%s", a.nonce)
	header := "y,," if support else "n,,"
	if len(digest) != 0 do header = "p=tls-server-end-point,,"
	input := make([]byte, len(header)+len(digest))
	copy(input, transmute([]byte)header)
	copy(input[len(header):], digest)
	a.binding = base64.encode(input)
	return fmt.aprintf("%s%s", header, a.first)
}

proof :: proc(a: ^Client, challenge, password: string) -> (string, bool) {
	if a.stage != .Nonce_Sent do return "", false
	a.stage = .Failed
	if len(challenge) > 8192 || a.nonce == "" || password == "" do return "", false
	parts := strings.split(challenge, ",")
	if len(parts) != 3 || !strings.has_prefix(parts[0], "r=") ||
	   !strings.has_prefix(parts[1], "s=") || !strings.has_prefix(parts[2], "i=") {
		return "", false
	}
	nonce := parts[0][2:]
	if !strings.has_prefix(nonce, a.nonce) || len(nonce) <= len(a.nonce) do return "", false
	for ch in nonce {
		if ch < 33 || ch > 126 do return "", false
	}
	for ch in parts[2][2:] {
		if ch < '0' || ch > '9' do return "", false
	}
	salt, err := base64.decode(parts[1][2:])
	count, ok := strconv.parse_int(parts[2][2:], 10)
	if err != nil || len(salt) == 0 || !ok || count < 4096 || count > 1000000 do return "", false
	last := fmt.aprintf("c=%s,r=%s", a.binding, nonce)
	message := fmt.aprintf("%s,%s,%s", a.first, challenge, last)
	salted, client, stored, server, proof_bytes: [32]byte
	defer crypto.zero_explicit(&salted, 32)
	defer crypto.zero_explicit(&client, 32)
	defer crypto.zero_explicit(&server, 32)
	defer crypto.zero_explicit(&proof_bytes, 32)
	secret := password
	if normalized, usable := saslprep.prepare(password); usable do secret = normalized
	pbkdf2.derive(.SHA256, transmute([]byte)secret, salt, u32(count), salted[:])
	hmac.sum(.SHA256, client[:], transmute([]byte)string("Client Key"), salted[:])
	_ = hash.hash_bytes_to_buffer(.SHA256, client[:], stored[:])
	hmac.sum(.SHA256, proof_bytes[:], transmute([]byte)message, stored[:])
	for v, i in client do proof_bytes[i] ~= v
	hmac.sum(.SHA256, server[:], transmute([]byte)string("Server Key"), salted[:])
	hmac.sum(.SHA256, a.signature[:], transmute([]byte)message, server[:])
	a.stage = .Proof_Sent
	return fmt.aprintf("%s,p=%s", last, base64.encode(proof_bytes[:])), true
}

verify :: proc(a: ^Client, final: string) -> bool {
	if a.stage != .Proof_Sent do return false
	a.stage = .Failed
	defer crypto.zero_explicit(&a.signature, len(a.signature))
	if len(final) != 46 || final[:2] != "v=" do return false
	sig, err := base64.decode(final[2:])
	if err != nil || len(sig) != len(a.signature) || crypto.compare_constant_time(a.signature[:], sig) != 1 do return false
	a.stage = .Verified
	return true
}
