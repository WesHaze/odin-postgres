package tests

import "core:strings"
import "core:testing"
import "core:time"
import pg "postgres:client"

// PostgreSQL libpq_pipeline.c test_pipeline_abort and test_multi_pipelines.
@(test)
pipeline_sync :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.query_timeout = 5*time.Second
	c, err := pg.connect(cfg)
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(c)
	_, create := pg.exec(c, "CREATE TEMP TABLE piped (id int PRIMARY KEY)")
	if !testing.expect(t, create == nil) do return
	cmds := []pg.Command{
		{sql = "INSERT INTO piped VALUES ($1)", args = []pg.Param{i32(1)}},
		{sql = "SELECT 1 / i FROM generate_series(3, -1, -1) i"},
		{sql = "INSERT INTO piped VALUES (2)", sync_after = true},
		{sql = "SELECT count(*) FROM piped"},
	}
	items, pipe_err := pg.pipeline(c, cmds)
	defer pg.destroy_outcomes(items)
	if !testing.expectf(t, pipe_err == nil && len(items) == 4, "pipeline %v", pipe_err) do return
	testing.expect(t, items[0].err == nil && items[0].result.rows_affected == 1)
	expect_state(t, items[1].err, "22012")
	testing.expect(t, items[1].result.rows == 0 && len(items[1].result.columns) == 0)
	testing.expect(t, items[2].err == pg.Error(pg.Failure.Pipeline_Aborted))
	testing.expect(t, items[3].err == nil && items[3].result.cells[0].text == "0")
	separate, batch_err := pg.batch(c, cmds)
	defer pg.destroy_outcomes(separate)
	if !testing.expect(t, batch_err == nil && len(separate) == 4) do return
	expect_state(t, separate[1].err, "22012")
	testing.expect(t, separate[2].err == nil && separate[3].result.cells[0].text == "2")
	cmds[2].sql = "SELECT 1\x00"
	_, local := pg.pipeline(c, cmds)
	testing.expect(t, local == pg.Error(pg.Failure.Invalid_Parameter) && !c.broken)
}

@(test)
pipeline_windows :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.query_timeout = 10*time.Second
	c, err := pg.connect(cfg)
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(c)
	payload := strings.repeat("z", 20000)
	defer delete(payload)
	cmds := make([]pg.Command, 500)
	defer delete(cmds)
	for &cmd in cmds do cmd.sql = "SELECT 7"
	cmds[275] = {sql = "SELECT length($1::text)", args = []pg.Param{payload}}
	cmds[450].sync_after = true
	for run in 0..<2 {
		if run == 1 do cmds[2].sql = "SELECT 1/0"
		items, failure := pg.pipeline(c, cmds)
		defer pg.destroy_outcomes(items)
		if !testing.expectf(t, failure == nil && len(items) == 500, "window %v", failure) do return
		if run == 0 {
			testing.expect(t, items[275].result.cells[0].text == "20000")
		} else {
			expect_state(t, items[2].err, "22012")
			testing.expect(t, items[450].err == pg.Error(pg.Failure.Pipeline_Aborted))
		}
		testing.expect(t, items[451].err == nil && items[499].result.cells[0].text == "7")
	}
}

@(test)
explicit_statements :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.statement_cache_capacity = 2
	c, err := pg.connect(cfg)
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(c)
	testing.expect(t, pg.prepare(c, "add_one", "SELECT $1 + 1 AS answer", []u32{23}) == nil)
	desc, info := pg.describe_prepared(c, "add_one")
	defer pg.destroy(&desc)
	if !testing.expect(t, info == nil && len(desc.param_oids) == 1 && len(desc.columns) == 1) do return
	testing.expect(t, desc.param_oids[0] == 23 && desc.columns[0].name == "answer" && desc.columns[0].oid == 23)
	expect_state(t, pg.prepare(c, "add_one", "SELECT 1"), "42P05")
	res, run := pg.query_prepared(c, "add_one", i32(41))
	defer pg.destroy(&res)
	testing.expect(t, run == nil && res.cells[0].text == "42")
	testing.expect(t, pg.close_prepared(c, "add_one") == nil)
	_, missing := pg.query_prepared(c, "add_one", i32(3))
	expect_state(t, missing, "26000")
	testing.expect(t, !c.broken && pg.prepare(c, "odin_pg_0", "SELECT 1") == pg.Error(pg.Failure.Invalid_Parameter))
}

@(test)
simple_results :: proc(t: ^testing.T) {
	c, err := pg.connect(config(t))
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(c)
	items, failure := pg.simple(c, "SELECT 'a;b'; SELECT 2; SELECT 1/0; SELECT 4")
	defer pg.destroy_outcomes(items)
	if !testing.expect(t, failure == nil && len(items) == 3) do return
	testing.expect(t, items[0].result.cells[0].text == "a;b" && items[1].result.cells[0].text == "2")
	expect_state(t, items[2].err, "22012")
	empty, blank := pg.simple(c, "  ; ")
	defer pg.destroy_outcomes(empty)
	testing.expect(t, blank == nil && len(empty) == 1 && empty[0].err == nil && !c.broken)
}
