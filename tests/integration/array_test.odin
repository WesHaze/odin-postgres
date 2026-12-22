package tests

import "core:testing"
import pg "postgres:client"
import c "postgres:codec"

// Adapt the zero-based grid in src/test/regress/sql/arrays.sql. The
// native Bind payload must equal array_send, including NULL elements.
@(test)
binary_matrix :: proc(t: ^testing.T) {
	conn, err := pg.connect(config(t))
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(conn)
	fields: [9]c.Binary
	defer {
		for v in fields do c.free_binary(v)
	}
	for &v, i in fields {
		if i == 4 {
			v.is_null = true
			continue
		}
		wire, ok := c.encode(i32(i+1))
		if !testing.expect(t, ok) do return
		v = wire
	}
	dims := []c.Dimension{{3, 0}, {3, 0}}
	encoded, ok := c.encode_array(c.INT4_ARRAY, c.INT4, dims, fields[:])
	defer c.free_binary(encoded)
	if !testing.expect(t, ok) do return
	sql :: "SELECT $1::int4[] AS grid, array_send('[0:2][0:2]={{1,2,3},{4,NULL,6},{7,8,9}}'::int4[]) AS wire, ($1::int4[])[2][1] AS point"
	res, query_err := pg.query_binary(conn, sql, encoded)
	defer pg.destroy(&res)
	if !testing.expectf(t, query_err == nil, "grid query %v", query_err) do return
	out: struct {grid: pg.Binary_Array, wire: []byte, point: i32}
	if !testing.expect(t, pg.scan_one(&res, &out) == nil) do return
	testing.expect(t, out.point == 8 && string(out.wire) == string(encoded.data))
	view := out.grid
	testing.expect(t, view.element_oid == c.INT4 && view.rank == 2 && view.count == 9)
	testing.expect(t, view.dimensions[0] == dims[0] && view.dimensions[1] == dims[1])
	cursor := c.elements(view)
	for expected in fields {
		field, valid := c.next_element(&cursor)
		testing.expect(t, valid && field.is_null == expected.is_null && string(field.data) == string(expected.data))
	}
}
