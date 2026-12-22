package tests

import "core:strconv"
import "core:testing"
import pg "postgres:client"

Counter :: struct {
	count, limit: int,
	bad: bool,
}

visit :: proc(columns: []pg.Column, cells: []pg.Cell, data: rawptr) -> bool {
	state := (^Counter)(data)
	state.count += 1
	n, ok := strconv.parse_int(cells[0].text)
	if !ok || n != state.count || len(columns) != 2 || !cells[1].is_null do state.bad = true
	return state.limit == 0 || state.count < state.limit
}

@(test)
stream_many :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.max_connections = 1
	pool, err := pg.pool_create(cfg)
	if !testing.expect(t, err == nil) do return
	defer pg.pool_destroy(pool)
	state: Counter
	count, e := pg.stream(pool, "SELECT generate_series(1, $1::int), NULL::int", visit, &state, int(100000))
	testing.expect(t, e == nil && count == 100000 && !state.bad)
	testing.expect(t, pg.stats(pool).idle == 1)
}

@(test)
stream_drain :: proc(t: ^testing.T) {
	c, err := pg.connect(config(t))
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(c)
	state := Counter{limit = 3}
	n, e := pg.stream(c, "SELECT generate_series(1,10000), NULL::text", visit, &state)
	testing.expect(t, n == 3 && e == nil && !state.bad)
	state = {limit = 1}
	seen, late := pg.stream(c, "SELECT i + 1/(10000-i), NULL::int FROM generate_series(1,10000) i", visit, &state)
	testing.expect(t, seen == 1 && !state.bad)
	expect_state(t, late, "22012")
	_, next := pg.exec(c, "SELECT 1")
	testing.expect(t, next == nil)
}

cancel_after_result :: proc(columns: []pg.Column, cells: []pg.Cell, data: rawptr) -> bool {
	_ = pg.cancel((^pg.Connection)(data))
	return false
}

@(test)
late_cancel :: proc(t: ^testing.T) {
	c, err := pg.connect(config(t))
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(c)
	_, e := pg.stream(c, "SELECT 1", cancel_after_result, c)
	// If the query already finished, the session must be retired before reuse.
	if e == nil {
		_, next := pg.exec(c, "SELECT 1")
		testing.expect(t, c.broken && next == pg.Error(pg.Failure.State))
	} else {
		expect_state(t, e, "57014")
	}
}

@(test)
statement_lru :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.statement_cache_capacity = 2
	c, err := pg.connect(cfg)
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(c)
	for sql in ([]string{"SELECT $1::int + 1", "SELECT $1::int + 2", "SELECT $1::int + 1", "SELECT $1::int + 3"}) {
		_, e := pg.exec(c, sql, int(2))
		testing.expect(t, e == nil)
	}
	r, e := pg.query(c, "SELECT statement, (custom_plans+generic_plans)::text FROM pg_prepared_statements ORDER BY statement")
	defer pg.destroy(&r)
	if !testing.expect(t, e == nil && r.rows == 2) do return
	testing.expect(t, r.cells[0].text == "SELECT $1::int + 1" && r.cells[1].text == "2")
	testing.expect(t, r.cells[2].text == "SELECT $1::int + 3")
	_, clear_err := pg.exec(c, "DEALLOCATE ALL")
	_, next := pg.exec(c, "SELECT $1::int + 1", int(10))
	testing.expect(t, clear_err == nil && next == nil)
}

@(test)
plan_invalidation :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.statement_cache_capacity = 1
	c, err := pg.connect(cfg)
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(c)
	_, ddl := pg.exec(c, "CREATE TEMP TABLE changing(id int)")
	sql := "SELECT * FROM changing WHERE id = $1"
	_, first := pg.exec(c, sql, int(1))
	_, alter := pg.exec(c, "ALTER TABLE changing ADD COLUMN note text")
	testing.expect(t, ddl == nil && first == nil && alter == nil)
	_, stale := pg.exec(c, sql, int(1))
	expect_state(t, stale, "0A000")
	res, retry := pg.query(c, sql, int(1))
	defer pg.destroy(&res)
	testing.expect(t, retry == nil && len(res.columns) == 2)
}

@(test)
cache_session_boundary :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.statement_cache_capacity = 2
	cfg.max_connections = 1
	pool, err := pg.pool_create(cfg)
	if !testing.expect(t, err == nil) do return
	defer pg.pool_destroy(pool)
	tx, start := pg.begin(pool)
	if !testing.expect(t, start == nil) do return
	defer pg.rollback(&tx)
	state: Counter
	_, query_err := pg.stream(&tx, "SELECT $1::int, NULL", visit, &state, int(1))
	testing.expect(t, query_err == nil && !state.bad && len(tx.conn.statements) == 1)
	testing.expect(t, pg.commit(&tx) == nil)
	n, check := pg.exec(pool, "SELECT 1 FROM pg_prepared_statements")
	testing.expect(t, check == nil && n == 0)
}
