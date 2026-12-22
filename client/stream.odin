package client

// Cell text and column metadata are borrowed for the callback. Returning
// false stops delivery. The driver drains to ReadyForQuery and reports errors.
Row_Proc :: #type proc(columns: []Column, cells: []Cell, data: rawptr) -> bool

@(private)
Stream :: struct {
	visit: Row_Proc,
	data: rawptr,
	delivered: int,
}

stream_connection :: proc(c: ^Connection, sql: string, visit: Row_Proc, data: rawptr, args: ..Param) -> (int, Error) {
	if visit == nil do return 0, Failure.Invalid_Parameter
	stream := Stream{visit = visit, data = data}
	res, err := run(c, sql, args, true, &stream)
	defer destroy(&res)
	return stream.delivered, err
}

stream_pool :: proc(pool: ^Pool, sql: string, visit: Row_Proc, data: rawptr, args: ..Param) -> (count: int, err: Error) {
	c := acquire(pool) or_return
	defer release(pool, c)
	return stream_connection(c, sql, visit, data, ..args)
}

stream_transaction :: proc(tx: ^Transaction, sql: string, visit: Row_Proc, data: rawptr, args: ..Param) -> (int, Error) {
	if tx.conn == nil || tx.conn.status == 'I' do return 0, Failure.State
	return stream_connection(tx.conn, sql, visit, data, ..args)
}

stream :: proc{stream_connection, stream_pool, stream_transaction}
