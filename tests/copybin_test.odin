package tests

import "core:testing"
import c "postgres:codec"
import cb "postgres:copybin"

@(test)
binary_copy_width :: proc(t: ^testing.T) {
	fields := make([]c.Binary, 512)
	defer delete(fields)
	for &field, i in fields {
		field.is_null = i%2 == 0
		if !field.is_null do field.data = transmute([]byte)string("value")
	}
	data: [dynamic]byte
	defer delete(data)
	cb.append_header(&data)
	testing.expect(t, cb.append_row(&data, fields))
	testing.expect(t, cb.append_row(&data, fields))
	cb.append_footer(&data)
	decoder := cb.init(columns = len(fields))
	defer cb.destroy(&decoder)
	rows := 0
	for i in 0..<len(data) {
		if !testing.expect(t, cb.feed(&decoder, data[i:i+1])) do return
		state, row := cb.next(&decoder)
		switch state {
		case .Need_More:
		case .Row:
			rows += 1
			testing.expect(t, len(row) == len(fields) && row[0].is_null && string(row[511].data) == "value")
		case .Done:
			testing.expect(t, rows == 2 && i == len(data)-1)
		case .Invalid:
			testing.expect(t, false, "fragmented row was rejected")
			return
		}
	}
	testing.expect(t, rows == 2 && !cb.feed(&decoder, data[:1]))
	wrong := cb.init(columns = 2)
	defer cb.destroy(&wrong)
	testing.expect(t, cb.feed(&wrong, data[:]))
	status, _ := cb.next(&wrong)
	testing.expect(t, status == .Invalid)
	clear(&data)
	cb.append_header(&data)
	testing.expect(t, cb.append_row(&data, fields[:2]) && cb.append_row(&data, fields[:3]))
	auto := cb.init()
	defer cb.destroy(&auto)
	testing.expect(t, cb.feed(&auto, data[:]))
	status, _ = cb.next(&auto)
	testing.expect(t, status == .Row)
	status, _ = cb.next(&auto)
	testing.expect(t, status == .Invalid)
}
