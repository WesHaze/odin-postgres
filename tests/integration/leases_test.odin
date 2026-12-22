package tests

import "core:testing"
import c "postgres:codec"
import pg "postgres:client"

@(test)
exchange_leases :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.max_connections = 1
	pool, create := pg.pool_create(cfg)
	if !testing.expect(t, create == nil) do return
	defer pg.pool_destroy(pool)
	tx, started := pg.begin(pool)
	if !testing.expect(t, started == nil) do return
	defer pg.rollback(&tx)
	_, ddl := pg.exec(&tx, "CREATE TEMP TABLE leased_rows (id int4)")
	if !testing.expect(t, ddl == nil) do return
	f := Copy_Fixture{chunks = []string{"1\n2\n"}}
	defer delete(f.output)
	count, input := pg.copy_in(&tx, "COPY leased_rows FROM STDIN", provide_chunk, &f)
	testing.expect(t, input == nil && count == 2)
	commands := []pg.Command{{sql = "SELECT count(*) FROM leased_rows", binary = true}}
	items, err := pg.pipeline(&tx, commands)
	defer pg.destroy_outcomes(items)
	if !testing.expect(t, err == nil && len(items) == 1 && items[0].err == nil) do return
	testing.expect(t, items[0].result.columns[0].format == .Binary)
	value, ok := c.decode(c.INT8, transmute([]byte)items[0].result.cells[0].text)
	n, typed := value.(i64)
	testing.expect(t, ok && typed && n == 2)
	testing.expect(t, pg.rollback(&tx) == nil)
	if _, closed := pg.batch(&tx, commands); !testing.expect(t, closed == pg.Error(pg.Failure.State)) do return
	rows, output := pg.copy_out(pool, "COPY (SELECT 123) TO STDOUT", collect_chunk, &f)
	testing.expect(t, output == nil && rows == 1 && string(f.output[:]) == "123\n")
	res, read := pg.query_binary(pool, "SELECT 12::int4 AS n")
	defer pg.destroy(&res)
	record: struct {n: int}
	testing.expect(t, read == nil && pg.scan_one(&res, &record) == nil && record.n == 12)
	testing.expect(t, pg.stats(pool).idle == 1)
}

// A uniqueness error can surface at Sync after the final CommandComplete.
@(test)
deferred_pipeline_error :: proc(t: ^testing.T) {
	conn, err := pg.connect(config(t))
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(conn)
	_, created := pg.exec(conn, "CREATE TEMP TABLE unique_later (v int UNIQUE DEFERRABLE INITIALLY DEFERRED)")
	if !testing.expect(t, created == nil) do return
	items, pipeline := pg.pipeline(conn, []pg.Command{
		{sql = "INSERT INTO unique_later VALUES (1), (1)", sync_after = true},
		{sql = "SELECT count(*) FROM unique_later"},
	})
	defer pg.destroy_outcomes(items)
	if !testing.expectf(t, pipeline == nil && len(items) == 2, "pipeline %v", pipeline) do return
	expect_state(t, items[0].err, "23505")
	testing.expect(t, items[0].result.tag == "" && items[1].err == nil && items[1].result.cells[0].text == "0")
}
