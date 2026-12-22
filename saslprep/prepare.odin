// RFC 4013 SASLprep with Unicode 3.2 tables, for PostgreSQL SCRAM passwords.
package saslprep

import "core:strings"
import "core:unicode/utf8"

@(private) Range :: struct {lo, hi: rune, flags: u8}
@(private) Class :: struct {code: rune, value: u8}
@(private) Decomposition :: struct {code: rune, offset, length: int}
@(private) Composition :: struct {first, second, result: rune}

@(private)
property :: proc(r: rune) -> u8 {
	lo, hi := 0, len(properties)
	for lo < hi {
		m := (lo+hi)/2
		if r < properties[m].lo do hi = m
		else if r > properties[m].hi do lo = m+1
		else do return properties[m].flags
	}
	return 0
}

@(private)
combining_class :: proc(r: rune) -> u8 {
	lo, hi := 0, len(classes)
	for lo < hi {
		m := (lo+hi)/2
		if r < classes[m].code do hi = m
		else if r > classes[m].code do lo = m+1
		else do return classes[m].value
	}
	return 0
}

// Insert after the last starter in canonical combining-class order.
@(private)
ordered_append :: proc(out: ^[dynamic]rune, r: rune) {
	append(out, r)
	cl := combining_class(r)
	if cl == 0 do return
	i := len(out^)-1
	for i > 0 {
		prev := combining_class(out^[i-1])
		if prev == 0 || prev <= cl do break
		out^[i], out^[i-1] = out^[i-1], out^[i]
		i -= 1
	}
}

@(private)
decompose :: proc(out: ^[dynamic]rune, r: rune) {
	if r >= 0xAC00 && r <= 0xD7A3 {
		s := r-0xAC00
		ordered_append(out, 0x1100+s/588)
		ordered_append(out, 0x1161+(s%588)/28)
		if t := s%28; t != 0 do ordered_append(out, 0x11A7+t)
		return
	}
	lo, hi := 0, len(decompositions)
	for lo < hi {
		m := (lo+hi)/2
		d := decompositions[m]
		if r < d.code do hi = m
		else if r > d.code do lo = m+1
		else {
			for x in decomposition_data[d.offset:d.offset+d.length] do ordered_append(out, x)
			return
		}
	}
	ordered_append(out, r)
}

@(private)
combine :: proc(a, b: rune) -> rune {
	if a >= 0x1100 && a < 0x1113 && b >= 0x1161 && b < 0x1176 {
		return 0xAC00+(a-0x1100)*588+(b-0x1161)*28
	}
	if a >= 0xAC00 && a <= 0xD7A3 && (a-0xAC00)%28 == 0 && b > 0x11A7 && b < 0x11C3 {
		return a+b-0x11A7
	}
	lo, hi := 0, len(compositions)
	for lo < hi {
		m := (lo+hi)/2
		c := compositions[m]
		if a < c.first || a == c.first && b < c.second do hi = m
		else if a > c.first || a == c.first && b > c.second do lo = m+1
		else do return c.result
	}
	return 0
}

// Returns an allocator-owned copy on success, or an empty string and false.
// A false result means PostgreSQL SCRAM should use the original password.
prepare :: proc(input: string, allocator := context.allocator) -> (string, bool) {
	context.allocator = allocator
	chars: [dynamic]rune
	defer delete(chars)
	for i := 0; i < len(input); {
		r, width := utf8.decode_rune(input[i:])
		if width == 0 || r == utf8.RUNE_ERROR && width == 1 do return "", false
		i += width
		flags := property(r)
		if flags & 1 != 0 do return "", false
		if flags & 2 != 0 do r = ' '
		else if flags & 4 != 0 do continue
		decompose(&chars, r)
	}
	if len(chars) == 0 do return "", false
	// Canonical composition; a starter may compose through lower-class marks.
	out: [dynamic]rune
	defer delete(out)
	append(&out, chars[0])
	starter := 0
	last_class := u8(0)
	for r in chars[1:] {
		cl := combining_class(r)
		combined := combine(out[starter], r)
		if combined != 0 && (last_class < cl || last_class == 0) {
			out[starter] = combined
		} else {
			if cl == 0 do starter = len(out)
			append(&out, r)
			last_class = cl
		}
	}
	right, left := false, false
	for r in out {
		flags := property(r)
		if flags & 8 != 0 do return "", false
		right = right || flags & 16 != 0
		left = left || flags & 32 != 0
	}
	if right && (left || property(out[0]) & 16 == 0 || property(out[len(out)-1]) & 16 == 0) do return "", false
	builder: strings.Builder
	strings.builder_init(&builder, allocator)
	for r in out {
		buf, n := utf8.encode_rune(r)
		strings.write_string(&builder, string(buf[:n]))
	}
	return strings.to_string(builder), true
}
