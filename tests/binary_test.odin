package tests

import "core:testing"
import "core:mem"
import "core:time"
import c "postgres:codec"
import cb "postgres:copybin"

@(test)
binary_scalars :: proc(t: ^testing.T) {
	values := []c.Value{bool(true), i16(-32768), i32(-1234567), i64(-9223372036854775807), f32(1.25), f64(-4.5), string("héllo"), []byte{0, 1, 255}, c.UUID{0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15}, c.Date{2000, 1, 1}, c.Timestamp{date = {2000, 1, 1}}, c.JSON{"{}"}, c.JSONB{"[]"}}
	for v in values {
		encoded, ok := c.encode(v)
		testing.expect(t, ok)
		defer c.free_binary(encoded)
		decoded, valid := c.decode(encoded.oid, encoded.data)
		testing.expect(t, valid)
		defer c.free_value(decoded)
		encoded2, ok2 := c.encode(decoded)
		testing.expect(t, ok2 && encoded.oid == encoded2.oid && string(encoded.data) == string(encoded2.data))
		c.free_binary(encoded2)
	}
	encoded, ok := c.encode(i32(-2))
	defer c.free_binary(encoded)
	testing.expect(t, ok && string(encoded.data) == "\xff\xff\xff\xfe")
	bad := []byte{2}
	_, valid := c.decode(c.BOOL, bad)
	testing.expect(t, !valid)
	_, valid = c.decode(c.INT8, bad)
	testing.expect(t, !valid)
	_, valid = c.decode(c.JSONB_OID, bad)
	testing.expect(t, !valid)
}

@(test)
binary_arrays :: proc(t: ^testing.T) {
	ints := []i64{-9, 0, 42}
	texts := c.Text_Array{{text = "a"}, {is_null = true}, {text = ""}, {text = "NULL"}}
	for input in ([]c.Value{ints, texts, []i64{}, c.Text_Array{}}) {
		encoded, ok := c.encode(input)
		testing.expect(t, ok)
		decoded, valid := c.decode(encoded.oid, encoded.data)
		testing.expect(t, valid)
		encoded2, ok2 := c.encode(decoded)
		testing.expect(t, ok2 && string(encoded.data) == string(encoded2.data))
		c.free_binary(encoded2)
		c.free_value(decoded)
		for n in 0..<len(encoded.data) {
			partial, good := c.decode(encoded.oid, encoded.data[:n])
			if good do c.free_value(partial)
			testing.expect(t, !good)
		}
		c.free_binary(encoded)
	}
}

@(test)
binary_copy_chunks :: proc(t: ^testing.T) {
	data: [dynamic]byte
	defer delete(data)
	cb.append_header(&data)
	fields := []c.Binary{{data = []byte{0, 1}}, {is_null = true}, {data = []byte{}}}
	testing.expect(t, cb.append_row(&data, fields))
	cb.append_footer(&data)
	for split in 0..=len(data) {
		decoder := cb.init()
		testing.expect(t, cb.feed(&decoder, data[:split]))
		status, row := cb.next(&decoder)
		rows := 0
		if status == .Row {
			testing.expect(t, len(row) == 3 && string(row[0].data) == "\x00\x01" && row[1].is_null && !row[2].is_null)
			rows += 1
			status, _ = cb.next(&decoder)
		}
		if status != .Done {
			testing.expect(t, status == .Need_More && cb.feed(&decoder, data[split:]))
			status, row = cb.next(&decoder)
			if status == .Row {
				testing.expect(t, len(row) == 3 && row[1].is_null)
				rows += 1
				status, _ = cb.next(&decoder)
			}
		}
		testing.expect(t, rows == 1 && status == .Done)
		cb.destroy(&decoder)
	}
	decoder := cb.init()
	defer cb.destroy(&decoder)
	invalid := []byte{0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0}
	testing.expect(t, cb.feed(&decoder, invalid))
	status, _ := cb.next(&decoder)
	testing.expect(t, status == .Invalid)
	// A declared extension or field over the decoder limit is rejected
	// immediately, without waiting for or allocating the claimed payload.
	oversized: [dynamic]byte
	defer delete(oversized)
	cb.append_header(&oversized)
	oversized[15] = 127
	decoder2 := cb.init()
	testing.expect(t, cb.feed(&decoder2, oversized[:]))
	status, _ = cb.next(&decoder2)
	testing.expect(t, status == .Invalid)
	cb.destroy(&decoder2)
	oversized[15] = 0
	append(&oversized, 0, 1, 127, 255, 255, 255)
	decoder3 := cb.init()
	testing.expect(t, cb.feed(&decoder3, oversized[:]))
	status, _ = cb.next(&decoder3)
	testing.expect(t, status == .Invalid)
	cb.destroy(&decoder3)
}


@(test)
binary_validation_allocator :: proc(t: ^testing.T) {
	storage: [8192]byte
	arena: mem.Arena
	mem.arena_init(&arena, storage[:])
	allocator := mem.arena_allocator(&arena)
	encoded, ok := c.encode(c.Text_Array{{text = "a"}, {is_null = true}}, allocator)
	testing.expect(t, ok)
	value, valid := c.decode(encoded.oid, encoded.data, allocator)
	testing.expect(t, valid)
	texts, typed := value.(c.Text_Array)
	testing.expect(t, typed && len(texts) == 2 && texts[0].text == "a" && texts[1].is_null)
	c.free_value(value, allocator)
	c.free_binary(encoded, allocator)

	_, ok = c.encode(c.Date{2023, 2, 29})
	testing.expect(t, !ok)
	_, ok = c.encode(c.Timestamp{date = {2000, 1, 1}, time = {nano = 1}})
	testing.expect(t, !ok)
	bad := []byte{0,0,0,1, 0,0,0,0, 0,0,0,20, 0,0,0,1, 0,0,0,0, 0,0,0,8, 0,0,0,0,0,0,0,1}
	_, valid = c.decode(c.INT8_ARRAY, bad)
	testing.expect(t, !valid) // Non-default lower bound.
	raw := []byte{255, 0}
	value, valid = c.decode(c.TEXT, raw)
	text, text_ok := value.(string)
	testing.expect(t, valid && text_ok && len(text) == 2 && text[0] == 255)
	// Wrong element OID, negative field length, and unsupported dimensions.
	bad[19] = 1
	bad[11] = 25
	_, valid = c.decode(c.INT8_ARRAY, bad)
	testing.expect(t, !valid)
	bad[11] = 20
	bad[20] = 255
	bad[21] = 255
	bad[22] = 255
	bad[23] = 254
	_, valid = c.decode(c.INT8_ARRAY, bad)
	testing.expect(t, !valid)
	bad[3] = 2
	_, valid = c.decode(c.INT8_ARRAY, bad)
	testing.expect(t, !valid)
}


@(test)
binary_time_boundaries :: proc(t: ^testing.T) {
	stamps := []c.Value{
		c.Date{1999, 12, 31},
		c.Timestamp{date = {1999, 12, 31}, time = {hour = 23, minute = 59, second = 59, nano = 999999000}},
		time.unix(946684799, 999999000),
	}
	for stamp in stamps {
		wire, ok := c.encode(stamp)
		if !testing.expect(t, ok) do return
		value, valid := c.decode(wire.oid, wire.data)
		testing.expect(t, valid)
		again, same := c.encode(value)
		testing.expect(t, same && string(wire.data) == string(again.data))
		c.free_binary(again)
		c.free_value(value)
		c.free_binary(wire)
	}
	infinity := []byte{127, 255, 255, 255}
	_, valid := c.decode(c.DATE, infinity)
	testing.expect(t, !valid)
}
