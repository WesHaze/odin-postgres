package codec

import "core:mem"
import "core:strings"
import p "../protocol"

// PostgreSQL numeric_send and numeric_recv use a signed weight and base-10000
// groups. The independent display scale preserves trailing fractional zeroes.
NUMERIC :: u32(1700)
@(private)
NUMERIC_SCALE_MAX :: 0x3fff
@(private)
NUMERIC_NEG :: 0x4000
@(private)
NUMERIC_NAN :: 0xc000
@(private)
NUMERIC_PINF :: 0xd000
@(private)
NUMERIC_NINF :: 0xf000

@(private)
numeric_header :: proc(b: ^p.Buffer, count, weight, sign, scale: int) {
	p.put16(b, count)
	p.put16(b, weight)
	p.put16(b, sign)
	p.put16(b, scale)
}

@(private)
encode_numeric :: proc(b: ^p.Buffer, s: string) -> bool {
	if !valid_decimal(s) do return false
	sign := 0
	switch s {
	case "NaN": sign = NUMERIC_NAN
	case "Infinity": sign = NUMERIC_PINF
	case "-Infinity": sign = NUMERIC_NINF
	}
	if sign != 0 {
		// numeric_send extracts the short-header dscale even for special
		// values. The infinity flag overlaps bit 5 of that field.
		numeric_header(b, 0, 0, sign, (sign & 0x1f80) >> 7)
		return true
	}

	// Extract decimal digits once. Exponents shift the point and never cause
	// expansion into a buffer of implicit zeroes.
	d := make([]byte, len(s))
	defer delete(d)
	point, count, exp := -1, 0, 0
	i := 0
	if s[0] == '-' {
		sign = NUMERIC_NEG
		i += 1
	}
	for ; i < len(s); i += 1 {
		ch := s[i]
		if ch == 'e' || ch == 'E' do break
		if ch == '.' {
			point = count
			continue
		}
		d[count] = ch-'0'
		count += 1
	}
	if point < 0 do point = count
	if i < len(s) {
		i += 1
		if i >= len(s) do return false
		negative := s[i] == '-'
		if negative || s[i] == '+' do i += 1
		for ; i < len(s); i += 1 {
			if exp > 100000000 do return false
			exp = exp*10 + int(s[i]-'0')
		}
		if negative do exp = -exp
		point += exp
	}
	scale := max(0, count-point)
	if scale > NUMERIC_SCALE_MAX do return false
	start := 0
	for start < count && d[start] == 0 do start += 1
	if start == count {
		numeric_header(b, 0, 0, 0, scale)
		return true
	}
	for d[count-1] == 0 do count -= 1
	// Pad on the left until the decimal point lies between groups.
	pad := (start-point) %% 4
	weight := (point-start+pad)/4-1
	groups := (count-start+pad+3)/4
	if weight < int(min(i16)) || weight > int(max(i16)) || groups > 65535 do return false
	numeric_header(b, groups, weight, sign, scale)
	for k in 0..<groups {
		group := 0
		for j in 0..<4 {
			index := start-pad+4*k+j
			group *= 10
			if index >= start && index < count do group += int(d[index])
		}
		p.put16(b, group)
	}
	return true
}

@(private)
decode_numeric :: proc(data: []byte, allocator: mem.Allocator) -> (Value, bool) {
	r := p.Reader{data = data}
	count := p.read16(&r)
	weight := int(i16(p.read16(&r)))
	sign := p.read16(&r)
	scale := p.read16(&r)
	if r.bad || len(r.data) != 2*count || scale > NUMERIC_SCALE_MAX do return nil, false
	special := ""
	switch sign {
	case 0, NUMERIC_NEG:
	case NUMERIC_NAN: special = "NaN"
	case NUMERIC_PINF: special = "Infinity"
	case NUMERIC_NINF: special = "-Infinity"
	case: return nil, false
	}
	if special != "" {
		if count != 0 do return nil, false
		return Decimal{strings.clone(special, allocator)}, true
	}

	// Locate the leading decimal digit and validate all groups before allocating.
	// As in numeric_recv, fractional digits hidden by the scale are truncated.
	checked := r
	leading := -scale-1
	for k in 0..<count {
		group := p.read16(&checked)
		if group > 9999 do return nil, false
		if group == 0 || leading >= -scale do continue
		leading = (weight-k)*4
		for group >= 10 {
			group /= 10
			leading += 1
		}
	}
	negative := sign == NUMERIC_NEG && leading >= -scale
	width := max(1, leading+1)
	size := int(negative)+width+int(scale > 0)+scale
	out := make([]byte, size, allocator)
	for &ch in out do ch = '0'
	if negative do out[0] = '-'
	point := int(negative)+width
	if scale > 0 do out[point] = '.'
	for k in 0..<count {
		group := p.read16(&r)
		for j in 0..<4 {
			power := (weight-k)*4+j
			if power >= -scale && power < width {
				index := point-power-int(power >= 0)
				out[index] = '0'+byte(group%10)
			}
			group /= 10
		}
	}
	return Decimal{string(out)}, true
}
