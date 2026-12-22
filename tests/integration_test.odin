package tests

import "core:crypto/cert_store"
import "core:os"
import "core:strconv"
import "core:testing"
import "core:time"
import "core:thread"
import pg "postgres:client"

@(test)
integration :: proc(t: ^testing.T) {
	port, enabled := strconv.parse_int(os.get_env("PG_TEST_PORT", context.temp_allocator))
	if !enabled {
		testing.expect(t, !#config(PG_INTEGRATION, false))
		return
	}
	cfg := pg.Config{
		host        = "127.0.0.1",
		port        = port,
		user        = "postgres",
		password    = os.get_env("PG_TEST_PASSWORD", context.temp_allocator),
		server_name = "db.example.test",
	}
	roots: cert_store.Store
	cert_store.init(&roots)
	defer cert_store.destroy(&roots)
	pem, read_err := os.read_entire_file(os.get_env("PG_TEST_CERT", context.temp_allocator), context.allocator)
	testing.expect(t, read_err == nil)
	defer delete(pem)
	testing.expect(t, cert_store.append_pem(&roots, pem) == nil)
	cfg.roots = &roots
	c, err := pg.connect(cfg)
	testing.expectf(t, err == nil, "TLS connect %v", err)
	if c != nil {
		defer pg.disconnect(c)
		check_queries(t, c)
	}
	wrong := cfg
	wrong.server_name = "wrong.example.test"
	rejected, tls_err := pg.connect(wrong)
	testing.expect(t, tls_err == pg.Error(pg.Failure.TLS))
	pg.disconnect(rejected)
	wrong = cfg
	wrong.password = "incorrect"
	bad, auth_err := pg.connect(wrong)
	testing.expect(t, auth_err != nil)
	pg.disconnect(bad)
	cfg.disable_tls = true
	plain, plain_err := pg.connect(cfg)
	testing.expectf(t, plain_err == nil, "connect %v", plain_err)
	pg.disconnect(plain)
	check_pool(t, cfg)
	check_recovery(t, cfg)
	check_threads(t, cfg)
	cfg.disable_tls = false
	check_threads(t, cfg)
}

check_queries :: proc(t: ^testing.T, c: ^pg.Connection) {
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
	res, err := pg.query(c, "SELECT $1::bigint AS id, $2::text AS name, $3::text AS note, $4::text AS empty, $5::bytea AS data, $6::bool AS ok, $7::float8 AS ratio",
		i64(1234567890123), payload, pg.Param(nil), string(""), bytes, bool(true), f64(2.51234567891234))
	defer pg.destroy(&res)
	testing.expectf(t, err == nil, "bind %v", err)
	rec: Record
	testing.expect(t, pg.scan_one(&res, &rec) == nil)
	testing.expect(t, rec.id == 1234567890123 && rec.name == payload && rec.note.is_null)
	testing.expect(t, rec.empty == "" && rec.ok && rec.ratio == 2.51234567891234 && string(rec.data) == string(bytes))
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

check_pool :: proc(t: ^testing.T, config: pg.Config) {
	cfg := config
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
	dirty, lease_err := pg.acquire(pool)
	testing.expect(t, lease_err == nil)
	if lease_err == nil {
		_, e := pg.exec(dirty, "BEGIN")
		testing.expect(t, e == nil)
		pg.release(pool, dirty)
		testing.expect(t, pg.stats(pool).discarded == 1)
	}
	_, drop_err := pg.exec(pool, "DROP TABLE odin_pg_test_items")
	testing.expect(t, drop_err == nil)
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

check_recovery :: proc(t: ^testing.T, config: pg.Config) {
	cfg := config
	cfg.max_connections = 1
	cfg.statement_timeout = 100*time.Millisecond
	pool, err := pg.pool_create(cfg)
	testing.expect(t, err == nil)
	if err != nil do return
	defer pg.pool_destroy(pool)
	_, timeout := pg.exec(pool, "SELECT pg_sleep(2)")
	e, server := timeout.(pg.Server_Error)
	testing.expect(t, server && string(e.code[:]) == "57014")

	tx, begin_err := pg.begin(pool)
	testing.expect(t, begin_err == nil)
	if begin_err != nil do return
	defer pg.rollback(&tx)
	_, failed := pg.exec(&tx, "SELECT 1/0")
	testing.expect(t, failed != nil)
	testing.expect(t, pg.commit(&tx) != nil)
	_, killed := pg.exec(pool, "SELECT pg_terminate_backend(pg_backend_pid())")
	testing.expect(t, killed != nil && pg.stats(pool).discarded >= 1)
	_, recovered := pg.exec(pool, "SELECT 1")
	testing.expect(t, recovered == nil)
}
