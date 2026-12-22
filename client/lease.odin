package client

// Operations that finish in one exchange can run on a session, an existing
// transaction or a temporary lease. Session-scoped APIs require a connection.
Executor :: union {^Connection, ^Transaction, ^Pool}

@(private)
borrow :: proc(target: Executor) -> (^Connection, Error) {
	switch v in target {
	case ^Connection:
		if v == nil || v.broken do return nil, Failure.State
		return v, nil
	case ^Transaction:
		if v == nil || v.conn == nil || v.conn.status == 'I' || v.conn.broken do return nil, Failure.State
		return v.conn, nil
	case ^Pool:
		if v == nil do return nil, Failure.State
		return acquire(v)
	case nil:
	}
	return nil, Failure.State
}

@(private)
return_lease :: proc(target: Executor, c: ^Connection) {
	if pool, pooled := target.(^Pool); pooled do release(pool, c)
}
