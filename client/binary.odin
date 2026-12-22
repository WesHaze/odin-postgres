package client

import "core:mem"
import "core:reflect"
import "../codec"

Binary :: codec.Binary
Binary_Array :: codec.Binary_Array
JSONB :: codec.JSONB

query_binary :: proc(target: Executor, sql: string, args: ..Param) -> (result: Result, err: Error) {
	c := borrow(target) or_return
	defer return_lease(target, c)
	return run(c, sql, args, true, binary = true)
}

@(private)
has_binary :: proc(args: []Param) -> bool {
	for arg in args {
		if _, ok := arg.(Binary); ok do return true
	}
	return false
}

@(private)
convert_binary :: proc(result: ^Result, dst: any, cell: Cell, oid: u32) -> Error {
	data := transmute([]byte)cell.text
	if dst.id == Binary {
		(^Binary)(dst.data)^ = {oid, data, cell.is_null}
		return nil
	}
	if cell.is_null do return Failure.Conversion
	if dst.id == Binary_Array {
		array, ok := codec.decode_array(data)
		if !ok do return Failure.Conversion
		(^Binary_Array)(dst.data)^ = array
		return nil
	}
	context.allocator = result.allocator
	value, ok := codec.decode(oid, data)
	if !ok do return Failure.Conversion
	#partial switch v in value {
	case []i64: append(&result.integers, v)
	case Text_Array: append(&result.arrays, v)
	case Decimal: append(&result.decoded, transmute([]byte)v.text)
	case JSONB:
		if dst.id == JSON {
			(^JSON)(dst.data)^ = {v.text}
			return nil
		}
	}
	// Odin stores the active variant at offset zero. Copy only an exact type.
	if reflect.union_variant_typeid(value) == dst.id {
		mem.copy(dst.data, &value, type_info_of(dst.id).size)
		return nil
	}
	#partial switch v in value {
	case i16: return assign_integer(dst, i64(v))
	case i32: return assign_integer(dst, i64(v))
	case u32: return assign_integer(dst, i64(v))
	case i64: return assign_integer(dst, v)
	}
	return Failure.Conversion
}
