package tests

import "core:encoding/hex"
import "core:testing"
import c "postgres:codec"
import cb "postgres:copybin"
import pg "postgres:client"

@(test)
binary_postgres_send :: proc(t: ^testing.T) {
	cfg := config(t)
	conn, err := pg.connect(cfg)
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(conn)
	sql := "SELECT encode(int2send((-32768)::int2), 'hex'), encode(int4send(-1234567), 'hex'), encode(int8send(-9223372036854775807), 'hex'), encode(float4send(1.25::float4), 'hex'), encode(float8send(-4.5::float8), 'hex'), encode(date_send('2000-01-01'::date), 'hex'), encode(timestamp_send('2000-01-01 00:00:00'::timestamp), 'hex'), encode(array_send(ARRAY[-9,0,42]::int8[]), 'hex'), encode(array_send(ARRAY['a',NULL,'','NULL']::text[]), 'hex'), encode(jsonb_send('[]'::jsonb), 'hex')"
	result, query_err := pg.query(conn, sql)
	defer pg.destroy(&result)
	if !testing.expectf(t, query_err == nil && len(result.cells) == 10, "binary send query: %v", query_err) do return
	values := []c.Value{i16(-32768), i32(-1234567), i64(-9223372036854775807), f32(1.25), f64(-4.5), c.Date{2000,1,1}, c.Timestamp{date = {2000,1,1}}, []i64{-9,0,42}, c.Text_Array{{text="a"},{is_null=true},{text=""},{text="NULL"}}, c.JSONB{"[]"}}
	for value, i in values {
		encoded, ok := c.encode(value)
		if !testing.expect(t, ok) do return
		hex_data, hex_err := hex.encode(encoded.data)
		testing.expect(t, hex_err == nil && string(hex_data) == result.cells[i].text)
		delete(hex_data)
		decoded, valid := c.decode(encoded.oid, encoded.data)
		testing.expect(t, valid)
		c.free_value(decoded)
		c.free_binary(encoded)
	}
}

@(test)
binary_query_copy :: proc(t: ^testing.T) {
	cfg := config(t)
	conn, err := pg.connect(cfg)
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(conn)
	encoded, ok := c.encode(i64(-42))
	if !testing.expect(t, ok) do return
	defer c.free_binary(encoded)
	result, query_err := pg.query_binary(conn, "SELECT $1::int8 AS id, ARRAY['a',NULL,'']::text[] AS names", encoded)
	defer pg.destroy(&result)
	if !testing.expect(t, query_err == nil) do return
	record: struct {id: i64, names: pg.Text_Array}
	testing.expect(t, pg.scan_one(&result, &record) == nil && record.id == -42 && len(record.names) == 3 && record.names[1].is_null)

	_, create_err := pg.exec(conn, "CREATE TEMP TABLE binary_copy_test (id bigint, value text)")
	if !testing.expect(t, create_err == nil) do return
	data: [dynamic]byte
	defer delete(data)
	cb.append_header(&data)
	testing.expect(t, cb.append_row(&data, []c.Binary{encoded, {data = []byte{'h','i'}}}))
	testing.expect(t, cb.append_row(&data, []c.Binary{{data = []byte{0,0,0,0,0,0,0,1}}, {is_null = true}}))
	cb.append_footer(&data)
	fixture := Copy_Fixture{chunks = []string{string(data[:7]), string(data[7:])}}
	defer delete(fixture.output)
	count, in_err := pg.copy_in(conn, "COPY binary_copy_test FROM STDIN (FORMAT binary)", provide_chunk, &fixture)
	if !testing.expect(t, in_err == nil && count == 2) do return
	out_count, out_err := pg.copy_out(conn, "COPY (SELECT id, value FROM binary_copy_test ORDER BY id) TO STDOUT (FORMAT binary)", collect_chunk, &fixture)
	if !testing.expect(t, out_err == nil && out_count == 2) do return
	decoder := cb.init()
	defer cb.destroy(&decoder)
	testing.expect(t, cb.feed(&decoder, fixture.output[:]))
	status, row := cb.next(&decoder)
	testing.expect(t, status == .Row && len(row) == 2 && string(row[0].data) == string(encoded.data) && string(row[1].data) == "hi")
	status, row = cb.next(&decoder)
	testing.expect(t, status == .Row && len(row) == 2 && row[1].is_null)
	status, _ = cb.next(&decoder)
	testing.expect(t, status == .Done)
}
