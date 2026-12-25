// Submission progresses independently of poll. Each operation has one owner.
package async

import "base:runtime"
import "core:mem"
import "core:sync"
import "core:thread"
import "core:time"
import pg "../client"

Operation :: struct {
	request: Request,
	value: Value,
	err: pg.Error,
	allocator: mem.Allocator,
	pending: ^pg.Pending,
	next: ^Operation,
	mutex: sync.Mutex,
	changed: sync.Cond,
	done: bool,
}

// Request data is borrowed until finish. Keep the connection exclusively
// leased, and the allocator thread-safe and alive through cleanup.
start :: proc(request: Request, allocator := context.allocator) -> (^Operation, pg.Error) {
	if request == nil do return nil, pg.Failure.Invalid_Parameter
	op := new(Operation, allocator)
	op.request, op.allocator = request, allocator
	// The scheduler can outlive the submitting thread and its allocator.
	context.allocator = runtime.heap_allocator()
	if !submit(op) {
		free(op, allocator)
		return nil, pg.Failure.IO
	}
	return op, nil
}

poll :: proc(op: ^Operation) -> bool {
	if op == nil do return false
	sync.mutex_lock(&op.mutex)
	defer sync.mutex_unlock(&op.mutex)
	return op.done
}

@(private)
publish :: proc(op: ^Operation) {
	sync.mutex_lock(&op.mutex)
	op.done = true
	sync.cond_signal(&op.changed)
	sync.mutex_unlock(&op.mutex)
	// The owner can free op immediately after unlock.
}

finish :: proc(op: ^Operation) -> (Value, pg.Error) {
	if op == nil do return nil, pg.Failure.State
	sync.mutex_lock(&op.mutex)
	for !op.done do sync.cond_wait(&op.changed, &op.mutex)
	sync.mutex_unlock(&op.mutex)
	defer free(op, op.allocator)
	if op.err != nil do return nil, op.err
	return op.value, nil
}

// Blocking adapters and application callbacks must not hold up the loop.
// Reuse idle workers. Allow independent progress even when all other
// workers are waiting for notifications or a cancellation.
@(private)
Worker :: struct {
	next: ^Worker,
	changed: sync.Cond,
	job: ^Operation,
}

@(private)
workers: struct {
	mutex: sync.Mutex,
	idle: ^Worker,
}

@(private)
dispatch :: proc(op: ^Operation) {
	sync.mutex_lock(&workers.mutex)
	if w := workers.idle; w != nil {
		workers.idle, w.job = w.next, op
		sync.cond_signal(&w.changed)
		sync.mutex_unlock(&workers.mutex)
		return
	}
	sync.mutex_unlock(&workers.mutex)
	if thread.create_and_start_with_data(op, worker, self_cleanup = true) == nil {
		op.err = pg.Failure.IO
		publish(op)
	}
}

@(private)
worker :: proc(data: rawptr) {
	w := Worker{job = (^Operation)(data)}
	for {
		work(w.job)
		free_all(context.temp_allocator)
		publish(w.job)
		sync.mutex_lock(&workers.mutex)
		w.job, w.next = nil, workers.idle
		workers.idle = &w
		sync.cond_wait_with_timeout(&w.changed, &workers.mutex, time.Second)
		if w.job == nil {
			link := &workers.idle
			for link^ != &w do link = &link^.next
			link^ = w.next
			sync.mutex_unlock(&workers.mutex)
			return
		}
		sync.mutex_unlock(&workers.mutex)
	}
}

@(private)
work :: proc(op: ^Operation) {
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
