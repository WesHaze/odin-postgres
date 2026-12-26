package tests

import "core:crypto/cert_store"
import "core:os"
import "core:strconv"
import "core:testing"
import "core:time"
import "core:thread"
import pg "postgres:client"

config :: proc(t: ^testing.T, roots: ^cert_store.Store = nil) -> pg.Config {
	port, enabled := strconv.parse_int(os.get_env("PG_TEST_PORT", context.temp_allocator))
	if !enabled do testing.fail_now(t, "Run this suite via node scripts/test.mjs 15 16 17 18 19")
	cfg := pg.Config{
		host        = "127.0.0.1",
		port        = port,
		user        = "postgres",
		password    = os.get_env("PG_TEST_PASSWORD", context.temp_allocator),
		server_name = "db.example.test",
	}
	cfg.disable_tls = roots == nil
	if roots == nil do return cfg
	cert_store.init(roots)
	pem, read_err := os.read_entire_file(os.get_env("PG_TEST_CERT", context.temp_allocator), context.allocator)
	testing.expect(t, read_err == nil)
	defer delete(pem)
	testing.expect(t, cert_store.append_pem(roots, pem) == nil)
	cfg.roots = roots
	return cfg
}

@(test)
authentication :: proc(t: ^testing.T) {
	roots: cert_store.Store
	cfg := config(t, &roots)
	defer cert_store.destroy(&roots)
	// The server requests a certificate, but this role authenticates with SCRAM alone.
	secure, err := pg.connect(cfg)
	if !testing.expectf(t, err == nil, "optional certificate request: %v", err) do return
	defer pg.disconnect(secure)
	res, query_err := pg.query(secure, "SELECT version FROM pg_stat_ssl WHERE pid = pg_backend_pid() AND client_dn IS NULL")
	defer pg.destroy(&res)
	testing.expect(t, query_err == nil && res.rows == 1 && res.cells[0].text == "TLSv1.3")

	wrong := cfg
	wrong.server_name = "wrong.example.test"
	rejected, tls_err := pg.connect(wrong)
	testing.expect(t, tls_err == pg.Error(pg.Failure.TLS))
	pg.disconnect(rejected)
	wrong = cfg
	wrong.password = "incorrect"
	bad, auth_err := pg.connect(wrong)
	e, ok := auth_err.(pg.Server_Error)
	testing.expect(t, ok && string(e.code[:]) == "28P01")
	pg.disconnect(bad)
	cfg.disable_tls = true
	plain, plain_err := pg.connect(cfg)
	testing.expectf(t, plain_err == nil, "connect %v", plain_err)
	pg.disconnect(plain)
}

@(test)
parameter_round_trip :: proc(t: ^testing.T) {
	roots: cert_store.Store
	cfg := config(t, &roots)
	defer cert_store.destroy(&roots)
	c, err := pg.connect(cfg)
	if !testing.expectf(t, err == nil, "connect %v", err) do return
	defer pg.disconnect(c)
	Record :: struct {
		id:    i64,
		name:  string,
		note:  pg.Cell,
		empty: string,
		data:  []byte,
		ok:    bool,
		ratio: f64,
	}
	bytes := []byte{0, 127, 255}
	payload := "'; SELECT 99; -- λ"
	res, query_err := pg.query(c, "SELECT $1::bigint AS id, $2::text AS name, $3::text AS note, $4::text AS empty, $5::bytea AS data, $6::bool AS ok, $7::float8 AS ratio",
		i64(1234567890123), payload, pg.Param(nil), string(""), bytes, bool(true), f64(2.51234567891234))
	defer pg.destroy(&res)
	testing.expectf(t, query_err == nil, "bind %v", query_err)
	rec: Record
	testing.expect(t, pg.scan_one(&res, &rec) == nil)
	testing.expect(t, rec.id == 1234567890123 && rec.name == payload && rec.note.is_null)
	testing.expect(t, rec.empty == "" && rec.ok && rec.ratio == 2.51234567891234 && string(rec.data) == string(bytes))
}

@(test)
error_resynchronization :: proc(t: ^testing.T) {
	cfg := config(t)
	c, err := pg.connect(cfg)
	if !testing.expectf(t, err == nil, "connect %v", err) do return
	defer pg.disconnect(c)
	_, invalid := pg.exec(c, "SELECT $1::text", "a\x00b")
	testing.expect(t, invalid != nil)
	_, sql_err := pg.exec(c, "SELECT 1/0")
	if e, ok := sql_err.(pg.Server_Error); ok {
		testing.expect(t, string(e.code[:]) == "22012")
	} else {
		testing.expect(t, false)
	}
	rows, next := pg.query(c, "SELECT generate_series(1,1000) AS n")
	defer pg.destroy(&rows)
	testing.expect(t, next == nil && rows.rows == 1000)
	if rows.rows == 1000 do testing.expect(t, pg.row(&rows, 999)[0].text == "1000")
}

