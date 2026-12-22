package codec

import "core:encoding/hex"
import "core:encoding/json"
import "core:encoding/uuid"
import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:time"
import dt "core:time/datetime"

Decimal :: struct {text: string}

valid_decimal :: proc(s: string) -> bool {
	return s == "NaN" || s == "Infinity" || s == "-Infinity" || json.is_valid_number(s, .JSON)
}

@(private)
digits :: proc(s: string) -> (int, bool) {
	if len(s) == 0 || len(s) > 6 do return 0, false
	n := 0
	for ch in s {
		if ch < '0' || ch > '9' do return 0, false
		n = n*10 + int(ch-'0')
	}
	return n, true
}

parse_date :: proc(s: string) -> (date: Date, ok: bool) {
	if len(s) != 10 || s[4] != '-' || s[7] != '-' do return
	y := digits(s[:4]) or_return
	m := digits(s[5:7]) or_return
	d := digits(s[8:]) or_return
	if y == 0 do return
	err: dt.Error
	date, err = dt.components_to_date(y, m, d)
	return date, err == nil
}

// PostgreSQL ISO text may omit fractional seconds and offset minutes.
parse_timestamp :: proc(s: string, zoned: bool) -> (stamp: Timestamp, offset: int, ok: bool) {
	if len(s) < 19 || s[10] != ' ' || s[13] != ':' || s[16] != ':' do return
	date := parse_date(s[:10]) or_return
	hour := digits(s[11:13]) or_return
	minute := digits(s[14:16]) or_return
	second := digits(s[17:19]) or_return
	tail := s[19:]
	nanos := 0
	if len(tail) > 0 && tail[0] == '.' {
		n := 1
		for n < len(tail) && tail[n] >= '0' && tail[n] <= '9' do n += 1
		fraction := digits(tail[1:n]) or_return
		nanos = fraction
		for _ in n..<10 do nanos *= 10
		tail = tail[n:]
	}
	clock, err := dt.components_to_time(hour, minute, second, nanos)
	if err != nil do return
	stamp = {date = date, time = clock}
	if !zoned do return stamp, 0, tail == ""
	if len(tail) != 3 && len(tail) != 6 && len(tail) != 9 do return
	if tail[0] != '+' && tail[0] != '-' do return
	h := digits(tail[1:3]) or_return
	if h > 15 do return
	offset = h*3600
	for i := 3; i < len(tail); i += 3 {
		v := digits(tail[i+1:i+3]) or_return
		if tail[i] != ':' || v >= 60 do return
		offset += v*(60 if i == 3 else 1)
	}
	if tail[0] == '-' do offset = -offset
	return stamp, offset, true
}

@(private)
write_stamp :: proc(buf: []byte, stamp: Timestamp) -> (string, bool) {
	if stamp.year < 1 || stamp.year > 9999 || stamp.tz != nil || dt.validate_datetime(stamp) != nil do return "", false
	if stamp.nano%1000 != 0 do return "", false
	return fmt.bprintf(buf, "%04d-%02d-%02d %02d:%02d:%02d.%06d",
		stamp.year, stamp.month, stamp.day, stamp.hour, stamp.minute, stamp.second, stamp.nano/1000), true
}

// A nil Param denotes SQL NULL. Byte slices use PostgreSQL's hex bytea format.
Param :: union {
	string, bool, int, i16, i32, i64, u32, f32, f64, []byte,
	UUID, Date, Timestamp, Timestamp_TZ, Decimal, JSON, Binary, []i64, Text_Array,
}

// Append an unframed text value. The caller handles NULL and binary values.
append_text :: proc(b: ^[dynamic]byte, value: Param) -> bool {
	buf: [128]byte
	text: string
	switch v in value {
	case nil, Binary:
		return false
	case string:
		if strings.index_byte(v, 0) >= 0 do return false
		text = v
	case []byte:
		if len(v) > 32*1024*1024 do return false
		encoded := hex.encode(v)
		defer delete(encoded)
		append(b, 92, 'x')
		append(b, ..encoded)
		return true
	case UUID:
		text = uuid.to_string_buffer(v, buf[:])
	case Date:
		raw := fmt.bprintf(buf[:], "%04d-%02d-%02d", v.year, v.month, v.day)
		if _, ok := parse_date(raw); !ok do return false
		text = raw
	case Timestamp:
		raw, ok := write_stamp(buf[:], v)
		if !ok do return false
		text = raw
	case Timestamp_TZ:
		dt, valid := time.time_to_datetime(v)
		if !valid do return false
		raw, ok := write_stamp(buf[:], dt)
		if !ok do return false
		buf[len(raw)] = 'Z'
		text = string(buf[:len(raw)+1])
	case Decimal:
		if !valid_decimal(v.text) do return false
		text = v.text
	case JSON:
		text = v.text
		if !json.is_valid(transmute([]byte)text, .JSON) do return false
	case []i64:
		a: strings.Builder
		defer strings.builder_destroy(&a)
		strings.write_byte(&a, '{')
		for n, i in v {
			if i != 0 do strings.write_byte(&a, ',')
			strings.write_string(&a, strconv.write_int(buf[:], n, 10))
		}
		strings.write_byte(&a, '}')
		return append_text(b, strings.to_string(a))
	case Text_Array:
		a: strings.Builder
		defer strings.builder_destroy(&a)
		strings.write_byte(&a, '{')
		for cell, i in v {
			if i != 0 do strings.write_byte(&a, ',')
			if cell.is_null {
				strings.write_string(&a, "NULL")
				continue
			}
			strings.write_byte(&a, '"')
			for j in 0..<len(cell.text) {
				ch := cell.text[j]
				if ch == 92 || ch == '"' do strings.write_byte(&a, 92)
				strings.write_byte(&a, ch)
			}
			strings.write_byte(&a, '"')
		}
		strings.write_byte(&a, '}')
		return append_text(b, strings.to_string(a))
	case bool:
		text = "true" if v else "false"
	case f32:
		text = strconv.write_float(buf[:], f64(v), 'g', -1, 32)
	case f64:
		text = strconv.write_float(buf[:], v, 'g', -1, 64)
	case int, i16, i32, i64, u32:
		text = fmt.bprintf(buf[:], "%v", v)
	}
	if len(text) > 64*1024*1024 do return false
	append(b, ..transmute([]byte)text)
	return true
}
