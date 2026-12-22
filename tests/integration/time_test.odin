package tests

import "core:testing"
import c "postgres:codec"
import pg "postgres:client"

// PostgreSQL date.c, timestamp.c and oid.c. Each expression is parsed by
// PostgreSQL independently before its send function supplies reference bytes.
@(test)
time_interval_wire :: proc(t: ^testing.T) {
	conn, err := pg.connect(config(t))
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(conn)
	sql := "SELECT '24:00'::time AS clock, '01:02:03.456789+05:45'::timetz AS zoned, interval '2 months -3 days 01:02:03.456789' AS span, '4294967295'::oid AS id"
	result, failure := pg.query_binary(conn, sql)
	defer pg.destroy(&result)
	if !testing.expect(t, failure == nil) do return
	Record :: struct {
		clock: pg.Time_Of_Day,
		zoned: pg.Time_TZ,
		span: pg.Interval,
		id: u32,
	}
	expect := Record{86400000000, {3723456789, 20700}, {3723456789, -3, 2}, 4294967295}
	actual: Record
	if !testing.expect(t, pg.scan_one(&result, &actual) == nil && actual == expect) do return
	params := [4]pg.Param{}
	defer for arg in params {
		if wire, ok := arg.(c.Binary); ok do c.free_binary(wire)
	}
	for v, i in ([]c.Value{expect.clock, expect.zoned, expect.span, expect.id}) {
		wire, ok := c.encode(v)
		if !testing.expect(t, ok) do return
		params[i] = wire
		testing.expect(t, string(wire.data) == result.cells[i].text && wire.oid == result.columns[i].oid)
	}
	bound, bind_err := pg.query_binary(conn, "SELECT $1 AS clock, $2 AS zoned, $3 AS span, $4 AS id", ..params[:])
	defer pg.destroy(&bound)
	testing.expect(t, bind_err == nil && pg.scan_one(&bound, &actual) == nil && actual == expect)
	text, text_err := pg.query(conn, "SELECT $1::oid AS id", expect.id)
	defer pg.destroy(&text)
	oid: struct {id: u32}
	testing.expect(t, text_err == nil && pg.scan_one(&text, &oid) == nil && oid.id == expect.id)
}
