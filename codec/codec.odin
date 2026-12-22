package codec

import p "../protocol"
import "core:encoding/uuid"
import "core:time"
import dt "core:time/datetime"

UUID :: uuid.Identifier
Date :: dt.Date
Timestamp :: dt.DateTime
Timestamp_TZ :: time.Time
JSON :: struct {text: string}
JSONB :: struct {text: string}
Cell :: struct {text: string, is_null: bool}
Text_Array :: []Cell
Value :: union {
	bool, i16, i32, i64, u32, f32, f64, string, []byte, UUID, Date, Timestamp, Timestamp_TZ,
	Time_Of_Day, Time_TZ, Interval, Decimal, []i64, Text_Array, JSON, JSONB,
}
Binary :: struct {oid: u32, data: []byte, is_null: bool}

BOOL :: u32(16)
BYTEA :: u32(17)
INT8 :: u32(20)
INT2 :: u32(21)
INT4 :: u32(23)
TEXT :: u32(25)
OID :: u32(26)
JSON_OID :: u32(114)
FLOAT4 :: u32(700)
FLOAT8 :: u32(701)
INT4_ARRAY :: u32(1007)
TEXT_ARRAY :: u32(1009)
INT8_ARRAY :: u32(1016)
DATE :: u32(1082)
TIMESTAMP :: u32(1114)
TIMESTAMPTZ :: u32(1184)
UUID_OID :: u32(2950)
JSONB_OID :: u32(3802)

@(private)
append_bytes :: proc(b: ^[dynamic]byte, data: []byte) {
	append(b, ..data)
}

// Encoded data is owned by allocator. Input data is only borrowed for the call.
encode :: proc(value: Value, allocator := context.allocator) -> (out: Binary, ok: bool) {
	context.allocator = allocator
	b: [dynamic]byte
	defer delete(b)
	#partial switch v in value {
	case bool:
		out.oid = BOOL
		p.put_integer(&b, u64(1 if v else 0), 1)
	case i16:
		out.oid = INT2
		p.put_integer(&b, u64(u16(v)), 2)
	case i32:
		out.oid = INT4
		p.put_integer(&b, u64(u32(v)), 4)
	case u32:
		out.oid = OID
		p.put32(&b, int(v))
	case i64:
		out.oid = INT8
		p.put_integer(&b, u64(v), 8)
	case f32:
		out.oid = FLOAT4
		p.put_integer(&b, u64(transmute(u32)v), 4)
	case f64:
		out.oid = FLOAT8
		p.put_integer(&b, transmute(u64)v, 8)
	case string:
		out.oid = TEXT
		append_bytes(&b, transmute([]byte)v)
	case []byte:
		out.oid = BYTEA
		append_bytes(&b, v)
	case UUID:
		out.oid = UUID_OID
		id := v
		append_bytes(&b, id[:])
	case JSON:
		out.oid = JSON_OID
		append_bytes(&b, transmute([]byte)v.text)
	case JSONB:
		out.oid = JSONB_OID
		append(&b, 1)
		append_bytes(&b, transmute([]byte)v.text)
	case Decimal:
		out.oid = NUMERIC
		if !encode_numeric(&b, v.text) do return {}, false
	case Date:
		ord, err := dt.date_to_ordinal(v)
		if err != nil do return {}, false
		days := ord - 730120
		if days <= i64(min(i32)) || days >= i64(max(i32)) do return {}, false
		out.oid = DATE
		p.put_integer(&b, u64(u32(i32(days))), 4)
	case Time_Of_Day:
		out.oid = TIME
		if !encode_time(&b, v) do return {}, false
	case Time_TZ:
		out.oid = TIMETZ
		if !valid_zone(v.offset) || !encode_time(&b, v.time) do return {}, false
		p.put32(&b, int(-v.offset))
	case Interval:
		out.oid = INTERVAL
		p.put_integer(&b, u64(v.microseconds), 8)
		p.put32(&b, int(v.days))
		p.put32(&b, int(v.months))
	case Timestamp:
		ord, err := dt.date_to_ordinal(v.date)
		if err != nil || dt.validate_datetime(v) != nil || v.tz != nil || v.nano % 1000 != 0 do return {}, false
		us := i128(ord-730120)*86400000000 + i128(v.hour)*3600000000 + i128(v.minute)*60000000 + i128(v.second)*1000000 + i128(v.nano/1000)
		if us <= i128(min(i64)) || us >= i128(max(i64)) do return {}, false
		out.oid = TIMESTAMP
		p.put_integer(&b, u64(i64(us)), 8)
	case Timestamp_TZ:
		ns := time.time_to_unix_nano(v)
		if ns % 1000 != 0 do return {}, false
		out.oid = TIMESTAMPTZ
		p.put_integer(&b, u64(ns/1000-946684800000000), 8)
	case []i64:
		out.oid = INT8_ARRAY
		if !flat_header(&b, INT8, len(v), false) do return {}, false
		for x in v {
			p.put_integer(&b, 8, 4)
			p.put_integer(&b, u64(x), 8)
		}
	case Text_Array:
		out.oid = TEXT_ARRAY
		has_null := false
		for x in v do if x.is_null do has_null = true
		if !flat_header(&b, TEXT, len(v), has_null) do return {}, false
		for x in v {
			if x.is_null {
				p.put_integer(&b, 0xffffffff, 4)
			} else {
				if len(x.text) > int(max(i32)) do return {}, false
				p.put_integer(&b, u64(len(x.text)), 4)
				append_bytes(&b, transmute([]byte)x.text)
			}
		}
	case: return {}, false
	}
	out.data = make([]byte, len(b), allocator)
	copy(out.data, b[:])
	return out, true
}

