// Run only against the disposable database created by scripts/test.mjs.
package main

import "core:crypto/cert_store"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:sync"
import "core:thread"
import "core:time"
import pg "postgres:client"
import "postgres:codec"

WORKERS :: 24
CAPACITY :: 6

Worker :: struct {
	pool: ^pg.Pool,
	gate: ^sync.Wait_Group,
	id: int,
	duration: time.Duration,
	completed: int,
	failure: pg.Error,
}

Row_Count :: struct {
	n: int,
	bad: bool,
}

visit :: proc(columns: []pg.Column, cells: []pg.Cell, data: rawptr) -> bool {
	count := (^Row_Count)(data)
	count.n += 1
	n, ok := strconv.parse_int(cells[0].text)
	if !ok || n != count.n do count.bad = true
	return count.n < 8
}

count_bytes :: proc(chunk: []byte, data: rawptr) -> pg.Error {
	(^int)(data)^ += len(chunk)
	return nil
}

iteration :: proc(w: ^Worker) -> pg.Error {
	c := pg.acquire(w.pool) or_return
	defer pg.release(w.pool, c)
	key := w.id + w.completed*WORKERS
	switch key%11 {
	case 0:
		_ = pg.exec(c, "BEGIN") or_return
		_ = pg.exec(c, "SET LOCAL application_name = 'soak'") or_return
		_ = pg.exec(c, "ROLLBACK") or_return
	case 1:
		_, err := pg.exec(c, "SELECT 1/0")
		e, ok := err.(pg.Server_Error)
		if !ok || string(e.code[:]) != "22012" do return pg.Failure.Protocol
		_ = pg.exec(c, "SELECT 1") or_return
	case 2:
		n: Row_Count
		seen := pg.stream(c, "SELECT generate_series(1, $1::int)", visit, &n, int(128)) or_return
		if n.bad || seen != 8 do return pg.Failure.Row_Count
	case 3:
		result := pg.query(c, "SELECT current_setting('application_name') AS app") or_return
		defer pg.destroy(&result)
		if result.rows != 1 || result.cells[0].text == "soak" do return pg.Failure.State
		_ = pg.exec(c, "SET application_name = 'soak'") or_return
	case 4:
		for v in key..<key+2 {
			r := pg.query(c, "SELECT $1::bigint AS id", v) or_return
			defer pg.destroy(&r)
			out: struct {id: int}
			pg.scan_one(&r, &out) or_return
			if out.id != v do return pg.Failure.Conversion
		}
	case 5:
		wire, encoded := codec.encode(pg.Decimal{"-1234567890123456789.00100"})
		if !encoded do return pg.Failure.Conversion
		defer codec.free_binary(wire)
		result := pg.query_binary(c, "SELECT $1 AS amount, $2::bigint AS id", wire, key) or_return
		defer pg.destroy(&result)
		out: struct {amount: pg.Decimal, id: int}
		pg.scan_one(&result, &out) or_return
		if out.amount.text != "-1234567890123456789.00100" || out.id != key do return pg.Failure.Conversion
	case 6:
		items := pg.pipeline(c, []pg.Command{
			{sql = "SELECT 1/0"},
			{sql = "SELECT 2", sync_after = true},
			{sql = "SELECT 3"},
		}) or_return
		defer pg.destroy_outcomes(items)
		e, ok := items[0].err.(pg.Server_Error)
		if !ok || string(e.code[:]) != "22012" || items[1].err != pg.Error(pg.Failure.Pipeline_Aborted) do return pg.Failure.Protocol
		if items[2].err != nil || items[2].result.rows != 1 || items[2].result.cells[0].text != "3" do return pg.Failure.State
	case 7:
		bytes := 0
		rows := pg.copy_out(c, "COPY (SELECT generate_series(1,9)) TO STDOUT", count_bytes, &bytes) or_return
		if rows != 9 || bytes != 18 do return pg.Failure.Row_Count
	case 8:
		pg.prepare(c, "leased", "SELECT $1::bigint AS id") or_return
		result := pg.query_prepared_binary(c, "leased", key) or_return
		defer pg.destroy(&result)
		out: struct {id: int}
		pg.scan_one(&result, &out) or_return
		if out.id != key do return pg.Failure.Conversion
		// DISCARD ALL must remove the named statement before the next lease.
	case 9:
		buf: [32]byte
		channel := fmt.bprintf(buf[:], "soak_%d", w.id)
		pg.listen(c, channel) or_return
		pg.notify(c, channel, "received") or_return
		event, found := pg.next_notification(c)
		defer pg.destroy_notification(&event)
		if !found || event.channel != channel || event.payload != "received" do return pg.Failure.Protocol
	case 10:
		results := pg.simple(c, "SELECT 1; SELECT 2") or_return
		defer pg.destroy_outcomes(results)
		if len(results) != 2 || results[0].result.rows != 1 || results[1].result.rows != 1 do return pg.Failure.Row_Count
		if results[0].result.cells[0].text != "1" || results[1].result.cells[0].text != "2" do return pg.Failure.Protocol
	}
	return nil
}

