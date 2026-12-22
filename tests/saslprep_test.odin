package tests

import "core:testing"
import sp "postgres:saslprep"

// RFC 4013 section 3 examples and Unicode 3.2 normalization edge cases.
@(test)
saslprep_examples :: proc(t: ^testing.T) {
	examples := [][2]string {
		{"I\u00ADX", "IX"},
		{"user", "user"},
		{"USER", "USER"},
		{"\u00AA", "a"},
		{"\u2168", "IX"},
		{"a\u00A0b", "a b"},
		{"\u212B", "Å"},
		{"A\u030A", "Å"},
		{"A\u030A\u0301", "\u01FA"},
		{"A\u0315\u0300", "À\u0315"},
		{"\uFB03", "ffi"},
		{"\u1100\u1161\u11A8", "각"},
		{"a\u0340", "à"},
		{"\u0627\u0031\u0628", "\u0627\u0031\u0628"},
	}
	for ex in examples {
		result, ok := sp.prepare(ex[0])
		testing.expectf(t, ok && result == ex[1], "prepare %q: %q, ok=%v", ex[0], result, ok)
		if ok do delete(result)
	}
}

@(test)
saslprep_rejections :: proc(t: ^testing.T) {
	for value in ([]string{"", "\u00AD", "a\u0007", "\u0221", "\u03F9", "\u1D2C", "\uFB1D", "\u0627a\u0628", "\u0627\u0031", "\xff", "\x00"}) {
		result, ok := sp.prepare(value)
		testing.expectf(t, !ok && result == "", "unexpected acceptance of %q", value)
		if ok do delete(result)
	}
}

// PostgreSQL src/test/modules/test_saslprep/sql/test_saslprep.sql checks
// every ASCII byte as well as prohibited and pre-normalization cases.
@(test)
saslprep_ascii :: proc(t: ^testing.T) {
	for i in 0..<128 {
		b := [1]byte{byte(i)}
		result, ok := sp.prepare(string(b[:]))
		expected := i >= 32 && i < 127
		testing.expectf(t, ok == expected, "ASCII %d: ok=%v", i, ok)
		if ok {
			testing.expect(t, result == string(b[:]))
			delete(result)
		}
	}
}
