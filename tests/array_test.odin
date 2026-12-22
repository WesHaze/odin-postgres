package tests

import "core:testing"
import c "postgres:codec"

@(test)
array_dimensions :: proc(t: ^testing.T) {
	dims := []c.Dimension{{2, -1}, {2, 0}}
	fields := []c.Binary{
		{oid = c.TEXT, data = []byte{'x'}}, {is_null = true},
		{oid = c.TEXT}, {oid = c.TEXT, data = []byte{'N', 'U', 'L', 'L'}},
	}
	raw, encoded := c.encode_array(c.TEXT_ARRAY, c.TEXT, dims, fields)
	defer c.free_binary(raw)
	if !testing.expect(t, encoded && raw.oid == c.TEXT_ARRAY) do return
	view, decoded := c.decode_array(raw.data)
	if !testing.expect(t, decoded && view.rank == 2 && view.count == 4 && view.element_oid == c.TEXT) do return
	testing.expect(t, view.dimensions[0] == dims[0] && view.dimensions[1] == dims[1])
	it := c.elements(view)
	seen := 0
	for field in c.next_element(&it) {
		testing.expect(t, field.oid == c.TEXT && field.is_null == fields[seen].is_null)
		testing.expect(t, string(field.data) == string(fields[seen].data))
		seen += 1
	}
	testing.expect(t, seen == len(fields))
	_, flat := c.decode(raw.oid, raw.data)
	testing.expect(t, !flat)
	for n in 0..<len(raw.data) {
		_, valid := c.decode_array(raw.data[:n])
		if !testing.expect(t, !valid) do return
	}
	// A zero flag cannot describe a NULL. The same payload must also
	// reject otherwise valid dimensions whose product exceeds the data.
	for at in ([]int{3, 7, 15, 23, 31}) {
		old := raw.data[at]
		raw.data[at] = 0 if at == 7 else 0xff
		_, valid := c.decode_array(raw.data)
		testing.expectf(t, !valid, "malformed header at %d", at)
		raw.data[at] = old
	}
	for shape in ([][]c.Dimension{
		{{2, 1}}, {{4, max(i32)-3}}, {{-1, 0}}, {{65536, 0}, {65536, 0}},
		{{1, 0}, {1, 0}, {1, 0}, {1, 0}, {1, 0}, {1, 0}, {4, 0}},
	}) {
		bad, accepted := c.encode_array(c.TEXT_ARRAY, c.TEXT, shape, fields)
		defer c.free_binary(bad)
		testing.expect(t, !accepted)
	}
	fields[0].oid = c.INT4
	_, mixed := c.encode_array(c.TEXT_ARRAY, c.TEXT, dims, fields)
	testing.expect(t, !mixed)
	empty, ok := c.encode_array(c.TEXT_ARRAY, c.TEXT, nil, nil)
	defer c.free_binary(empty)
	zero, parsed := c.decode_array(empty.data)
	testing.expect(t, ok && parsed && zero.rank == 0 && zero.count == 0)
}
