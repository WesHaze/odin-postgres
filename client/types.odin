package client

import "core:encoding/json"
import "core:encoding/uuid"
import "core:strconv"
import "core:strings"
import "core:time"
import "../codec"

UUID :: codec.UUID
Date :: codec.Date
Timestamp :: codec.Timestamp
Timestamp_TZ :: codec.Timestamp_TZ
Time_Of_Day :: codec.Time_Of_Day
Time_TZ :: codec.Time_TZ
Interval :: codec.Interval
Decimal :: codec.Decimal
JSON :: codec.JSON
Text_Array :: codec.Text_Array

@(private)
convert_special :: proc(result: ^Result, dst: any, s: string) -> Error {
	switch dst.id {
	case UUID:
		id, err := uuid.read(s)
		if err != nil do return Failure.Conversion
		(^UUID)(dst.data)^ = id
	case Date:
		date, ok := codec.parse_date(s)
		if !ok do return Failure.Conversion
		(^Date)(dst.data)^ = date
	case Timestamp, Timestamp_TZ:
		stamp, offset, ok := codec.parse_timestamp(s, dst.id == Timestamp_TZ)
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
		if !codec.valid_decimal(s) do return Failure.Conversion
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

@(private)
parse_array :: proc(result: ^Result, dst: any, s: string) -> Error {
	context.allocator = result.allocator
	values: [dynamic]Cell
	defer delete(values)
	buf := make([]byte, len(s))
	append(&result.decoded, buf)
	if !codec.parse_array(s, buf, &values) do return Failure.Conversion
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
