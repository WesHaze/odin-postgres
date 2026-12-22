package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import pg "postgres:client"

expect_state :: proc(t: ^testing.T, err: pg.Error, code: string) {
	e, ok := err.(pg.Server_Error)
	testing.expectf(t, ok && string(e.code[:]) == code && e.length > 0, "expected %s, got %v", code, err)
}

@(test)
transaction_states :: proc(t: ^testing.T) {
	cfg := config(t)
	c, open_err := pg.connect(cfg)
	if !testing.expect(t, open_err == nil) do return
	defer pg.disconnect(c)
	testing.expect(t, c.status == 'I' && pg.transaction_status(c) == .Idle)
	_, begin_err := pg.exec(c, "BEGIN")
	testing.expect(t, begin_err == nil && c.status == 'T' && pg.transaction_status(c) == .In_Transaction)
	_, failed := pg.exec(c, "SELECT 1/0")
	testing.expect(t, failed != nil && c.status == 'E' && pg.transaction_status(c) == .In_Error)
	_, blocked := pg.exec(c, "SELECT 1")
	expect_state(t, blocked, "25P02")
	_, recovered := pg.exec(c, "ROLLBACK")
	testing.expect(t, recovered == nil && c.status == 'I')
}

@(test)
savepoint_recovery :: proc(t: ^testing.T) {
	cfg := config(t)
	c, open_err := pg.connect(cfg)
	if !testing.expect(t, open_err == nil) do return
	defer pg.disconnect(c)
	_, start := pg.exec(c, "BEGIN")
	testing.expect(t, start == nil)
	_, saved := pg.exec(c, "SAVEPOINT checkpoint_one")
	testing.expect(t, saved == nil)
	for _ in 0..<2 {
		_, failed := pg.exec(c, "SELECT 1/0")
		expect_state(t, failed, "22012")
		_, restored := pg.exec(c, "ROLLBACK TO checkpoint_one")
		testing.expect(t, restored == nil && c.status == 'T')
	}
	_, released := pg.exec(c, "RELEASE SAVEPOINT checkpoint_one")
	testing.expect(t, released == nil)
	_, end := pg.exec(c, "COMMIT")
	testing.expect(t, end == nil && c.status == 'I')
}

@(test)
invalid_savepoint :: proc(t: ^testing.T) {
	cfg := config(t)
	c, open_err := pg.connect(cfg)
	if !testing.expect(t, open_err == nil) do return
	defer pg.disconnect(c)
	_, start := pg.exec(c, "BEGIN")
	testing.expect(t, start == nil)
	_, failed := pg.exec(c, "ROLLBACK TO missing")
	expect_state(t, failed, "3B001")
	_, end := pg.exec(c, "ROLLBACK")
	testing.expect(t, end == nil && c.status == 'I')
}

@(test)
constraint_sqlstates :: proc(t: ^testing.T) {
	cfg := config(t)
	c, open_err := pg.connect(cfg)
	if !testing.expect(t, open_err == nil) do return
	defer pg.disconnect(c)
	_, create_err := pg.exec(c, "CREATE TEMP TABLE rules(id int PRIMARY KEY, n int NOT NULL CHECK(n>0), parent int REFERENCES rules(id))")
	if !testing.expect(t, create_err == nil) do return
	_, insert_err := pg.exec(c, "INSERT INTO rules VALUES (1, 1, NULL)")
	testing.expect(t, insert_err == nil)
	values := [4][3]pg.Param{
		{i32(1), i32(1), nil},
		{i32(2), nil, nil},
		{i32(2), i32(0), nil},
		{i32(2), i32(1), i32(88)},
	}
	codes := []string{"23505", "23502", "23514", "23503"}
	for &value, i in values {
		_, err := pg.exec(c, "INSERT INTO rules VALUES ($1, $2, $3)", ..value[:])
		expect_state(t, err, codes[i])
		if e, ok := err.(pg.Server_Error); ok && i == 0 {
			testing.expect(t, pg.error_name(&e.constraint) == "rules_pkey")
		}
		testing.expect(t, c.status == 'I')
	}
	n, final := pg.exec(c, "DELETE FROM rules")
	testing.expect(t, final == nil && n == 1)
}

