package tests

import "core:crypto/cert_store"
import "core:math"
import "core:testing"
import pg "postgres:client"

@(test)
field_type_oids :: proc(t: ^testing.T) {
	cfg := config(t)
	c, open_err := pg.connect(cfg)
	if !testing.expect(t, open_err == nil) do return
	defer pg.disconnect(c)
	res, err := pg.query(c, "SELECT 1::int4 AS id, 'x'::text AS label, 1::numeric AS n, interval '1 day' AS span WHERE false")
	defer pg.destroy(&res)
	if !testing.expect(t, err == nil && res.rows == 0 && len(res.columns) == 4) do return
	for oid, i in ([4]u32{23, 25, 1700, 1186}) do testing.expect(t, res.columns[i].oid == oid)
	testing.expect(t, res.columns[1].name == "label" && pg.row(&res, 0) == nil)
}

@(test)
empty_query :: proc(t: ^testing.T) {
	cfg := config(t)
	c, open_err := pg.connect(cfg)
	if !testing.expect(t, open_err == nil) do return
	defer pg.disconnect(c)
	for sql in ([]string{"", "  ", "-- comment only", "/* empty */ ;"}) {
		res, err := pg.query(c, sql)
		defer pg.destroy(&res)
		testing.expect(t, err == nil && res.rows == 0 && len(res.columns) == 0 && res.tag == "")
	}
	_, err := pg.exec(c, "SELECT 1")
	testing.expect(t, err == nil)
}

@(test)
command_counts :: proc(t: ^testing.T) {
	cfg := config(t)
	c, open_err := pg.connect(cfg)
	if !testing.expect(t, open_err == nil) do return
	defer pg.disconnect(c)
	statements := []string{
		"CREATE TEMP TABLE counts(i int)",
		"INSERT INTO counts VALUES (1), (2)",
		"UPDATE counts SET i = 3",
		"DELETE FROM counts WHERE i = 4",
		"DELETE FROM counts",
		"CREATE TEMP TABLE populated AS SELECT generate_series(1,10)",
	}
	expected := [6]i64{0, 2, 2, 0, 2, 10}
	for sql, i in statements {
		n, err := pg.exec(c, sql)
		testing.expectf(t, err == nil && n == expected[i], "%s returned %d, %v", sql, n, err)
	}
}

@(test)
quoted_placeholders :: proc(t: ^testing.T) {
	cfg := config(t)
	c, open_err := pg.connect(cfg)
	if !testing.expect(t, open_err == nil) do return
	defer pg.disconnect(c)
	sql := "SELECT $tag$; $2 ' $tag$ AS literal, $1::int AS n /* $3 */ -- $4"
	res, err := pg.query(c, sql, i32(37))
	defer pg.destroy(&res)
	if !testing.expect(t, err == nil && len(res.cells) == 2) do return
	testing.expect(t, res.cells[0].text == "; $2 ' " && res.cells[1].text == "37")
}

@(test)
trailing_spaces :: proc(t: ^testing.T) {
	cfg := config(t)
	c, open_err := pg.connect(cfg)
	if !testing.expect(t, open_err == nil) do return
	defer pg.disconnect(c)
	s := "a  "
	res, err := pg.query(c, "SELECT $1::text, $2::varchar, $3::char(3)", s, s, s)
	defer pg.destroy(&res)
	testing.expect(t, err == nil && len(res.cells) == 3)
	for cell in res.cells do testing.expect(t, cell.text == s)
}

@(test)
null_rebinding :: proc(t: ^testing.T) {
	cfg := config(t)
	c, open_err := pg.connect(cfg)
	if !testing.expect(t, open_err == nil) do return
	defer pg.disconnect(c)
	values := []pg.Param{nil, "", "ok", nil}
	expected := []string{"", "", "ok", ""}
	for value, i in values {
		res, err := pg.query(c, "SELECT $1::text", value)
		defer pg.destroy(&res)
		if !testing.expect(t, err == nil && len(res.cells) == 1) do return
		testing.expect(t, res.cells[0].is_null == (value == nil) && res.cells[0].text == expected[i])
	}
}

@(test)
alternating_parameter_types :: proc(t: ^testing.T) {
	cfg := config(t)
	c, open_err := pg.connect(cfg)
	if !testing.expect(t, open_err == nil) do return
	defer pg.disconnect(c)
	values := []pg.Param{i32(7), "seven", false, i64(-9)}
	expected := []string{"7", "seven", "false", "-9"}
	for value, i in values {
		res, err := pg.query(c, "SELECT $1::text", value)
		defer pg.destroy(&res)
		testing.expect(t, err == nil && len(res.cells) == 1 && res.cells[0].text == expected[i])
	}
}

