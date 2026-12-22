package tests

import "core:encoding/uuid"
import "core:testing"
import "core:time"
import pg "postgres:client"

@(test)
native_scalars :: proc(t: ^testing.T) {
	c, err := pg.connect(config(t))
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(c)
	Record :: struct {
		id: pg.UUID,
		amount: pg.Decimal,
		doc: pg.JSON,
	}
	id, parse_err := uuid.read("78c4a0d4-0dd8-424b-89b7-27b304bd14ae")
	testing.expect(t, parse_err == nil)
	amount := pg.Decimal{"-123456789012345678901234.567800"}
	doc := pg.JSON{"{\"value\":42}"}
	res, e := pg.query(c, "SELECT $1::uuid id, $2::numeric amount, $3::jsonb doc", id, amount, doc)
	defer pg.destroy(&res)
	if !testing.expectf(t, e == nil, "query %v", e) do return
	out: Record
	testing.expect(t, pg.scan_one(&res, &out) == nil)
	testing.expect(t, out.id == id && out.amount == amount && out.doc.text == "{\"value\": 42}")
}

@(test)
native_temporal :: proc(t: ^testing.T) {
	c, err := pg.connect(config(t))
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(c)
	_, zone := pg.exec(c, "SET TIME ZONE 'Asia/Kathmandu'")
	testing.expect(t, zone == nil)
	Record :: struct {
		day: pg.Date,
		local_ts: pg.Timestamp,
		instant: pg.Timestamp_TZ,
	}
	day := pg.Date{2024, 2, 29}
	stamp := pg.Timestamp{date = day, time = {23, 59, 58, 123456000}}
	instant := time.unix(1700000000, 100000000)
	res, e := pg.query(c, "SELECT $1::date AS day, $2::timestamp local_ts, $3::timestamptz instant", day, stamp, instant)
	defer pg.destroy(&res)
	if !testing.expectf(t, e == nil, "temporal %v", e) do return
	out: Record
	testing.expect(t, pg.scan_one(&res, &out) == nil)
	testing.expectf(t, out.day == day && out.local_ts == stamp && out.instant == instant, "read %v", out)
}

@(test)
native_arrays :: proc(t: ^testing.T) {
	c, err := pg.connect(config(t))
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(c)
	Record :: struct {names: pg.Text_Array, ids: []i64}
	names := pg.Text_Array{{text = "a,b"}, {text = "NULL"}, {is_null = true}, {text = ""}, {text = "λ\"\\{}"}}
	ids := []i64{-9223372036854775808, 0, 9223372036854775807}
	res, e := pg.query(c, "SELECT $1::text[] names, $2::bigint[] ids", names, ids)
	defer pg.destroy(&res)
	if !testing.expectf(t, e == nil, "arrays %v", e) do return
	out: Record
	if !testing.expect(t, pg.scan_one(&res, &out) == nil && len(out.names) == len(names) && len(out.ids) == len(ids)) do return
	for v, i in ids do testing.expect(t, out.ids[i] == v)
	for v, i in names {
		testing.expect(t, out.names[i].is_null == v.is_null && (v.is_null || out.names[i].text == v.text))
	}
	empty, empty_err := pg.query(c, "SELECT $1::text[] names, $2::bigint[] ids", names[:0], ids[:0])
	defer pg.destroy(&empty)
	testing.expect(t, empty_err == nil && pg.scan_one(&empty, &out) == nil && len(out.names) == 0 && len(out.ids) == 0)
}

@(test)
invalid_native_values :: proc(t: ^testing.T) {
	c, err := pg.connect(config(t))
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(c)
	values := []pg.Param{pg.Date{2023, 2, 29}, pg.Decimal{"1oops"}, pg.JSON{"{broken"}, time.unix(1, 1)}
	for v in values {
		_, invalid := pg.exec(c, "SELECT $1::text", v)
		testing.expectf(t, invalid == pg.Error(pg.Failure.Invalid_Parameter), "unexpected bind %v", v)
	}
	for value in ([]string{"{1,NULL}", "{{1},{2}}", "{1,bad}"}) {
		res, e := pg.query(c, "SELECT $1::text ids", value)
		defer pg.destroy(&res)
		out: struct {ids: []i64}
		testing.expect(t, e == nil && pg.scan_one(&res, &out) == pg.Error(pg.Failure.Conversion))
	}
}
