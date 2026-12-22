package client

import "../codec"
import "core:reflect"
import "core:strconv"
import "core:strings"

// Strings and byte slices borrow the result. A Cell preserves SQL NULL.
scan :: proc(result: ^Result, index: int, out: ^$T) -> Error {
	value: T
	scan_fields(result, index, any{&value, typeid_of(T)}) or_return
	out^ = value
	return nil
}

@(private)
scan_fields :: proc(result: ^Result, index: int, base: any) -> Error {
	if index < 0 || index >= result.rows do return Failure.Row_Count
	if !reflect.is_struct(type_info_of(base.id)) do return Failure.Conversion
	fields := reflect.struct_fields_zipped(base.id)
	if len(fields) != len(result.columns) do return Failure.Conversion
	cells := row(result, index)
	for field in fields {
		found := -1
		for col, i in result.columns {
			if col.name == field.name {
				if found != -1 do return Failure.Conversion
				found = i
			}
		}
		if found < 0 do return Failure.Conversion
		dst := reflect.struct_field_value(base, field)
		col := result.columns[found]
		if col.format == .Binary && dst.id != Cell {
			convert_binary(result, dst, cells[found], col.oid) or_return
		} else {
			convert(result, dst, cells[found], col.oid) or_return
		}
	}
	return nil
}

scan_one :: proc(result: ^Result, out: ^$T) -> Error {
	if result.rows != 1 do return Failure.Row_Count
	return scan(result, 0, out)
}

@(private)
convert :: proc(result: ^Result, dst: any, cell: Cell, oid: u32) -> Error {
	if dst.id == Cell {
		(^Cell)(dst.data)^ = cell
		return nil
	}
	if cell.is_null do return Failure.Conversion
	s := cell.text
	switch dst.id {
	case string:
		(^string)(dst.data)^ = s
	case bool:
		if s != "t" && s != "f" do return Failure.Conversion
		(^bool)(dst.data)^ = s == "t"
	case int, i16, i32, i64, u32:
		used: int
		v, ok := strconv.parse_i64(s, 10, &used)
		if !ok || used != len(s) || strings.contains(s, "_") do return Failure.Conversion
		return assign_integer(dst, v)
	case f32, f64:
		v, ok := strconv.parse_f64(s)
		if !ok do return Failure.Conversion
		if dst.id == f32 {
			(^f32)(dst.data)^ = f32(v)
		} else {
			(^f64)(dst.data)^ = v
		}
	case []byte:
		if oid != codec.BYTEA && !strings.has_prefix(s, "\\x") do return Failure.Conversion
		context.allocator = result.allocator
		data, ok := codec.parse_bytea(s)
		if !ok do return Failure.Conversion
		append(&result.decoded, data)
		(^[]byte)(dst.data)^ = data
	case:
		return convert_special(result, dst, s)
	}
	return nil
}

@(private)
assign_integer :: proc(dst: any, v: i64) -> Error {
	switch dst.id {
	case u32:
		if i64(u32(v)) != v do return Failure.Conversion
		(^u32)(dst.data)^ = u32(v)
	case i16:
		if i64(i16(v)) != v do return Failure.Conversion
		(^i16)(dst.data)^ = i16(v)
	case i32:
		if i64(i32(v)) != v do return Failure.Conversion
		(^i32)(dst.data)^ = i32(v)
	case int:
		if i64(int(v)) != v do return Failure.Conversion
		(^int)(dst.data)^ = int(v)
	case i64:
		(^i64)(dst.data)^ = v
	case:
		return Failure.Conversion
	}
	return nil
}
