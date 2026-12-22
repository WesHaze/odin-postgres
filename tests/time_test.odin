package tests

import "core:testing"
import c "postgres:codec"

@(test)
binary_clock :: proc(t: ^testing.T) {
	for v in ([]c.Value{c.Time_Of_Day(0), c.Time_Of_Day(86400000000), c.Time_TZ{1, -57599}, c.Time_TZ{5000, 57599}, c.Interval{-40, 11, -7}, u32(4294967295)}) {
		wire, ok := c.encode(v)
		defer c.free_binary(wire)
		if !testing.expect(t, ok) do return
		val, decoded := c.decode(wire.oid, wire.data)
		defer c.free_value(val)
		again, valid := c.encode(val)
		defer c.free_binary(again)
		testing.expect(t, decoded && valid && string(again.data) == string(wire.data))
		_, partial := c.decode(wire.oid, wire.data[:len(wire.data)-1])
		testing.expect(t, !partial)
	}
	for v in ([]c.Value{c.Time_Of_Day(-1), c.Time_Of_Day(86400000001), c.Time_TZ{0, -57600}, c.Time_TZ{0, 57600}}) {
		wire, ok := c.encode(v)
		defer c.free_binary(wire)
		testing.expect(t, !ok)
	}
}