@(test)
pool_capacity_and_reset :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.min_connections = 1
	cfg.max_connections = 1
	cfg.acquire_timeout = 25*time.Millisecond
	pool, err := pg.pool_create(cfg)
	testing.expect(t, err == nil)
	if err != nil do return
	defer pg.pool_destroy(pool)
	c, first := pg.acquire(pool)
	testing.expect(t, first == nil)
	if first != nil do return
	_, timed := pg.acquire(pool)
	testing.expect(t, timed == pg.Error(pg.Failure.Timeout))
	_, set_err := pg.exec(c, "SET application_name = 'leaked'")
	testing.expect(t, set_err == nil)
	pg.release(pool, c)
	settings, show_err := pg.query(pool, "SHOW application_name")
	defer pg.destroy(&settings)
	testing.expect(t, show_err == nil && settings.rows == 1 && settings.cells[0].text != "leaked")
}

@(test)
transaction_outcomes :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.max_connections = 1
	pool, err := pg.pool_create(cfg)
	if !testing.expect(t, err == nil) do return
	defer pg.pool_destroy(pool)
	tx, begin_err := pg.begin(pool)
	testing.expect(t, begin_err == nil)
	defer pg.rollback(&tx)
	_, create_err := pg.exec(&tx, "CREATE TABLE odin_pg_test_items (id int)")
	testing.expect(t, create_err == nil)
	if create_err != nil do return
	commit_err := pg.commit(&tx)
	testing.expect(t, commit_err == nil)
	if commit_err != nil do return
	tx, begin_err = pg.begin(pool)
	testing.expect(t, begin_err == nil)
	count, insert_err := pg.exec(&tx, "INSERT INTO odin_pg_test_items VALUES ($1), ($2)", int(1), int(2))
	testing.expect(t, insert_err == nil && count == 2)
	testing.expect(t, pg.rollback(&tx) == nil)
	res, query_err := pg.query(pool, "SELECT * FROM odin_pg_test_items")
	defer pg.destroy(&res)
	testing.expect(t, query_err == nil && res.rows == 0)
	_, drop_err := pg.exec(pool, "DROP TABLE odin_pg_test_items")
	testing.expect(t, drop_err == nil)
}

@(test)
unfinished_lease :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.max_connections = 1
	pool, err := pg.pool_create(cfg)
	if !testing.expect(t, err == nil) do return
	defer pg.pool_destroy(pool)
	dirty, lease_err := pg.acquire(pool)
	testing.expect(t, lease_err == nil)
	if lease_err == nil {
		_, e := pg.exec(dirty, "BEGIN")
		testing.expect(t, e == nil)
		pg.release(pool, dirty)
		testing.expect(t, pg.stats(pool).discarded == 1)
	}
}

@(test)
tcp_contention :: proc(t: ^testing.T) {
	cfg := config(t)
	check_threads(t, cfg)
}

@(test)
tls_contention :: proc(t: ^testing.T) {
	roots: cert_store.Store
	cfg := config(t, &roots)
	defer cert_store.destroy(&roots)
	check_threads(t, cfg)
}

Worker :: struct {
	pool: ^pg.Pool,
	ok:   bool,
}

work :: proc(data: rawptr) {
	w := (^Worker)(data)
	for i in 0..<8 {
		n, err := pg.exec(w.pool, "SELECT $1::integer", i)
		if err != nil || n != 1 do return
	}
	w.ok = true
}

check_threads :: proc(t: ^testing.T, config: pg.Config) {
	cfg := config
	cfg.max_connections = 3
	pool, err := pg.pool_create(cfg, context.allocator)
	testing.expect(t, err == nil)
	if err != nil do return
	defer pg.pool_destroy(pool)
	workers: [8]Worker
	threads: [8]^thread.Thread
	for &w, i in workers {
		w.pool = pool
		threads[i] = thread.create_and_start_with_data(&w, work)
	}
	for th, i in threads {
		thread.join(th)
		thread.destroy(th)
		testing.expect(t, workers[i].ok)
	}
	s := pg.stats(pool)
	testing.expect(t, s.acquired == 64 && s.total <= 3 && s.idle == s.total)
}

@(test)
statement_timeout :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.max_connections = 1
	cfg.statement_timeout = 100*time.Millisecond
	pool, err := pg.pool_create(cfg)
	testing.expect(t, err == nil)
	if err != nil do return
	defer pg.pool_destroy(pool)
	_, timeout := pg.exec(pool, "SELECT pg_sleep(2)")
	e, server := timeout.(pg.Server_Error)
	testing.expect(t, server && string(e.code[:]) == "57014")
}

