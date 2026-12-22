package tests

import "core:mem"
import "core:strings"
import "core:testing"
import scram "postgres:protocol/scram"

// RFC 7677, section 3. Use its fixed first message for an independent vector.
// Normal PostgreSQL clients generate a fresh nonce and omit the username.
@(test)
scram_transcript :: proc(t: ^testing.T) {
	scratch: mem.Dynamic_Arena
	mem.dynamic_arena_init(&scratch)
	defer mem.dynamic_arena_destroy(&scratch)
	context.allocator = mem.dynamic_arena_allocator(&scratch)
	nonce :: "rOprNGfwEbeRWgbNEkqO"
	combined :: nonce + "%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0"
	challenge :: "r=" + combined + ",s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096"
	answer :: "c=biws,r=" + combined + ",p=dHzbZapWIk4jUhN+Ute9ytag9zjfMHgsqmmiz7AndVQ="
	final :: "v=6rriTRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4="
	fixed := scram.Client{stage = .Nonce_Sent, nonce = nonce, first = "n=user,r=" + nonce, binding = "biws"}
	a := fixed
	response, ok := scram.proof(&a, challenge, "pencil")
	testing.expect(t, ok && response == answer && a.stage == .Proof_Sent)
	testing.expect(t, scram.verify(&a, final) && a.stage == .Verified)
	testing.expect(t, !scram.verify(&a, final))
	a = fixed
	_, ok = scram.proof(&a, challenge, "pencil")
	testing.expect(t, ok && !scram.verify(&a, "v=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="))
	testing.expect(t, a.stage == .Failed && !scram.verify(&a, final))
}

// fe-auth-scram.c only accepts a final message after a successful proof.
@(test)
scram_sequence :: proc(t: ^testing.T) {
	scratch: mem.Dynamic_Arena
	mem.dynamic_arena_init(&scratch)
	defer mem.dynamic_arena_destroy(&scratch)
	context.allocator = mem.dynamic_arena_allocator(&scratch)
	a: scram.Client
	testing.expect(t, !scram.verify(&a, "v=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="))
	for suffix in ([]string{",s=YQ==,i=4096", "extra,s=,i=4096", "extra,s=YQ==,i=0", "extra,s=YQ==,i=1000001", "extra,s=YQ==,i=4096x"}) {
		first := scram.first(&a)
		testing.expect(t, strings.has_prefix(first, "n,,n=,r=") && a.stage == .Nonce_Sent)
		challenge := strings.concatenate({"r=", a.nonce, suffix})
		_, accepted := scram.proof(&a, challenge, "pencil")
		testing.expect(t, !accepted && a.stage == .Failed)
	}
	first := scram.first(&a, []byte{1, 2, 3})
	testing.expect(t, strings.has_prefix(first, "p=tls-server-end-point,,n=,r="))
}
