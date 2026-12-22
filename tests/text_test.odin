package tests

import "core:testing"
import c "postgres:codec"

// ReadArrayToken treats a backslash escape as significant even when it
// produces whitespace or the four letters in NULL.
@(test)
text_arrays :: proc(t: ^testing.T) {
	scratch: [256]byte
	decoded: [dynamic]c.Cell
	defer delete(decoded)
	input := c.Text_Array{{text = "NULL"}, {is_null = true}, {text = "a,b"}, {text = "λ\\\""}, {text = ""}}
	raw: [dynamic]byte
	defer delete(raw)
	if !testing.expect(t, c.append_text(&raw, input)) do return
	if !testing.expect(t, c.parse_array(string(raw[:]), scratch[:], &decoded) && len(decoded) == len(input)) do return
	for elem, i in input {
		testing.expect(t, decoded[i].is_null == elem.is_null && (elem.is_null || decoded[i].text == elem.text))
	}
	clear(&decoded)
	literal :: " \t{ nUlL , \\NULL , \"null\" , a\\,b , \\ c\\  , \"  \" }\n"
	if !testing.expect(t, c.parse_array(literal, scratch[:], &decoded) && len(decoded) == 6) do return
	testing.expect(t, decoded[0].is_null && !decoded[1].is_null && !decoded[2].is_null)
	testing.expect(t, decoded[1].text == "NULL" && decoded[2].text == "null")
	testing.expect(t, decoded[3].text == "a,b" && decoded[4].text == " c " && decoded[5].text == "  ")
	testing.expect(t, !c.parse_array("{  }", nil, &decoded))
	other: [256]byte
	testing.expect(t, c.parse_array("{  }", other[:], &decoded) && len(decoded) == 6)
	for s in ([]string{"{,}", "{1, }", "{1,,2}", "{1,\\}", "{\"x\"y}", "{1,\"x}", "{{1}}", "{a\x00b}", "[0:0]={1}"}) {
		testing.expectf(t, !c.parse_array(s, other[:], &decoded) && len(decoded) == 6, "invalid array %q", s)
	}
}

@(test)
text_scalars :: proc(t: ^testing.T) {
	stamp, offset, parsed := c.parse_timestamp("2000-01-02 03:04:05.00123+05:45", true)
	testing.expect(t, parsed && stamp.nano == 1230000 && offset == 20700)
	_, seconds, valid := c.parse_timestamp("2000-01-02 03:04:05-03:30:45", true)
	testing.expect(t, valid && seconds == -12645)
	for s in ([]string{"2023-02-29 03:04:05+00", "2000-01-02 03:04:05.1234567+00", "2000-01-02 03:04:05+16", "2000-01-02 03:04:05+00:60"}) {
		_, _, ok := c.parse_timestamp(s, true)
		testing.expect(t, !ok)
	}
	testing.expect(t, c.valid_decimal("-123.45600") && c.valid_decimal("NaN") && !c.valid_decimal("3.1.4"))
}

@(test)
bytea_formats :: proc(t: ^testing.T) {
	for s in ([]string{"\\x00095c7fff41", "\\000\\011\\\\\\177\\377A"}) {
		data, ok := c.parse_bytea(s)
		defer delete(data)
		testing.expect(t, ok && string(data) == "\x00\t\\\x7f\xffA")
	}
	for s in ([]string{"", "\\x"}) {
		data, ok := c.parse_bytea(s)
		defer delete(data)
		testing.expect(t, ok && len(data) == 0)
	}
	for s in ([]string{"\\", "\\42", "\\999", "\\400", "\\0X0", "\\x0", "\\xxx", "a\x00b"}) {
		data, ok := c.parse_bytea(s)
		defer delete(data)
		testing.expect(t, !ok && data == nil)
	}
}
