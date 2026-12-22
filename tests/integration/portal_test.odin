package tests

import "core:testing"
import c "postgres:codec"
import pg "postgres:client"

// backend/tcop/postgres.c exec_execute_message returns PortalSuspended for
// a full page, including a full last page. Another Execute discovers EOF.
@(test)
portal_pages :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.max_connections = 1
	pool, create := pg.pool_create(cfg)
	if !testing.expect(t, create == nil) do return
	defer pg.pool_destroy(pool)
	tx, started := pg.begin(pool)
	if !testing.expect(t, started == nil) do return
	defer pg.rollback(&tx)
	conn := tx.conn
	name := "cursor with spaces"
	if !testing.expect(t, pg.prepare(conn, "series", "SELECT generate_series(1, $1::int4) AS n") == nil) do return
	if !testing.expect(t, pg.bind_portal(conn, name, "series", []pg.Param{i32(4)}, true) == nil) do return
	desc, info := pg.describe_portal(conn, name)
	defer pg.destroy(&desc)
	if !testing.expect(t, info == nil && len(desc.columns) == 1 && len(desc.param_oids) == 0) do return
	testing.expect(t, desc.columns[0].format == .Binary && desc.columns[0].oid == c.INT4)
	_, local := pg.fetch_portal(conn, name, -1)
	testing.expect(t, local == pg.Error(pg.Failure.Invalid_Parameter))
	for i in 0..<3 {
		page, err := pg.fetch_portal(conn, name, 2)
		defer pg.destroy(&page)
		if !testing.expectf(t, err == nil && page.suspended == (i < 2), "page %d: %v", i, err) do return
		if i == 2 {
			testing.expect(t, page.rows == 0 && page.tag != "")
			break
		}
		if !testing.expect(t, page.rows == 2 && page.tag == "") do return
		for j in 0..<2 {
			record: struct {n: int}
			testing.expect(t, pg.scan(&page, j, &record) == nil && record.n == i*2+j+1)
		}
	}
	testing.expect(t, pg.close_portal(conn, name) == nil)
	if !testing.expect(t, pg.bind_portal(conn, name, "series", []pg.Param{i32(3)}) == nil) do return
	page, err := pg.fetch_portal(conn, name, 4)
	defer pg.destroy(&page)
	testing.expect(t, err == nil && page.rows == 3 && !page.suspended && page.cells[2].text == "3")
	testing.expect(t, pg.close_portal(conn, name) == nil)
	_, missing := pg.describe_portal(conn, name)
	expect_state(t, missing, "34000")
}

@(test)
prepared_pipeline :: proc(t: ^testing.T) {
	conn, err := pg.connect(config(t))
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(conn)
	testing.expect(t, pg.bind_portal(conn, "portal", "statement") == pg.Error(pg.Failure.State))
	if !testing.expect(t, pg.prepare(conn, "add_one", "SELECT $1::int4 + 1 AS n") == nil) do return
	wire, ok := c.encode(i32(4))
	if !testing.expect(t, ok) do return
	defer c.free_binary(wire)
	single, query_err := pg.query_prepared_binary(conn, "add_one", wire)
	defer pg.destroy(&single)
	record: struct {n: int}
	testing.expect(t, query_err == nil && pg.scan_one(&single, &record) == nil && record.n == 5)
	commands := []pg.Command{
		{prepared = "add_one", args = []pg.Param{wire}, binary = true},
		{prepared = "missing"},
		{sql = "SELECT 12", sync_after = true},
		{prepared = "add_one", args = []pg.Param{i32(20)}},
	}
	items, piped := pg.pipeline(conn, commands)
	defer pg.destroy_outcomes(items)
	if !testing.expect(t, piped == nil && len(items) == 4) do return
	testing.expect(t, items[0].err == nil && pg.scan_one(&items[0].result, &record) == nil && record.n == 5)
	expect_state(t, items[1].err, "26000")
	testing.expect(t, items[2].err == pg.Error(pg.Failure.Pipeline_Aborted))
	testing.expect(t, items[3].err == nil && items[3].result.cells[0].text == "21")
	commands[0].sql = "SELECT 1"
	_, local := pg.batch(conn, commands)
	testing.expect(t, local == pg.Error(pg.Failure.Invalid_Parameter))
	count, executed := pg.exec_prepared(conn, "add_one", i32(1))
	testing.expect(t, executed == nil && count == 1)
}

@(test)
binary_stream :: proc(t: ^testing.T) {
	conn, err := pg.connect(config(t))
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(conn)
	sum := 0
	visit :: proc(cols: []pg.Column, cells: []pg.Cell, data: rawptr) -> bool {
		if len(cols) != 1 || cols[0].format != .Binary || cells[0].is_null do return false
		v, ok := c.decode(cols[0].oid, transmute([]byte)cells[0].text)
		if !ok do return false
		defer c.free_value(v)
		n, typed := v.(i32)
		if !typed do return false
		(^int)(data)^ += int(n)
		return n < 3
	}
	n, streamed := pg.stream_binary(conn, "SELECT generate_series(1,$1::int)", visit, &sum, i32(1000))
	testing.expect(t, streamed == nil && n == 3 && sum == 6)
	_, next := pg.exec(conn, "SELECT 1")
	testing.expect(t, next == nil)
}
