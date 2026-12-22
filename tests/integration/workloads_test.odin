package tests

import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import pg "postgres:client"

@(test)
server_major :: proc(t: ^testing.T) {
	c, err := pg.connect(config(t))
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(c)
	res, query_err := pg.query(c, "SHOW server_version_num")
	defer pg.destroy(&res)
	if !testing.expect(t, query_err == nil && res.rows == 1) do return
	version, ok := strconv.parse_int(res.cells[0].text)
	expected, valid := strconv.parse_int(os.get_env("PG_TEST_MAJOR", context.temp_allocator))
	testing.expect(t, ok && valid && version / 10000 == expected && pg.server_version(c) == version)
}

@(test)
indexed_range :: proc(t: ^testing.T) {
	c, err := pg.connect(config(t))
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(c)
	_, ddl := pg.exec(c, "CREATE TEMP TABLE accounts (id integer PRIMARY KEY, balance integer)")
	if !testing.expect(t, ddl == nil) do return
	n, inserted := pg.exec(c, "INSERT INTO accounts SELECT i, i*3 FROM generate_series(1, 2000) i")
	if !testing.expect(t, inserted == nil && n == 2000) do return
	rows, selected := pg.query(c, "SELECT id, balance FROM accounts WHERE id >= $1 ORDER BY id LIMIT 1000", int(501))
	defer pg.destroy(&rows)
	if !testing.expect(t, selected == nil && rows.rows == 1000) do return
	Account :: struct {id, balance: i32}
	for i in 0..<rows.rows {
		a: Account
		if !testing.expect(t, pg.scan(&rows, i, &a) == nil && a.id == i32(i+501) && a.balance == 3*a.id) do return
	}
}

@(test)
returning_and_rollback :: proc(t: ^testing.T) {
	c, err := pg.connect(config(t))
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(c)
	_, ddl := pg.exec(c, "CREATE TEMP TABLE balances AS SELECT 1 AS id, 100 AS balance")
	if !testing.expect(t, ddl == nil) do return
	_, started := pg.exec(c, "BEGIN")
	testing.expect(t, started == nil)
	res, updated := pg.query(c, "UPDATE balances SET balance = balance + $1 WHERE id = $2 RETURNING balance", int(-17), int(1))
	defer pg.destroy(&res)
	testing.expect(t, updated == nil && res.rows == 1 && res.rows_affected == 1 && res.cells[0].text == "83")
	_, rolled := pg.exec(c, "ROLLBACK")
	testing.expect(t, rolled == nil)
	after, read_err := pg.query(c, "SELECT balance FROM balances")
	defer pg.destroy(&after)
	testing.expect(t, read_err == nil && after.rows == 1 && after.cells[0].text == "100")
}

@(test)
large_utf8_text :: proc(t: ^testing.T) {
	c, err := pg.connect(config(t))
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(c)
	value := strings.repeat("🔑café東京", 8192)
	defer delete(value)
	res, query_err := pg.query(c, "SELECT $1::text, octet_length($1)", value)
	defer pg.destroy(&res)
	if !testing.expect(t, query_err == nil && res.rows == 1) do return
	size, ok := strconv.parse_int(res.cells[1].text)
	testing.expect(t, ok && size == len(value) && res.cells[0].text == value)
}

@(test)
json_uuid :: proc(t: ^testing.T) {
	c, err := pg.connect(config(t))
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(c)
	id := "b0b97ee4-6f7a-4a32-9370-e8c2496e73df"
	doc := `{"label":"O'Brien","active":true}`
	res, query_err := pg.query(c, "SELECT $1::uuid, $2::jsonb, $2::jsonb->>'label'", id, doc)
	defer pg.destroy(&res)
	if !testing.expect(t, query_err == nil && res.rows == 1) do return
	testing.expect(t, res.columns[0].oid == 2950 && res.columns[1].oid == 3802)
	testing.expect(t, res.cells[0].text == id && res.cells[2].text == "O'Brien")
}

@(test)
pooled_session_objects :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.max_connections = 1
	pool, err := pg.pool_create(cfg)
	if !testing.expect(t, err == nil) do return
	defer pg.pool_destroy(pool)
	c, first := pg.acquire(pool)
	if !testing.expect(t, first == nil) do return
	before, opened := pg.query(c, "SELECT pg_backend_pid()")
	defer pg.destroy(&before)
	_, created := pg.exec(c, "CREATE TEMP TABLE lease_only(i int)")
	_, prepared := pg.exec(c, "PREPARE lease_query AS SELECT 1")
	pg.release(pool, c)
	if !testing.expect(t, opened == nil && created == nil && prepared == nil) do return
	sql := "SELECT pg_backend_pid(), to_regclass('pg_temp.lease_only'), count(*) FROM pg_prepared_statements WHERE name = 'lease_query'"
	after, next := pg.query(pool, sql)
	defer pg.destroy(&after)
	if !testing.expect(t, next == nil && after.rows == 1) do return
	testing.expect(t, before.cells[0].text == after.cells[0].text && after.cells[1].is_null && after.cells[2].text == "0")
}
