package tests

import "core:crypto/cert_store"
import "core:net"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import pg "postgres:client"

@(test)
startup_deadline :: proc(t: ^testing.T) {
	// A listening socket completes TCP establishment but sends no startup reply.
	fd, err := net.listen_tcp({address = net.IP4_Loopback, port = 0})
	if !testing.expect(t, err == nil) do return
	defer net.close(fd)
	ep, info_err := net.bound_endpoint(fd)
	if !testing.expect(t, info_err == nil) do return
	cfg := config(t)
	cfg.port = ep.port
	cfg.connect_timeout = 150*time.Millisecond
	for _ in 0..<4 {
		start := time.tick_now()
		c, e := pg.connect(cfg)
		pg.disconnect(c)
		elapsed := time.tick_since(start)
		testing.expectf(t, e == pg.Error(pg.Failure.Timeout) && elapsed < 3*time.Second, "startup %v after %v", e, elapsed)
	}
}

@(test)
query_deadline :: proc(t: ^testing.T) {
	roots: cert_store.Store
	cfg := config(t, &roots)
	defer cert_store.destroy(&roots)
	cfg.query_timeout = 200*time.Millisecond
	cfg.connect_timeout = 5*time.Second
	cfg.max_connections = 1
	pool, err := pg.pool_create(cfg)
	if !testing.expect(t, err == nil) do return
	defer pg.pool_destroy(pool)
	start := time.tick_now()
	_, failure := pg.exec(pool, "SELECT pg_sleep(2)")
	testing.expect(t, time.tick_since(start) < 1500*time.Millisecond)
	testing.expectf(t, failure == pg.Error(pg.Failure.Timeout), "deadline %v", failure)
	testing.expect(t, pg.stats(pool).discarded == 1)
	_, next := pg.exec(pool, "SELECT 1")
	testing.expect(t, next == nil)
}

Sleeper :: struct {
	conn: ^pg.Connection,
	err:  pg.Error,
}

sleep_query :: proc(data: rawptr) {
	w := (^Sleeper)(data)
	_, w.err = pg.exec(w.conn, "SELECT pg_sleep(5)")
}

wait_for_sleep :: proc(t: ^testing.T, observer: ^pg.Connection, pid: string) {
	start := time.tick_now()
	for time.tick_since(start) < 2*time.Second {
		n, check := pg.exec(observer, "SELECT 1 FROM pg_stat_activity WHERE pid = $1 AND wait_event = 'PgSleep'", pid)
		if check == nil && n == 1 do return
		time.sleep(5*time.Millisecond)
	}
	testing.expect(t, false, "backend did not enter pg_sleep")
}

check_cancel :: proc(t: ^testing.T, cfg: pg.Config) {
	c, err := pg.connect(cfg)
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(c)
	observer, observer_err := pg.connect(cfg)
	if !testing.expect(t, observer_err == nil) do return
	defer pg.disconnect(observer)
	id, id_err := pg.query(c, "SELECT pg_backend_pid()")
	defer pg.destroy(&id)
	if !testing.expect(t, id_err == nil && id.rows == 1) do return
	testing.expect(t, pg.cancel(c) == pg.Error(pg.Failure.State))
	w := Sleeper{conn = c}
	th := thread.create_and_start_with_data(&w, sleep_query)
	wait_for_sleep(t, observer, id.cells[0].text)
	sent := pg.cancel(c)
	thread.join(th)
	thread.destroy(th)
	testing.expectf(t, sent == nil, "cancel %v", sent)
	expect_state(t, w.err, "57014")
	_, next := pg.exec(c, "SELECT 1")
	testing.expect(t, next == nil && !c.broken)
}

@(test)
cancel_tcp :: proc(t: ^testing.T) {
	check_cancel(t, config(t))
}

@(test)
cancel_tls :: proc(t: ^testing.T) {
	roots: cert_store.Store
	cfg := config(t, &roots)
	defer cert_store.destroy(&roots)
	check_cancel(t, cfg)
}

Contender :: struct {
	worker: Worker,
	gate: ^sync.Wait_Group,
}

contend :: proc(data: rawptr) {
	w := (^Contender)(data)
	sync.wait_group_wait(w.gate)
	work(&w.worker)
}

@(test)
pool_stress :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.max_connections = 8
	cfg.acquire_timeout = 30*time.Second
	pool, err := pg.pool_create(cfg)
	if !testing.expect(t, err == nil) do return
	defer pg.pool_destroy(pool)
	gate: sync.Wait_Group
	sync.wait_group_add(&gate, 1)
	workers := make([]Contender, 256)
	defer delete(workers)
	threads := make([]^thread.Thread, len(workers))
	defer delete(threads)
	for &w, i in workers {
		w.worker.pool = pool
		w.gate = &gate
		threads[i] = thread.create_and_start_with_data(&w, contend)
	}
	sync.wait_group_done(&gate)
	for th, i in threads {
		if !testing.expect(t, th != nil) do continue
		thread.join(th)
		thread.destroy(th)
		testing.expect(t, workers[i].worker.ok)
	}
	s := pg.stats(pool)
	testing.expect(t, s.acquired == 2048 && s.total <= 8 && s.idle == s.total && s.timeouts == 0 && s.waiting == 0)
}
