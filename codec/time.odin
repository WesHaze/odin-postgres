package codec

import p "../protocol"

TIME :: u32(1083)
TIMETZ :: u32(1266)
INTERVAL :: u32(1186)

// Microseconds since midnight, inclusive of PostgreSQL's 24:00:00.
Time_Of_Day :: distinct i64

// Use seconds east of UTC in the public API, like parse_timestamp. PostgreSQL
// stores seconds west of UTC on the wire, so flip the sign at the boundary.
Time_TZ :: struct {
	time: Time_Of_Day,
	offset: i32,
}

// Preserve calendar components separately. A month has no fixed duration.
Interval :: struct {
	microseconds: i64,
	days, months: i32,
}

@(private)
valid_time :: proc(t: Time_Of_Day) -> bool {
	return t >= 0 && t <= 86400000000
}

@(private)
valid_zone :: proc(offset: i32) -> bool {
	return offset > -16*3600 && offset < 16*3600
}

@(private)
encode_time :: proc(b: ^p.Buffer, t: Time_Of_Day) -> bool {
	if !valid_time(t) do return false
	p.put_integer(b, u64(t), 8)
	return true
}

@(private)
decode_time :: proc(oid: u32, data: []byte) -> (Value, bool) {
	switch oid {
	case TIME, TIMETZ:
		if len(data) != (8 if oid == TIME else 12) do return nil, false
		t := Time_Of_Day(p.load_integer(data[:8]))
		if !valid_time(t) do return nil, false
		if oid == TIME do return t, true
		zone := i32(u32(p.load_integer(data[8:])))
		if !valid_zone(zone) do return nil, false
		return Time_TZ{t, -zone}, true
	case INTERVAL:
		if len(data) != 16 do return nil, false
		return Interval{
			microseconds = i64(p.load_integer(data[:8])),
			days = i32(u32(p.load_integer(data[8:12]))),
			months = i32(u32(p.load_integer(data[12:]))),
		}, true
	}
	return nil, false
}
