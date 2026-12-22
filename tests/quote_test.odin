package tests

import "core:testing"
import "postgres:quote"

@(test)
sql_quoting :: proc(t: ^testing.T) {
	for example in ([][3]string{
		{"", "\"\"", "''"},
		{"a\"b", "\"a\"\"b\"", "'a\"b'"},
		{"two.words", "\"two.words\"", "'two.words'"},
		{"it's λ", "\"it's λ\"", "'it''s λ'"},
		{"a\\b'c", "\"a\\b'c\"", " E'a\\\\b''c'"},
	}) {
		name, named := quote.identifier(example[0])
		defer delete(name)
		value, quoted := quote.literal(example[0])
		defer delete(value)
		testing.expect(t, named && name == example[1] && quoted && value == example[2])
	}
	for invalid in ([]string{"a\x00b", "\xff", "\xE2\x82"}) {
		name, named := quote.identifier(invalid)
		value, quoted := quote.literal(invalid)
		defer delete(name)
		defer delete(value)
		testing.expect(t, !named && !quoted)
	}
}