work :: proc(data: rawptr) {
	w := (^Worker)(data)
	sync.wait_group_wait(w.gate)
	start := time.tick_now()
	for time.tick_since(start) < w.duration {
		if err := iteration(w); err != nil {
			w.failure = err
			return
		}
		w.completed += 1
		time.sleep(5*time.Millisecond)
	}
}

main :: proc() {
	port, valid := strconv.parse_int(os.get_env("PG_TEST_PORT", context.temp_allocator))
	seconds, ok := strconv.parse_int(os.get_env("PG_SOAK_SECONDS", context.temp_allocator))
	ensure(valid && ok && seconds >= 1 && seconds <= 86400, "Use scripts/test.mjs with PG_SOAK_SECONDS")
	roots: cert_store.Store
	cert_store.init(&roots)
	defer cert_store.destroy(&roots)
	pem, read_err := os.read_entire_file(os.get_env("PG_TEST_CERT", context.temp_allocator), context.allocator)
	ensure(read_err == nil)
	defer delete(pem)
	ensure(cert_store.append_pem(&roots, pem) == nil)
	cfg := pg.Config{
		host = "127.0.0.1",
		port = port,
		user = "postgres",
		password = os.get_env("PG_TEST_PASSWORD", context.temp_allocator),
		server_name = "db.example.test",
		roots = &roots,
		max_protocol_version = .V3_2,
		min_connections = CAPACITY,
		max_connections = CAPACITY,
		acquire_timeout = 15*time.Second,
		connect_timeout = 10*time.Second,
		query_timeout = 10*time.Second,
		statement_cache_capacity = 4,
		max_lifetime = 15*time.Second,
	}
	pool, err := pg.pool_create(cfg)
	ensure(err == nil, "pool creation failed")
	defer pg.pool_destroy(pool)
	gate: sync.Wait_Group
	sync.wait_group_add(&gate, 1)
	workers: [WORKERS]Worker
	threads: [WORKERS]^thread.Thread
	for &w, i in workers {
		w = {id = i, pool = pool, gate = &gate, duration = time.Duration(seconds)*time.Second}
		threads[i] = thread.create_and_start_with_data(&w, work)
		ensure(threads[i] != nil)
	}
	sync.wait_group_done(&gate)
	start := time.tick_now()
	last: u64
	for seconds > 10 && time.tick_since(start) < time.Duration(seconds-10)*time.Second {
		time.sleep(10*time.Second)
		s := pg.stats(pool)
		fmt.printfln("acquired=%d total=%d idle=%d waiting=%d discarded=%d", s.acquired, s.total, s.idle, s.waiting, s.discarded)
		ensure(s.total <= CAPACITY && s.acquired > last && s.timeouts == 0)
		last = s.acquired
	}
	total := 0
	least := max(int)
	for th, i in threads {
		thread.join(th)
		thread.destroy(th)
		w := workers[i]
		if w.failure != nil do fmt.eprintln("worker", i, w.failure)
		ensure(w.failure == nil && w.completed > 0)
		total += w.completed
		least = min(least, w.completed)
	}
	s := pg.stats(pool)
	ensure(s.acquired == u64(total) && s.waiting == 0 && s.total == s.idle && s.timeouts == 0)
	if seconds >= 20 do ensure(s.discarded >= CAPACITY)
	fmt.printfln("seconds=%d workers=%d completed=%d min_per_worker=%d timeouts=%d discarded=%d idle=%d",
		seconds, WORKERS, total, least, s.timeouts, s.discarded, s.idle)
}
