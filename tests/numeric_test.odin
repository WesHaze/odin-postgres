package tests

import "core:testing"
import c "postgres:codec"

// numeric.c stores a weight per group of four decimal digits and an
// independent scale. Trailing zeroes and negative exponents exercise both.
@(test)
binary_decimal :: proc(t: ^testing.T) {
	examples := [][2]string{
		{"0", "0"}, {"-0.00", "0.00"}, {"0.01", "0.01"},
		{"0.00123", "0.00123"}, {"-17.009900", "-17.009900"},
		{"1e+5", "100000"}, {"1e-8", "0.00000001"}, {"1.000e2", "100.0"},
		{"-123456789012345678901234.567800", "-123456789012345678901234.567800"},
		{"Infinity", "Infinity"}, {"-Infinity", "-Infinity"}, {"NaN", "NaN"},
	}
	for pair in examples {
		wire, ok := c.encode(c.Decimal{pair[0]})
		defer c.free_binary(wire)
		if !testing.expectf(t, ok && wire.oid == c.NUMERIC, "encode %s", pair[0]) do return
		if pair[0] == "Infinity" do testing.expect(t, string(wire.data) == "\x00\x00\x00\x00\xd0\x00\x00\x20")
		value, decoded := c.decode(c.NUMERIC, wire.data)
		defer c.free_value(value)
		decimal, typed := value.(c.Decimal)
		testing.expectf(t, decoded && typed && decimal.text == pair[1], "%s produced %s", pair[0], decimal.text)
		for n in 0..<len(wire.data) {
			bad, accepted := c.decode(c.NUMERIC, wire.data[:n])
			if accepted do c.free_value(bad)
			testing.expect(t, !accepted)
		}
	}
	for text in ([]string{"", "-", "1.2.3", "1e", "1e131072", "1e-16384", "1e99999999999999999999"}) {
		bad, ok := c.encode(c.Decimal{text})
		if ok do c.free_binary(bad)
		testing.expectf(t, !ok, "accepted %q", text)
	}
	for data in ([][]byte{
		{0,1, 0,0, 0,0, 0,0, 0x27,0x10},
		{0,0, 0,0, 0x40,1, 0,0},
		{0,0, 0,0, 0,0, 0x40,0},
	}) {
		bad, accepted := c.decode(c.NUMERIC, data)
		if accepted do c.free_value(bad)
		testing.expect(t, !accepted)
	}
}