@(test)
aborted_commit :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.max_connections = 1
	pool, err := pg.pool_create(cfg)
	if !testing.expect(t, err == nil) do return
	defer pg.pool_destroy(pool)
	tx, begin_err := pg.begin(pool)
	testing.expect(t, begin_err == nil)
	if begin_err != nil do return
	defer pg.rollback(&tx)
	_, failed := pg.exec(&tx, "SELECT 1/0")
	testing.expect(t, failed != nil)
	testing.expect(t, pg.commit(&tx) != nil)
}

@(test)
backend_termination :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.max_connections = 1
	pool, err := pg.pool_create(cfg)
	if !testing.expect(t, err == nil) do return
	defer pg.pool_destroy(pool)
	_, killed := pg.exec(pool, "SELECT pg_terminate_backend(pg_backend_pid())")
	testing.expect(t, killed != nil && pg.stats(pool).discarded >= 1)
	_, recovered := pg.exec(pool, "SELECT 1")
	testing.expect(t, recovered == nil)
}

wait_for_lease :: proc(data: rawptr) {
	w := (^Worker)(data)
	c, err := pg.acquire(w.pool)
	w.ok = err == pg.Error(pg.Failure.Closed)
	if c != nil do pg.release(w.pool, c)
}

@(test)
shutdown_with_waiter :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.max_connections = 1
	pool, err := pg.pool_create(cfg)
	if !testing.expect(t, err == nil) do return
	defer pg.pool_destroy(pool)
	c, first := pg.acquire(pool)
	if !testing.expect(t, first == nil) do return
	defer pg.release(pool, c)

	w := Worker{pool = pool}
	th := thread.create_and_start_with_data(&w, wait_for_lease)
	start := time.tick_now()
	for pg.stats(pool).waiting == 0 && time.tick_since(start) < time.Second {
		time.sleep(time.Millisecond)
	}
	testing.expect(t, pg.stats(pool).waiting == 1)
	pg.pool_close(pool)
	thread.join(th)
	thread.destroy(th)
	testing.expect(t, w.ok && pg.stats(pool).waiting == 0)
	_, after := pg.acquire(pool)
	testing.expect(t, after == pg.Error(pg.Failure.Closed))
	_, active := pg.exec(c, "SELECT 1")
	testing.expect(t, active == nil)
}

@(test)
idle_eviction :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.max_connections = 1
	cfg.idle_timeout = time.Millisecond
	pool, err := pg.pool_create(cfg)
	if !testing.expect(t, err == nil) do return
	defer pg.pool_destroy(pool)
	_, initial := pg.exec(pool, "SELECT 1")
	testing.expect(t, initial == nil)
	time.sleep(10*time.Millisecond)
	_, next := pg.exec(pool, "SELECT 1")
	s := pg.stats(pool)
	testing.expect(t, next == nil && s.discarded == 1 && s.total == 1)
}

@(test)
lifetime_eviction :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.max_lifetime = time.Millisecond
	pool, err := pg.pool_create(cfg)
	if !testing.expect(t, err == nil) do return
	defer pg.pool_destroy(pool)
	c, first := pg.acquire(pool)
	if !testing.expect(t, first == nil) do return
	time.sleep(10*time.Millisecond)
	pg.release(pool, c)
	s := pg.stats(pool)
	testing.expect(t, s.discarded == 1 && s.total == 0)
}

@(test)
failed_dial_releases_capacity :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.max_connections = 1
	cfg.password = "incorrect"
	pool, err := pg.pool_create(cfg)
	if !testing.expect(t, err == nil) do return
	defer pg.pool_destroy(pool)
	for _ in 0..<2 {
		c, failure := pg.acquire(pool)
		if c != nil do pg.release(pool, c)
		testing.expect(t, failure != nil && pg.stats(pool).total == 0)
	}
}

@(test)
result_ownership :: proc(t: ^testing.T) {
	cfg := config(t)
	pool, err := pg.pool_create(cfg)
	if !testing.expect(t, err == nil) do return
	res, result_err := pg.query(pool, "SELECT 'owned' AS value")
	pg.pool_destroy(pool)
	if !testing.expect(t, result_err == nil) do return
	defer pg.destroy(&res)
	testing.expect(t, res.rows == 1 && res.columns[0].name == "value" && pg.row(&res, 0)[0].text == "owned")
}

@(test)
untrusted_certificate :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.disable_tls = false
	empty: cert_store.Store
	cert_store.init(&empty)
	defer cert_store.destroy(&empty)
	cfg.roots = &empty
	c, err := pg.connect(cfg)
	defer pg.disconnect(c)
	testing.expect(t, c == nil && err == pg.Error(pg.Failure.TLS))
}

@(test)
statement_boundary :: proc(t: ^testing.T) {
	cfg := config(t)
	c, err := pg.connect(cfg)
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(c)
	_, failure := pg.exec(c, "SELECT 1; SELECT 2")
	e, server := failure.(pg.Server_Error)
	testing.expect(t, server && string(e.code[:]) == "42601")
	_, next := pg.exec(c, "SELECT 1")
	testing.expect(t, next == nil)
}
