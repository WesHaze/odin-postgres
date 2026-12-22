// Transaction-bound PostgreSQL large object descriptors.
package largeobject

import "../codec"
import pg "../client"

READ :: 0x00040000
WRITE :: 0x00020000
MAX_IO :: 16*1024*1024

Whence :: enum i32 {Start = 0, Current = 1, End = 2}

// A descriptor is valid only in the transaction in which it was opened.
// Do not copy it or use it after commit, rollback, or transaction reuse.
Object :: struct {
	tx: ^pg.Transaction,
	pool: ^pg.Pool,
	lease_id: u64,
	fd: i32,
	opened: bool,
}

@(private)
scalar :: proc(tx: ^pg.Transaction, sql: string, args: ..pg.Param) -> (i64, pg.Error) {
	if tx == nil do return 0, pg.Failure.State
	result, err := pg.query(tx, sql, ..args)
	if err != nil do return 0, err
	defer pg.destroy(&result)
	value: struct {value: i64}
	if e := pg.scan_one(&result, &value); e != nil do return 0, e
	return value.value, nil
}

// oid=0 asks PostgreSQL to assign an OID.
create :: proc(tx: ^pg.Transaction, oid: u32 = 0) -> (u32, pg.Error) {
	value, err := scalar(tx, "SELECT pg_catalog.lo_create($1::oid) AS value", i64(oid))
	if err != nil do return 0, err
	if value <= 0 || value > i64(max(u32)) do return 0, pg.Failure.Conversion
	return u32(value), nil
}

open :: proc(tx: ^pg.Transaction, oid: u32, mode: i32) -> (Object, pg.Error) {
	if oid == 0 || mode == 0 || mode & ~i32(READ|WRITE) != 0 do return {}, pg.Failure.Invalid_Parameter
	value, err := scalar(tx, "SELECT pg_catalog.lo_open($1::oid, $2::int4) AS value", i64(oid), mode)
	if err != nil do return {}, err
	if value < 0 || value > i64(max(i32)) do return {}, pg.Failure.Conversion
	return {tx = tx, pool = tx.pool, lease_id = tx.conn.lease_id, fd = i32(value), opened = true}, nil
}

@(private)
valid :: proc(obj: ^Object) -> bool {
	return obj != nil && obj.opened && obj.tx != nil && obj.tx.pool == obj.pool &&
	       obj.tx.conn != nil && obj.tx.conn.lease_id == obj.lease_id
}

close :: proc(obj: ^Object) -> pg.Error {
	if !valid(obj) do return pg.Failure.State
	value, err := scalar(obj.tx, "SELECT pg_catalog.lo_close($1::int4) AS value", obj.fd)
	if err != nil do return err
	obj.opened = false
	if value != 0 do return pg.Failure.Conversion
	return nil
}

unlink :: proc(tx: ^pg.Transaction, oid: u32) -> pg.Error {
	if oid == 0 do return pg.Failure.Invalid_Parameter
	value, err := scalar(tx, "SELECT pg_catalog.lo_unlink($1::oid) AS value", i64(oid))
	if err != nil do return err
	if value != 1 do return pg.Failure.Conversion
	return nil
}

// Read into a caller-owned buffer. The returned length may be zero at EOF.
read :: proc(obj: ^Object, dst: []byte) -> (int, pg.Error) {
	if !valid(obj) do return 0, pg.Failure.State
	if len(dst) > MAX_IO do return 0, pg.Failure.Invalid_Parameter
	result, err := pg.query_binary(obj.tx, "SELECT pg_catalog.loread($1::int4, $2::int4) AS value", obj.fd, i32(len(dst)))
	if err != nil do return 0, err
	defer pg.destroy(&result)
	value: struct {value: []byte}
	if e := pg.scan_one(&result, &value); e != nil do return 0, e
	if len(value.value) > len(dst) do return 0, pg.Failure.Conversion
	return copy(dst, value.value), nil
}

write :: proc(obj: ^Object, data: []byte) -> (int, pg.Error) {
	if !valid(obj) do return 0, pg.Failure.State
	if len(data) > MAX_IO do return 0, pg.Failure.Invalid_Parameter
	value, err := scalar(obj.tx, "SELECT pg_catalog.lowrite($1::int4, $2::bytea) AS value", obj.fd, pg.Binary{oid = codec.BYTEA, data = data})
	if err != nil do return 0, err
	if value < 0 || value > i64(len(data)) do return 0, pg.Failure.Conversion
	return int(value), nil
}

seek :: proc(obj: ^Object, offset: i64, whence: Whence) -> (i64, pg.Error) {
	if !valid(obj) do return 0, pg.Failure.State
	if whence != .Start && whence != .Current && whence != .End do return 0, pg.Failure.Invalid_Parameter
	return scalar(obj.tx, "SELECT pg_catalog.lo_lseek64($1::int4, $2::int8, $3::int4) AS value", obj.fd, offset, i32(whence))
}

tell :: proc(obj: ^Object) -> (i64, pg.Error) {
	if !valid(obj) do return 0, pg.Failure.State
	return scalar(obj.tx, "SELECT pg_catalog.lo_tell64($1::int4) AS value", obj.fd)
}

truncate :: proc(obj: ^Object, length: i64) -> pg.Error {
	if !valid(obj) do return pg.Failure.State
	if length < 0 do return pg.Failure.Invalid_Parameter
	value, err := scalar(obj.tx, "SELECT pg_catalog.lo_truncate64($1::int4, $2::int8) AS value", obj.fd, length)
	if err != nil do return err
	if value != 0 do return pg.Failure.Conversion
	return nil
}