@(test)
boolean_values :: proc(t: ^testing.T) {
	cfg := config(t)
	c, open_err := pg.connect(cfg)
	if !testing.expect(t, open_err == nil) do return
	defer pg.disconnect(c)
	Pair :: struct {a, b: bool}
	res, err := pg.query(c, "SELECT $1::bool AS a, $2::bool AS b", bool(false), bool(true))
	defer pg.destroy(&res)
	out: Pair
	testing.expect(t, err == nil && pg.scan_one(&res, &out) == nil && !out.a && out.b)
}

@(test)
signed_limits :: proc(t: ^testing.T) {
	cfg := config(t)
	c, open_err := pg.connect(cfg)
	if !testing.expect(t, open_err == nil) do return
	defer pg.disconnect(c)
	Limits :: struct {a, b: i16, c, d: i32, e, f: i64}
	res, err := pg.query(c, "SELECT $1::int2 a, $2::int2 b, $3::int4 c, $4::int4 d, $5::int8 e, $6::int8 f",
		i16(-32768), i16(32767), i32(-2147483648), i32(2147483647), i64(-9223372036854775808), i64(9223372036854775807))
	defer pg.destroy(&res)
	out: Limits
	testing.expect(t, err == nil && pg.scan_one(&res, &out) == nil)
	testing.expect(t, out == Limits{-32768, 32767, -2147483648, 2147483647, -9223372036854775808, 9223372036854775807})
	big, big_err := pg.query(c, "SELECT 9223372036854775808::numeric AS n")
	defer pg.destroy(&big)
	dst: struct {n: i64}
	testing.expect(t, big_err == nil && pg.scan_one(&big, &dst) == pg.Error(pg.Failure.Conversion))
}

@(test)
special_floats :: proc(t: ^testing.T) {
	cfg := config(t)
	c, open_err := pg.connect(cfg)
	if !testing.expect(t, open_err == nil) do return
	defer pg.disconnect(c)
	Floats :: struct {a, b, c: f32, d, e, f: f64}
	res, err := pg.query(c, "SELECT $1::float4 a, $2::float4 b, $3::float4 c, $4::float8 d, $5::float8 e, $6::float8 f",
		math.nan_f32(), math.inf_f32(1), math.inf_f32(-1), math.nan_f64(), math.inf_f64(1), math.inf_f64(-1))
	defer pg.destroy(&res)
	out: Floats
	if !testing.expectf(t, err == nil && pg.scan_one(&res, &out) == nil, "float conversion %v", err) do return
	testing.expect(t, math.is_nan(out.a) && math.is_inf(out.b, 1) && math.is_inf(out.c, -1))
	testing.expect(t, math.is_nan(out.d) && math.is_inf(out.e, 1) && math.is_inf(out.f, -1))
}

@(test)
bytea_boundaries :: proc(t: ^testing.T) {
	roots: cert_store.Store
	cfg := config(t, &roots)
	defer cert_store.destroy(&roots)
	c, open_err := pg.connect(cfg)
	if !testing.expect(t, open_err == nil) do return
	defer pg.disconnect(c)
	payload := make([]byte, 131073)
	defer delete(payload)
	for &v, i in payload do v = byte(i)
	for sql in ([]string{"SET bytea_output = 'hex'", "SET bytea_output = 'escape'"}) {
		_, setting := pg.exec(c, sql)
		if !testing.expect(t, setting == nil) do return
		for n in ([]int{0, 1, 8192, 16384, len(payload)}) {
			res, err := pg.query(c, "SELECT $1::bytea AS data", payload[:n])
			defer pg.destroy(&res)
			out: struct {data: []byte}
			testing.expect(t, err == nil && pg.scan_one(&res, &out) == nil && string(out.data) == string(payload[:n]))
		}
	}
}

@(test)
date_text :: proc(t: ^testing.T) {
	cfg := config(t)
	c, open_err := pg.connect(cfg)
	if !testing.expect(t, open_err == nil) do return
	defer pg.disconnect(c)
	for value in ([]string{"2000-02-29", "infinity", "-infinity"}) {
		res, err := pg.query(c, "SELECT $1::date", value)
		defer pg.destroy(&res)
		testing.expect(t, err == nil && len(res.cells) == 1 && res.cells[0].text == value)
	}
}

@(test)
array_text :: proc(t: ^testing.T) {
	cfg := config(t)
	c, open_err := pg.connect(cfg)
	if !testing.expect(t, open_err == nil) do return
	defer pg.disconnect(c)
	value := "{NULL,\"NULL\",\"a,b\",\"\"}"
	res, err := pg.query(c, "SELECT $1::text[]", value)
	defer pg.destroy(&res)
	testing.expect(t, err == nil && len(res.cells) == 1 && res.cells[0].text == value)
}
