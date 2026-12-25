package tests

import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:time"
import pg "postgres:client"
import ssl "postgres:transport/openssl"

drive :: proc(t: ^testing.T, op: ^pg.Pending) -> (pg.Completion, pg.Error) {
	for pg.advance(op) != .Done {
		if !testing.expect(t, pg.wait_any({op}) == nil) do break
	}
	return pg.finish(op)
}

@(test)
nonblocking_sessions :: proc(t: ^testing.T) {
	a := context.temp_allocator
	lib: ssl.Context
	if !testing.expect(t, ssl.init(&lib, os.get_env("PG_TEST_CRYPTO", a), os.get_env("PG_TEST_SSL", a))) do return
	defer ssl.destroy(&lib)
	cfg := config(t)
	cfg.connect_timeout, cfg.query_timeout = 5*time.Second, 8*time.Second
	for secure in ([]bool{false, true}) {
		if secure {
			cfg.disable_tls, cfg.openssl = false, &lib
			cfg.sslrootcert = os.get_env("PG_TEST_CERT", a)
			cfg.channel_binding = .Require
		}
		check_sessions(t, cfg)
	}
	major, _ := strconv.parse_int(os.get_env("PG_TEST_MAJOR", a))
	if major >= 17 {
		cfg.direct_tls = true
		check_sessions(t, cfg)
	}
	cfg.server_name = "wrong.example.test"
	dial, err := pg.begin_connect(cfg)
	if !testing.expect(t, err == nil) do return
	value, denied := drive(t, dial)
	if c, ok := value.(^pg.Connection); ok do pg.disconnect(c)
	testing.expect(t, denied == pg.Error(pg.Failure.TLS))
}

check_sessions :: proc(t: ^testing.T, cfg: pg.Config) {
	sessions: [2]^pg.Connection
	defer for c in sessions do pg.disconnect(c)
	for &c in sessions {
		dial, err := pg.begin_connect(cfg)
		if !testing.expect(t, err == nil) do return
		value, opened := drive(t, dial)
		if !testing.expectf(t, opened == nil, "startup %v", opened) do return
		c = value.(^pg.Connection)
		testing.expect(t, c.channel_bound == !cfg.disable_tls)
	}
	slow, submitted := pg.begin_query(sessions[0], "SELECT pg_sleep(5)")
	if !testing.expect(t, submitted == nil) do return
	fast, other := pg.begin_query(sessions[1], "SELECT generate_series(1, $1::int)", 200)
	if !testing.expect(t, other == nil) {
		_, _ = pg.finish(slow)
		return
	}
	for {
		first, second := pg.advance(slow), pg.advance(fast)
		if !testing.expect(t, first != .Done) || second == .Done do break
		if !testing.expect(t, pg.wait_any({slow, fast}) == nil) do break
	}
	value, done := pg.finish(fast)
	if testing.expectf(t, done == nil, "query %v", done) {
		res := value.(pg.Result)
		defer pg.destroy(&res)
		testing.expect(t, res.rows == 200 && res.cells[199].text == "200")
	}
	cancel, started := pg.begin_cancel(slow)
	if testing.expect(t, started == nil) {
		_, sent := drive(t, cancel)
		testing.expectf(t, sent == nil, "cancel %v", sent)
	}
	result, cancelled := drive(t, slow)
	if res, ok := result.(pg.Result); ok {
		tmp := res
		pg.destroy(&tmp)
	}
	expect_state(t, cancelled, "57014")
	testing.expect(t, pg.transaction_status(sessions[0]) == .Idle)
	payload := strings.repeat("abc", 200000)
	defer delete(payload)
	echo, queued := pg.begin_query(sessions[1], "SELECT $1::text", payload)
	if !testing.expect(t, queued == nil) do return
	reply, echoed := drive(t, echo)
	if !testing.expectf(t, echoed == nil, "echo %v", echoed) do return
	row := reply.(pg.Result)
	defer pg.destroy(&row)
	testing.expect(t, row.rows == 1 && row.cells[0].text == payload)
	_, reused := pg.exec(sessions[0], "SELECT 1")
	testing.expect(t, reused == nil)
}