@(test)
server_column_error :: proc(t: ^testing.T) {
	cfg := config(t)
	c, open_err := pg.connect(cfg)
	if !testing.expect(t, open_err == nil) do return
	defer pg.disconnect(c)
	_, created := pg.exec(c, "CREATE TEMP TABLE required_fields (name text NOT NULL)")
	if !testing.expect(t, created == nil) do return
	_, err := pg.exec(c, "INSERT INTO required_fields VALUES (NULL)")
	expect_state(t, err, "23502")
	_, next := pg.exec(c, "SELECT 42")
	testing.expect(t, next == nil)
	if e, ok := err.(pg.Server_Error); ok {
		testing.expect(t, pg.error_name(&e.schema) != "")
		testing.expect(t, pg.error_name(&e.table) == "required_fields")
		testing.expect(t, pg.error_name(&e.column) == "name")
		testing.expect(t, pg.error_name(&e.data_type) == "")
	}
}

@(test)
notice_drain :: proc(t: ^testing.T) {
	cfg := config(t)
	c, open_err := pg.connect(cfg)
	if !testing.expect(t, open_err == nil) do return
	defer pg.disconnect(c)
	_, warning := pg.exec(c, "DO $$ BEGIN RAISE WARNING 'fixture warning'; END $$")
	testing.expect(t, warning == nil)
	res, err := pg.query(c, "SELECT 42")
	defer pg.destroy(&res)
	testing.expect(t, err == nil && len(res.cells) == 1 && res.cells[0].text == "42")
}

@(test)
partial_row_error :: proc(t: ^testing.T) {
	cfg := config(t)
	c, open_err := pg.connect(cfg)
	if !testing.expect(t, open_err == nil) do return
	defer pg.disconnect(c)
	res, err := pg.query(c, "SELECT 100 / n FROM generate_series(2000,0,-1) AS n")
	defer pg.destroy(&res)
	expect_state(t, err, "22012")
	testing.expect(t, res.rows == 0 && len(res.cells) == 0 && c.status == 'I')
	_, next := pg.exec(c, "SELECT 1")
	testing.expect(t, next == nil)
}

@(test)
transaction_tags :: proc(t: ^testing.T) {
	cfg := config(t)
	c, open_err := pg.connect(cfg)
	if !testing.expect(t, open_err == nil) do return
	defer pg.disconnect(c)
	sql := []string{"BEGIN", "CREATE TEMP TABLE tags(n int)", "INSERT INTO tags VALUES (1), (2)", "COMMIT"}
	tags := []string{"BEGIN", "CREATE TABLE", "INSERT 0 2", "COMMIT"}
	for stmt, i in sql {
		res, err := pg.query(c, stmt)
		defer pg.destroy(&res)
		testing.expect(t, err == nil && res.tag == tags[i])
		if i == 2 do testing.expect(t, res.rows_affected == 2)
	}
}

@(test)
untyped_parameter :: proc(t: ^testing.T) {
	cfg := config(t)
	c, open_err := pg.connect(cfg)
	if !testing.expect(t, open_err == nil) do return
	defer pg.disconnect(c)
	res, err := pg.query(c, "SELECT $1", string("untyped"))
	defer pg.destroy(&res)
	testing.expect(t, err == nil && res.rows == 1 && res.columns[0].oid == 25 && res.cells[0].text == "untyped")
}

@(test)
series_cardinality :: proc(t: ^testing.T) {
	cfg := config(t)
	c, open_err := pg.connect(cfg)
	if !testing.expect(t, open_err == nil) do return
	defer pg.disconnect(c)
	for count in ([]int{0, 1, 257}) {
		res, err := pg.query(c, "SELECT generate_series(1, $1::integer)", count)
		defer pg.destroy(&res)
		testing.expect(t, err == nil && res.rows == count && res.rows_affected == i64(count))
		testing.expect(t, pg.row(&res, -1) == nil && pg.row(&res, count) == nil)
	}
}

