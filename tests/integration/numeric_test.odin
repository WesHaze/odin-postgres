package tests

import "core:testing"
import c "postgres:codec"
import pg "postgres:client"

@(test)
numeric_wire :: proc(t: ^testing.T) {
	conn, err := pg.connect(config(t))
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(conn)
	for text in ([]string{"0", "-0.00", "-17.00300", "1.2000e2", "1e-8", "12340000", "-9.9975e-14", "123456789012345678901234567890.00001230", "1e131071", "1e-16383", "Infinity", "-Infinity", "NaN"}) {
		wire, encoded := c.encode(c.Decimal{text})
		defer c.free_binary(wire)
		if !testing.expectf(t, encoded, "encode %s", text) do return
		// $1 uses the native encoder. $2 is independently parsed as text by
		// PostgreSQL and serialized by its C numeric_send implementation.
		res, failure := pg.query_binary(conn, "SELECT $1 AS amount, numeric_send($2::numeric) AS wire, $2::numeric::text AS canonical", wire, text)
		defer pg.destroy(&res)
		if !testing.expectf(t, failure == nil, "query %s: %v", text, failure) do return
		record: struct {amount: pg.Decimal, wire: []byte, canonical: string}
		if !testing.expect(t, pg.scan_one(&res, &record) == nil) do return
		testing.expectf(t, string(record.wire) == string(wire.data), "numeric_send %s", text)
		testing.expectf(t, record.amount.text == record.canonical, "numeric_out %s", text)
	}
}
