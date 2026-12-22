// Non-blocking submission and polling for the synchronous PostgreSQL client.
// Each operation uses a worker. It never changes the socket's blocking mode.
package async

import "core:mem"
import "core:thread"
import "core:time"
import pg "../client"

Operation :: struct {
	worker: ^thread.Thread,
	request: Request,
	value: Value,
	err: pg.Error,
	allocator: mem.Allocator,
}

// Request data is borrowed until finish. In particular, keep the connection
// exclusively leased, and the allocator thread-safe and alive through cleanup.
start :: proc(request: Request, allocator := context.allocator) -> (^Operation, pg.Error) {
	if request == nil do return nil, pg.Failure.Invalid_Parameter
	context.allocator = allocator
	op := new(Operation)
	op.request, op.allocator = request, allocator
	op.worker = thread.create_and_start_with_data(op, work)
	if op.worker == nil {
		free(op)
		return nil, pg.Failure.IO
	}
	return op, nil
}

poll :: proc(op: ^Operation) -> bool {
	return op != nil && thread.is_done(op.worker)
}

// Join exactly once. Ownership of any connection, result, outcomes or
// notification transfers to the caller, with the usual pg cleanup routine.
finish :: proc(op: ^Operation) -> (Value, pg.Error) {
	if op == nil do return nil, pg.Failure.State
	thread.join(op.worker)
	thread.destroy(op.worker)
	defer free(op, op.allocator)
	if op.err != nil do return nil, op.err
	return op.value, nil
}

@(private)
work :: proc(data: rawptr) {
	op := (^Operation)(data)
	context.allocator = op.allocator
	switch r in op.request {
	case pg.Config:
		c, err := pg.connect(r)
		op.value, op.err = c, err
	case Query:
		v, err := run_query(r)
		op.value, op.err = v, err
	case Script:
		v, err := pg.simple(r.conn, r.sql)
		op.value, op.err = v, err
	case Copy_In:
		n, err := pg.copy_in(r.conn, r.sql, r.source, r.data)
		op.value, op.err = n, err
	case Copy_Out:
		n, err := pg.copy_out(r.conn, r.sql, r.sink, r.data)
		op.value, op.err = n, err
	case Stream:
		n, err := run_stream(r)
		op.value, op.err = i64(n), err
	case Pipeline:
		if r.batch {
			v, err := pg.batch(r.conn, r.commands)
			op.value, op.err = v, err
		} else {
			v, err := pg.pipeline(r.conn, r.commands)
			op.value, op.err = v, err
		}
	case Wait_Notification:
		n, err := pg.wait_notification(r.conn, r.timeout)
		op.value, op.err = n, err
	case Cancel:
		timeout := r.timeout if r.timeout != 0 else 5*time.Second
		op.err = pg.cancel(r.conn, timeout)
	case nil:
		op.err = pg.Failure.Invalid_Parameter
	}
}
