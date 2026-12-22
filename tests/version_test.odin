package tests

import "core:testing"
import ci "postgres:conninfo"
import pg "postgres:client"
import p "postgres:protocol"

// pqGetNegotiateProtocolVersion3 rejects reserved, unsupported and unchanged
// versions. The driver never supplies _pq_ options during startup.
@(test)
protocol_negotiation :: proc(t: ^testing.T) {
	testing.expect(t, p.server_version_num("9.6.1") == 90601)
	testing.expect(t, p.server_version_num("9.6devel") == 90600)
	testing.expect(t, p.server_version_num("18beta2") == 180000)
	testing.expect(t, p.server_version_num("19.12 (packaged)") == 190012)
	testing.expect(t, p.server_version_num("not reported") == 0)
	opts, err := ci.parse("user=u min_protocol_version=3.0 max_protocol_version=latest")
	defer ci.destroy(opts)
	if !testing.expect(t, err == .None) do return
	cfg := pg.config_from_options(opts)
	testing.expect(t, cfg.min_protocol_version == .V3_0 && cfg.max_protocol_version == .V3_2)
	for input in ([]string{"min_protocol_version=3.1", "min_protocol_version=3.2 max_protocol_version=3.0", "max_protocol_version=4.0"}) {
		bad, invalid := ci.parse(input)
		ci.destroy(bad)
		testing.expect(t, invalid == .Invalid_Value)
	}
	for pair, i in ([][2]int{{196608,0}, {196609,0}, {196610,0}, {196608,-1}, {196608,1}, {196611,0}, {0,0}}) {
		b: p.Buffer
		defer delete(b)
		p.put32(&b, pair[0])
		p.put32(&b, pair[1])
		r := p.Reader{data = b[:]}
		version, ok := p.negotiated_version(&r, .V3_2)
		testing.expect(t, ok == (i == 0))
		if ok do testing.expect(t, version == .V3_0)
	}
}

// fe-protocol3.c validates the secret length. fe-cancel.c forwards the PID
// and all bytes of the key without treating it as a 32-bit integer.
@(test)
backend_key_lengths :: proc(t: ^testing.T) {
	data: [261]byte
	for &v, i in data do v = byte(i)
	for n in 0..=len(data) {
		_, old := p.backend_key(data[:n], .V3_0)
		key, ok := p.backend_key(data[:n], .V3_2)
		testing.expect(t, old == (n == 8) && ok == (n >= 8 && n <= 260))
		b: p.Buffer
		defer delete(b)
		accepted := p.cancel_request(&b, &key)
		if !testing.expect(t, accepted == ok) || !ok do continue
		r := p.Reader{data = b[:]}
		testing.expect(t, p.read32(&r) == n+8 && p.read32(&r) == 80877102)
		testing.expect(t, string(r.data) == string(data[:n]))
	}
}
