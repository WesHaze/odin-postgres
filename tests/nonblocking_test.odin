package tests

import "core:bytes"
import "core:net"
import "core:testing"
import "core:time"
import pg "postgres:client"
import wire "postgres:transport"

// No server thread. Leave the receive window full until the first send
// yields, then alternate both cursors to check for duplication or loss.
@(test)
nonblocking_backpressure :: proc(t: ^testing.T) {
	listener, err := net.listen_tcp({address = net.IP4_Loopback})
	if !testing.expect(t, err == nil) do return
	defer net.close(listener)
	ep, info := net.bound_endpoint(listener)
	if !testing.expect(t, info == nil) do return
	testing.expect(t, net.set_option(listener, .Receive_Buffer_Size, 65536) == nil)
	s: wire.Socket
	state := wire.begin_connect(&s, ep)
	if !testing.expect(t, state != .Failed) do return
	defer wire.close(&s)
	fd, _, accepted := net.accept_tcp(listener)
	if !testing.expect(t, accepted == nil) do return
	peer := wire.Socket{tcp = fd}
	defer wire.close(&peer)
	if !testing.expect(t, net.set_blocking(fd, false) == nil && net.set_option(fd, .Receive_Buffer_Size, 65536) == nil) do return
	testing.expect(t, net.set_option(s.tcp, .Send_Buffer_Size, 8192) == nil)
	start := time.tick_now()
	for state == .Write && time.tick_since(start) < time.Second do state = wire.finish_connect(&s)
	if !testing.expect(t, state == .Done) do return
	data := make([]byte, 4*1024*1024)
	defer delete(data)
	for &v, i in data do v = byte(i%251)
	out := make([]byte, len(data))
	defer delete(out)
	sent, received := 0, 0
	testing.expect(t, wire.read_step(&peer, out, &received) == .Read && received == 0)
	state = wire.write_step(&s, data, &sent)
	testing.expectf(t, (state == .Write || state == .Again) && sent > 0 && sent < len(data), "progress %v sent %d", state, sent)
	for received < len(data) && time.tick_since(start) < 5*time.Second {
		r := wire.read_step(&peer, out, &received)
		if !testing.expect(t, r == .Done || r == .Read || r == .Again) do return
		w := wire.write_step(&s, data, &sent)
		if !testing.expect(t, w == .Write || w == .Done || w == .Again) do return
		if r == .Read && w == .Write do time.sleep(time.Millisecond)
	}
	testing.expect(t, sent == len(data) && received == len(data) && bytes.equal(data, out))
}

@(test)
nonblocking_frames :: proc(t: ^testing.T) {
	listener, err := net.listen_tcp({address = net.IP4_Loopback})
	if !testing.expect(t, err == nil) do return
	defer net.close(listener)
	ep, info := net.bound_endpoint(listener)
	if !testing.expect(t, info == nil) do return
	cfg := pg.Config{host = "127.0.0.1", port = ep.port, user = "test", connect_timeout = 2*time.Second}
	_, unsupported := pg.begin_connect(cfg)
	testing.expect(t, unsupported == pg.Error(pg.Failure.Unsupported))
	cfg.disable_tls = true
	op, opened := pg.begin_connect(cfg)
	if !testing.expect(t, opened == nil) do return
	fd, _, accepted := net.accept_tcp(listener)
	if !testing.expect(t, accepted == nil) {
		_, _ = pg.finish(op)
		return
	}
	peer := wire.Socket{tcp = fd}
	defer wire.close(&peer)
	testing.expect(t, wire.arm(&peer, 3*time.Second))
	for pg.advance(op) == .Write do testing.expect(t, pg.wait_any({op}) == nil)
	testing.expect(t, read_request(&peer, true))
	testing.expect(t, send_frame(&peer, 'R', "\x00\x00\x00\x00") && send_frame(&peer, 'Z', "I"))
	for pg.advance(op) != .Done do testing.expect(t, pg.wait_any({op}) == nil)
	value, connected := pg.finish(op)
	if !testing.expect(t, connected == nil) do return
	c := value.(^pg.Connection)
	defer pg.disconnect(c)
	c.query_timeout = 2*time.Second
	query, submitted := pg.begin_query(c, "UPDATE fixture SET x=1")
	if !testing.expect(t, submitted == nil) do return
	testing.expect(t, pg.advance(query) == .Read && read_request(&peer))
	_, busy := pg.begin_query(c, "SELECT 2")
	testing.expect(t, busy == pg.Error(pg.Failure.State))
	for fragment in ([]string{"C\x00", "\x00\x00\x0dUP", "DATE 3\x00Z\x00\x00\x00\x05"}) {
		testing.expect(t, wire.write_all(&peer, transmute([]byte)fragment))
		testing.expect(t, pg.wait_any({query}) == nil && pg.advance(query) == .Read)
	}
	testing.expect(t, wire.write_all(&peer, []byte{'I'}))
	for pg.advance(query) != .Done do testing.expect(t, pg.wait_any({query}) == nil)
	answer, done := pg.finish(query)
	if !testing.expect(t, done == nil) do return
	res := answer.(pg.Result)
	defer pg.destroy(&res)
	testing.expect(t, res.rows_affected == 3 && !c.broken)
	c.query_timeout = 25*time.Millisecond
	stalled, started := pg.begin_query(c, "SELECT 3")
	if !testing.expect(t, started == nil) do return
	for pg.advance(stalled) != .Done do testing.expect(t, pg.wait_any({stalled}) == nil)
	_, expired := pg.finish(stalled)
	testing.expect(t, expired == pg.Error(pg.Failure.Timeout) && c.broken && pg.transaction_status(c) == .Unknown)
}
