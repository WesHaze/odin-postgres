package tests

import "core:net"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"
import pg "postgres:client"
import p "postgres:protocol"
import wire "postgres:transport"

// A loopback-only protocol fixture. No database or credentials are required.
Scenario :: enum {Startup, Truncated, Incomplete, Commit, Fragmented, Bad_Error, Stalled_Write, Bad_Row, Bad_Description, Bad_No_Data, Stalled_Target}

Peer :: struct {
	listener: net.TCP_Socket,
	scenario: Scenario,
	finished: bool,
}

send_frame :: proc(s: ^wire.Socket, kind: byte, data: string, split := false) -> bool {
	b: p.Buffer
	defer delete(b)
	pos := p.begin(&b, kind)
	append(&b, ..transmute([]byte)data)
	p.finish(&b, pos)
	if split {
		for i in 0..<len(b) {
			if !wire.write_all(s, b[i:i+1]) do return false
		}
		return true
	}
	return wire.write_all(s, b[:])
}

read_request :: proc(s: ^wire.Socket, startup := false) -> bool {
	buf := make([]byte, 4096)
	defer delete(buf)
	for _ in 0..<10 {
		if !wire.read_all(s, buf[:4] if startup else buf[:5]) do return false
		r := p.Reader{data = buf[:4] if startup else buf[1:5]}
		size := p.read32(&r)-4
		final := startup || buf[0] == 'S'
		if size < 0 || size > len(buf) || !wire.read_all(s, buf[:size]) do return false
		if final do return true
	}
	return false
}

serve :: proc(data: rawptr) {
	peer := (^Peer)(data)
	fd, _, err := net.accept_tcp(peer.listener)
	if err != nil do return
	s := wire.Socket{tcp = fd}
	defer wire.close(&s)
	if !wire.arm(&s, 5*time.Second) || !read_request(&s, true) do return
	if peer.scenario == .Startup {
		// SASL mechanism list must have an extra final zero.
		peer.finished = send_frame(&s, 'R', "\x00\x00\x00\x0aSCRAM-SHA-256\x00")
		return
	}
	if !send_frame(&s, 'R', "\x00\x00\x00\x00") || !send_frame(&s, 'Z', "I") do return
	if peer.scenario == .Stalled_Write {
		// Stop consuming after startup. The client's write must end before this peer closes.
		time.sleep(1500*time.Millisecond)
		peer.finished = true
		return
	}
	if !read_request(&s) do return
	switch peer.scenario {
	case .Startup, .Stalled_Write:
	case .Stalled_Target:
		time.sleep(800*time.Millisecond)
		peer.finished = true
	case .Truncated:
		partial := "T\x00\x00\x00\x10\x00"
		peer.finished = wire.write_all(&s, transmute([]byte)partial)
	case .Incomplete:
		peer.finished = send_frame(&s, 'Z', "I")
	case .Bad_Row, .Bad_Description, .Bad_No_Data:
		// Even discarded SELECT results must be well-formed before reuse.
		if peer.scenario == .Bad_Description {
			peer.finished = send_frame(&s, 'T', "\x00\x01short\x00")
			return
		}
		if peer.scenario == .Bad_No_Data {
			if !send_frame(&s, 'n', "") do return
		} else if !send_frame(&s, 'T', "\x00\x00") do return
		peer.finished = send_frame(&s, 'D', "\x00\x01")
	case .Bad_Error:
		peer.finished = send_frame(&s, 'E', "C123\x00Mbad\x00\x00")
	case .Commit:
		if !send_frame(&s, 'C', "BEGIN\x00") || !send_frame(&s, 'Z', "T") do return
		// Drop the connection after reading COMMIT, before replying.
		peer.finished = read_request(&s)
	case .Fragmented:
		if !send_frame(&s, 'C', "UPDATE 3\x00", true) do return
		peer.finished = send_frame(&s, 'Z', "I", true)
	}
}

