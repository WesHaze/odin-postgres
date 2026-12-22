package client

Transaction :: struct {
	pool: ^Pool,
	conn: ^Connection,
}

begin :: proc(pool: ^Pool) -> (tx: Transaction, err: Error) {
	c := acquire(pool) or_return
	if _, e := exec_connection(c, "BEGIN"); e != nil {
		release(pool, c)
		return {}, e
	}
	return {pool, c}, nil
}

query_transaction :: proc(tx: ^Transaction, sql: string, args: ..Param) -> (Result, Error) {
	if tx.conn == nil || tx.conn.status == 'I' do return {}, Failure.State
	return query_connection(tx.conn, sql, ..args)
}

exec_transaction :: proc(tx: ^Transaction, sql: string, args: ..Param) -> (i64, Error) {
	if tx.conn == nil || tx.conn.status == 'I' do return 0, Failure.State
	return exec_connection(tx.conn, sql, ..args)
}

commit :: proc(tx: ^Transaction) -> Error {
	if tx.conn == nil do return Failure.State
	if tx.conn.status != 'T' {
		_ = rollback(tx)
		return Failure.State
	}
	defer tx^ = {}
	defer release(tx.pool, tx.conn)
	_, err := exec_connection(tx.conn, "COMMIT")
	return err
}

rollback :: proc(tx: ^Transaction) -> Error {
	if tx.conn == nil do return nil
	defer tx^ = {}
	defer release(tx.pool, tx.conn)
	_, err := exec_connection(tx.conn, "ROLLBACK")
	return err
}
