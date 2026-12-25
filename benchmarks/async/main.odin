// Compare builds against the same disposable local PostgreSQL instance.
package main

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:time"
import ops "postgres:async"
import pg "postgres:client"

main :: proc() {
	port, valid := strconv.parse_int(os.get_env("PG_TEST_PORT", context.temp_allocator))
	assert(valid && port > 0)
	cfg := pg.Config{
		host = "127.0.0.1", port = port, user = "postgres", disable_tls = true,
		password = os.get_env("PG_TEST_PASSWORD", context.temp_allocator),
		connect_timeout = 5*time.Second,
	}
	conns: [32]^pg.Connection
	defer for c in conns do pg.disconnect(c)
	for &c in conns {
		conn, err := pg.connect(cfg)
		assert(err == nil)
		c = conn
	}
	// A long overlapping wave for external thread sampling. Excluded from timings.
	wave(conns[:], "SELECT 1, pg_sleep(0.35)")
	for width in ([3]int{1, 8, 32}) {
		run(conns[:width], "SELECT 1", 300)
	}
	run(conns[:], "SELECT 1, pg_sleep(0.005)", 100)
}

wave :: proc(conns: []^pg.Connection, sql: string) {
	operations: [32]^ops.Operation
	for c, i in conns {
		op, err := ops.start(ops.Query{conn = c, sql = sql})
		assert(err == nil)
		operations[i] = op
	}
	for op in operations[:len(conns)] {
		v, err := ops.finish(op)
		assert(err == nil)
		r := v.(pg.Result)
		assert(r.rows == 1 && r.cells[0].text == "1")
		pg.destroy(&r)
	}
}

run :: proc(conns: []^pg.Connection, sql: string, waves: int) {
	for _ in 0..<10 do wave(conns, sql)
	times := make([]i64, waves)
	defer delete(times)
	start := time.tick_now()
	for &ns in times {
		before := time.tick_now()
		wave(conns, sql)
		ns = i64(time.tick_since(before))
	}
	elapsed := time.tick_since(start)
	slice.sort(times)
	fmt.printf("%s | %d connections | %.0f queries/s | batch p50 %.3f ms | p95 %.3f ms\n",
		sql, len(conns), f64(len(conns)*waves)*1e9/f64(elapsed),
		f64(times[waves/2])/1e6, f64(times[waves*95/100])/1e6)
}