exercise :: proc(t: ^testing.T, scenario: Scenario) {
	fd, err := net.listen_tcp({address = net.IP4_Loopback, port = 0})
	if !testing.expect(t, err == nil) do return
	ep, info := net.bound_endpoint(fd)
	if !testing.expect(t, info == nil) {
		net.close(fd)
		return
	}
	peer := Peer{listener = fd, scenario = scenario}
	th := thread.create_and_start_with_data(&peer, serve)
	defer {
		net.close(fd)
		thread.join(th)
		thread.destroy(th)
		testing.expect(t, peer.finished)
	}
	cfg := pg.Config{
		host = "127.0.0.1",
		port = ep.port,
		user = "fixture",
		password = "fixture",
		disable_tls = true,
		connect_timeout = 5*time.Second,
		query_timeout = 5*time.Second,
		max_connections = 1,
	}
	if scenario == .Commit {
		pool, create_err := pg.pool_create(cfg)
		if !testing.expect(t, create_err == nil) do return
		defer pg.pool_destroy(pool)
		tx, begin_err := pg.begin(pool)
		if !testing.expect(t, begin_err == nil) do return
		testing.expect(t, pg.commit(&tx) == pg.Error(pg.Failure.IO))
		testing.expect(t, tx.conn == nil && pg.stats(pool).discarded == 1 && pg.stats(pool).total == 0)
		return
	}
	if scenario == .Stalled_Write do cfg.query_timeout = 150*time.Millisecond
	if scenario == .Stalled_Target {
		cfg.target = .Read_Write
		cfg.connect_timeout = 200*time.Millisecond
	}
	c, open_err := pg.connect(cfg)
	defer pg.disconnect(c)
	if scenario == .Stalled_Target {
		testing.expect(t, open_err == pg.Error(pg.Failure.Timeout) && c == nil)
		return
	}
	if scenario == .Startup {
		testing.expect(t, open_err == pg.Error(pg.Failure.Protocol))
		return
	}
	if !testing.expect(t, open_err == nil) do return
	if scenario == .Stalled_Write {
		testing.expect(t, net.set_option(c.socket.tcp, .Send_Buffer_Size, 8192) == nil)
		value := strings.repeat("x", 4*1024*1024)
		defer delete(value)
		start := time.tick_now()
		_, e := pg.exec(c, "SELECT $1::text", value)
		testing.expect(t, e == pg.Error(pg.Failure.Timeout) && c.broken && time.tick_since(start) < time.Second)
		return
	}
	n, run_err := pg.exec(c, "UPDATE fixture SET x=1")
	if scenario == .Fragmented {
		testing.expect(t, run_err == nil && n == 3 && !c.broken)
		return
	}
	expected := pg.Failure.IO if scenario == .Truncated else pg.Failure.Protocol
	testing.expect(t, run_err == pg.Error(expected) && c.broken && pg.transaction_status(c) == .Unknown)
	_, retry := pg.exec(c, "SELECT 1")
	testing.expect(t, retry == pg.Error(pg.Failure.State))
}

@(test)
startup_list_termination :: proc(t: ^testing.T) {
	exercise(t, .Startup)
}

@(test)
incomplete_exchange :: proc(t: ^testing.T) {
	exercise(t, .Truncated)
	exercise(t, .Incomplete)
	exercise(t, .Bad_Error)
	exercise(t, .Bad_Row)
	exercise(t, .Bad_Description)
	exercise(t, .Bad_No_Data)
}

@(test)
commit_disconnect :: proc(t: ^testing.T) {
	exercise(t, .Commit)
}

@(test)
fragmented_frames :: proc(t: ^testing.T) {
	exercise(t, .Fragmented)
}

@(test)
stalled_write :: proc(t: ^testing.T) {
	exercise(t, .Stalled_Write)
}

@(test)
target_deadline :: proc(t: ^testing.T) {
	exercise(t, .Stalled_Target)
}