free_binary :: proc(value: Binary, allocator := context.allocator) {
	delete(value.data, allocator)
}

// Decoded strings, bytes, JSON text, and text-array elements borrow data.
// Decimal text and array containers belong to allocator. Release with free_value.
decode :: proc(oid: u32, data: []byte, allocator := context.allocator) -> (Value, bool) {
	switch oid {
	case BOOL:
		if len(data) != 1 || data[0] > 1 do return nil, false
		return bool(data[0] != 0), true
	case INT2:
		if len(data) != 2 do return nil, false
		return i16(u16(p.load_integer(data))), true
	case INT4:
		if len(data) != 4 do return nil, false
		return i32(u32(p.load_integer(data))), true
	case OID:
		if len(data) != 4 do return nil, false
		return u32(p.load_integer(data)), true
	case INT8:
		if len(data) != 8 do return nil, false
		return i64(p.load_integer(data)), true
	case FLOAT4:
		if len(data) != 4 do return nil, false
		bits := u32(p.load_integer(data))
		return transmute(f32)bits, true
	case FLOAT8:
		if len(data) != 8 do return nil, false
		bits := p.load_integer(data)
		return transmute(f64)bits, true
	case TEXT, 1043, 1042, 19:
		return string(data), true
	case BYTEA:
		return data, true
	case UUID_OID:
		if len(data) != 16 do return nil, false
		v: UUID
		copy(v[:], data)
		return v, true
	case JSON_OID:
		return JSON{string(data)}, true
	case JSONB_OID:
		if len(data) < 1 || data[0] != 1 do return nil, false
		return JSONB{string(data[1:])}, true
	case NUMERIC:
		return decode_numeric(data, allocator)
	case DATE:
		if len(data) != 4 do return nil, false
		days := i32(u32(p.load_integer(data)))
		if days == min(i32) || days == max(i32) do return nil, false
		date, err := dt.ordinal_to_date(i64(days)+730120)
		if err != nil do return nil, false
		return date, true
	case TIME, TIMETZ, INTERVAL:
		return decode_time(oid, data)
	case TIMESTAMP:
		if len(data) != 8 do return nil, false
		us := i64(p.load_integer(data))
		if us == min(i64) || us == max(i64) do return nil, false
		days := us / 86400000000
		rem := us % 86400000000
		if rem < 0 {
			days -= 1
			rem += 86400000000
		}
		date, err := dt.ordinal_to_date(days+730120)
		if err != nil do return nil, false
		clock, e := dt.components_to_time(int(rem/3600000000), int(rem/60000000%60), int(rem/1000000%60), int(rem%1000000)*1000)
		if e != nil do return nil, false
		return Timestamp{date = date, time = clock}, true
	case TIMESTAMPTZ:
		if len(data) != 8 do return nil, false
		us := i64(p.load_integer(data))
		ns := (i128(us)+946684800000000)*1000
		if ns < i128(min(i64)) || ns > i128(max(i64)) do return nil, false
		return time.unix(0, i64(ns)), true
	case INT8_ARRAY, TEXT_ARRAY:
		return decode_flat(oid, data, allocator)
	}
	return nil, false
}

free_value :: proc(value: Value, allocator := context.allocator) {
	#partial switch v in value {
	case []i64:
		delete(v, allocator)
	case Text_Array:
		delete(v, allocator)
	case Decimal:
		delete(v.text, allocator)
	case:
	}
}
