package client

import "core:encoding/json"
import "core:encoding/uuid"
import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:time"
import dt "core:time/datetime"

UUID :: uuid.Identifier
Date :: dt.Date
Timestamp :: dt.DateTime
Timestamp_TZ :: time.Time
Decimal :: struct {text: string}
JSON :: struct {text: string}
Text_Array :: []Cell

@(private)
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

@(private)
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
@(private)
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

@(private)
convert_special :: proc(result: ^Result, dst: any, s: string) -> Error {
	switch dst.id {
	case UUID:
		id, err := uuid.read(s)
		if err != nil do return Failure.Conversion
		(^UUID)(dst.data)^ = id
	case Date:
		date, ok := parse_date(s)
		if !ok do return Failure.Conversion
		(^Date)(dst.data)^ = date
	case Timestamp, Timestamp_TZ:
		stamp, offset, ok := parse_timestamp(s, dst.id == Timestamp_TZ)
		if !ok do return Failure.Conversion
		if dst.id == Timestamp {
			(^Timestamp)(dst.data)^ = stamp
		} else {
			t, valid := time.datetime_to_time(stamp)
			if !valid do return Failure.Conversion
			ns := i128(time.time_to_unix_nano(t)) - i128(offset)*1000000000
			if ns < i128(min(i64)) || ns > i128(max(i64)) do return Failure.Conversion
			(^Timestamp_TZ)(dst.data)^ = time.unix(0, i64(ns))
		}
	case Decimal:
		if !valid_decimal(s) do return Failure.Conversion
		(^Decimal)(dst.data)^ = Decimal{s}
	case JSON:
		if !json.is_valid(transmute([]byte)s, .JSON) do return Failure.Conversion
		(^JSON)(dst.data)^ = JSON{s}
	case []i64, Text_Array:
		return parse_array(result, dst, s)
	case:
		return Failure.Conversion
	}
	return nil
}

// Parse one-dimensional, default-bound arrays. Keep escaped text in one
// owned buffer. An unquoted NULL is distinct from the quoted string "NULL".
@(private)
parse_array :: proc(result: ^Result, dst: any, s: string) -> Error {
	if len(s) < 2 || s[0] != '{' || s[len(s)-1] != '}' do return Failure.Conversion
	context.allocator = result.allocator
	end := len(s)-1
	values: [dynamic]Cell
	defer delete(values)
	buf := make([]byte, len(s))
	append(&result.decoded, buf)
	for i := 1; i < end; {
		quoted := s[i] == '"'
		if quoted do i += 1
		start, pos := i, i
		for i < end {
			if quoted && s[i] == '"' || !quoted && s[i] == ',' do break
			if s[i] == 92 {
				i += 1
				if i >= end do return Failure.Conversion
			} else if !quoted && (s[i] == '{' || s[i] == '}' || s[i] == '"') {
				return Failure.Conversion
			}
			buf[pos] = s[i]
			pos += 1
			i += 1
		}
		if quoted {
			if i == end do return Failure.Conversion
			i += 1
		} else if start == pos {
			return Failure.Conversion
		}
		text := string(buf[start:pos])
		append(&values, Cell{text, !quoted && text == "NULL"})
		if i == end do break
		if s[i] != ',' || i+1 == end do return Failure.Conversion
		i += 1
	}
	if dst.id == Text_Array {
		out := make([]Cell, len(values))
		copy(out, values[:])
		append(&result.arrays, out)
		(^Text_Array)(dst.data)^ = out
	} else {
		out := make([]i64, len(values))
		append(&result.integers, out)
		for v, i in values {
			used: int
			n, ok := strconv.parse_i64(v.text, 10, &used)
			if v.is_null || !ok || used != len(v.text) || strings.contains(v.text, "_") do return Failure.Conversion
			out[i] = n
		}
		(^[]i64)(dst.data)^ = out
	}
	return nil
}