@(test)
domain_diagnostics :: proc(t: ^testing.T) {
	cfg := config(t)
	c, open_err := pg.connect(cfg)
	if !testing.expect(t, open_err == nil) do return
	defer pg.disconnect(c)
	_, created := pg.exec(c, "CREATE DOMAIN pg_temp.positive AS int CONSTRAINT greater_than_zero CHECK (VALUE > 0)")
	if !testing.expect(t, created == nil) do return
	_, err := pg.exec(c, "SELECT (-2)::pg_temp.positive")
	expect_state(t, err, "23514")
	if e, ok := err.(pg.Server_Error); ok {
		testing.expect(t, pg.error_name(&e.data_type) == "positive")
		testing.expect(t, pg.error_name(&e.constraint) == "greater_than_zero")
	}
}

@(test)
transaction_isolation :: proc(t: ^testing.T) {
	cfg := config(t)
	c, open_err := pg.connect(cfg)
	if !testing.expect(t, open_err == nil) do return
	defer pg.disconnect(c)
	before, err := pg.query(c, "SHOW transaction_isolation")
	defer pg.destroy(&before)
	if !testing.expect(t, err == nil && before.rows == 1) do return
	_, start := pg.exec(c, "BEGIN ISOLATION LEVEL SERIALIZABLE")
	testing.expect(t, start == nil)
	inside, check := pg.query(c, "SHOW transaction_isolation")
	defer pg.destroy(&inside)
	testing.expect(t, check == nil && inside.rows == 1 && inside.cells[0].text == "serializable")
	_, rolled := pg.exec(c, "ROLLBACK")
	testing.expect(t, rolled == nil)
	after, restored := pg.query(c, "SHOW transaction_isolation")
	defer pg.destroy(&after)
	testing.expect(t, restored == nil && after.rows == 1 && after.cells[0].text == before.cells[0].text)
}

@(test)
read_only_transaction :: proc(t: ^testing.T) {
	cfg := config(t)
	c, open_err := pg.connect(cfg)
	if !testing.expect(t, open_err == nil) do return
	defer pg.disconnect(c)
	_, start := pg.exec(c, "BEGIN READ ONLY")
	testing.expect(t, start == nil)
	_, err := pg.exec(c, "CREATE TABLE forbidden_in_read_only(n int)")
	expect_state(t, err, "25006")
	_, rolled := pg.exec(c, "ROLLBACK")
	testing.expect(t, rolled == nil && c.status == 'I')
}

@(test)
numeric_text_precision :: proc(t: ^testing.T) {
	cfg := config(t)
	c, open_err := pg.connect(cfg)
	if !testing.expect(t, open_err == nil) do return
	defer pg.disconnect(c)
	s := "123456789012345678901234567890.000000000000000000123400"
	res, err := pg.query(c, "SELECT $1::numeric", s)
	defer pg.destroy(&res)
	testing.expect(t, err == nil && len(res.cells) == 1 && res.cells[0].text == s)
}

@(test)
parameter_count_limit :: proc(t: ^testing.T) {
	cfg := config(t)
	c, open_err := pg.connect(cfg)
	if !testing.expect(t, open_err == nil) do return
	defer pg.disconnect(c)
	args := make([]pg.Param, 65536)
	defer delete(args)
	_, rejected := pg.exec(c, "SELECT 1", ..args)
	testing.expect(t, rejected == pg.Error(pg.Failure.Invalid_Parameter))

	// One array expression avoids the PostgreSQL target list column limit.
	sql: strings.Builder
	defer strings.builder_destroy(&sql)
	strings.write_string(&sql, "SELECT cardinality(ARRAY[")
	for i in 1..=65535 {
		if i != 1 do strings.write_byte(&sql, ',')
		fmt.sbprintf(&sql, "$%d::int", i)
	}
	strings.write_string(&sql, "])")
	res, err := pg.query(c, strings.to_string(sql), ..args[:65535])
	defer pg.destroy(&res)
	testing.expectf(t, err == nil && len(res.cells) == 1 && res.cells[0].text == "65535", "bind limit %v", err)
}
