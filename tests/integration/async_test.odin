package tests

import "core:crypto/cert_store"
import "core:testing"
import "core:time"
import ops "postgres:async"
import pg "postgres:client"

// A later submission must wake the poller even with the first session asleep.
@(test)
shared_async_loop :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.statement_cache_capacity = 2
	cfg.query_timeout = 6*time.Second
	dial, submitted := ops.start(cfg)
	if !testing.expect(t, submitted == nil) do return
	opened, connected := ops.finish(dial)
	if !testing.expect(t, connected == nil) do return
	slow := opened.(^pg.Connection)
	defer pg.disconnect(slow)
	fast, err := pg.connect(cfg)
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(fast)
	id, identified := pg.query(slow, "SELECT pg_backend_pid()")
	defer pg.destroy(&id)
	if !testing.expect(t, identified == nil) do return
	query, started := ops.start(ops.Query{conn = slow, sql = "SELECT pg_sleep(4)"})
	if !testing.expect(t, started == nil) do return
	wait_for_sleep(t, fast, id.cells[0].text)
	for _ in 0..<4 {
		op, queued := ops.start(ops.Query{conn = fast, sql = "SELECT $1::int", args = []pg.Param{i32(7)}})
		if !testing.expect(t, queued == nil) do break
		v, failure := ops.finish(op)
		if !testing.expect(t, failure == nil) do break
		res := v.(pg.Result)
		testing.expect(t, res.rows == 1 && res.cells[0].text == "7")
		pg.destroy(&res)
	}
	testing.expect(t, !ops.poll(query) && len(fast.statements) == 2)
	cancel, accepted := ops.start(ops.Cancel{conn = slow})
	if testing.expect(t, accepted == nil) {
		_, sent := ops.finish(cancel)
		testing.expect(t, sent == nil)
	}
	reply, cancelled := ops.finish(query)
	if r, ok := reply.(pg.Result); ok {
		tmp := r
		pg.destroy(&tmp)
	}
	expect_state(t, cancelled, "57014")
	testing.expect(t, pg.transaction_status(slow) == .Idle)
}

@(test)
async_operations :: proc(t: ^testing.T) {
	roots: cert_store.Store
	cfg := config(t, &roots)
	defer cert_store.destroy(&roots)
	cfg.query_timeout = 5*time.Second
	dial, err := ops.start(cfg)
	if !testing.expect(t, err == nil) do return
	value, connected := ops.finish(dial)
	c, ok := value.(^pg.Connection)
	if !testing.expect(t, connected == nil && ok) do return
	defer pg.disconnect(c)
	observer, opened := pg.connect(cfg)
	if !testing.expect(t, opened == nil) do return
	defer pg.disconnect(observer)
	id, id_err := pg.query(c, "SELECT pg_backend_pid()")
	defer pg.destroy(&id)
	if !testing.expect(t, id_err == nil) do return
	query, submitted := ops.start(ops.Query{conn = c, sql = "SELECT pg_sleep(3)"})
	if !testing.expect(t, submitted == nil) do return
	wait_for_sleep(t, observer, id.cells[0].text)
	testing.expect(t, !ops.poll(query) && pg.transaction_status(c) == .Active)
	cancel, cancel_err := ops.start(ops.Cancel{conn = c})
	testing.expect(t, cancel_err == nil)
	_, sent := ops.finish(cancel)
	testing.expect(t, sent == nil)
	_, cancelled := ops.finish(query)
	expect_state(t, cancelled, "57014")
	testing.expect(t, pg.transaction_status(c) == .Idle)
	cmds := []pg.Command{{sql = "SELECT 'after'"}, {sql = "SELECT 1/0"}}
	pipe, submission := ops.start(ops.Pipeline{conn = c, commands = cmds})
	if !testing.expect(t, submission == nil) do return
	for !ops.poll(pipe) do time.sleep(time.Millisecond)
	out, finished := ops.finish(pipe)
	items, typed := out.([]pg.Outcome)
	defer pg.destroy_outcomes(items)
	if !testing.expect(t, finished == nil && typed && len(items) == 2) do return
	testing.expect(t, items[0].result.cells[0].text == "after")
	expect_state(t, items[1].err, "22012")
}

// An SQLSTATE belongs to its pipeline command. The exchange itself succeeds.
@(test)
pipeline_cancellation :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.query_timeout = 8*time.Second
	c, err := pg.connect(cfg)
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(c)
	observer, opened := pg.connect(cfg)
	if !testing.expect(t, opened == nil) do return
	defer pg.disconnect(observer)
	id, id_err := pg.query(c, "SELECT pg_backend_pid()")
	defer pg.destroy(&id)
	if !testing.expect(t, id_err == nil) do return
	cmds := []pg.Command{
		{sql = "SELECT pg_sleep(5)"},
		{sql = "SELECT 2", sync_after = true},
		{sql = "SELECT 3"},
	}
	pipe, submission := ops.start(ops.Pipeline{conn = c, commands = cmds})
	if !testing.expect(t, submission == nil) do return
	wait_for_sleep(t, observer, id.cells[0].text)
	sent := pg.cancel(c)
	out, finished := ops.finish(pipe)
	items, typed := out.([]pg.Outcome)
	defer pg.destroy_outcomes(items)
	if !testing.expect(t, sent == nil && finished == nil && typed && len(items) == 3) do return
	expect_state(t, items[0].err, "57014")
	testing.expect(t, items[1].err == pg.Error(pg.Failure.Pipeline_Aborted))
	testing.expect(t, items[2].err == nil && items[2].result.cells[0].text == "3")
	_, next := pg.exec(c, "SELECT 4")
	testing.expect(t, next == nil && !c.broken)
}

@(test)
notification_worker :: proc(t: ^testing.T) {
	cfg := config(t)
	listener, err := pg.connect(cfg)
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(listener)
	sender, opened := pg.connect(cfg)
	if !testing.expect(t, opened == nil) do return
	defer pg.disconnect(sender)
	channel := "wait_worker"
	if !testing.expect(t, pg.listen(listener, channel) == nil) do return
	idle, submitted := ops.start(ops.Wait_Notification{conn = listener, timeout = 25*time.Millisecond})
	if !testing.expect(t, submitted == nil) do return
	_, timeout := ops.finish(idle)
	testing.expect(t, timeout == pg.Error(pg.Failure.Timeout) && pg.transaction_status(listener) == .Idle)
	waiter, accepted := ops.start(ops.Wait_Notification{conn = listener, timeout = 3*time.Second})
	if !testing.expect(t, accepted == nil) do return
	sent := pg.notify(sender, channel, "ready")
	out, received := ops.finish(waiter)
	event, typed := out.(pg.Notification)
	defer pg.destroy_notification(&event)
	testing.expect(t, sent == nil && received == nil && typed)
	testing.expect(t, event.channel == channel && event.payload == "ready" && event.pid == pg.backend_pid(sender))
}

// Observe transferred results and callback data only after finish.
@(test)
worker_transfers :: proc(t: ^testing.T) {
	conn, err := pg.connect(config(t))
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(conn)
	run_worker :: proc(request: ops.Request) -> (out: ops.Value, err: pg.Error) {
		op := ops.start(request) or_return
		return ops.finish(op)
	}
	count_is :: proc(v: ops.Value, expected: i64) -> bool {
		n, ok := v.(i64)
		return ok && n == expected
	}
	script, setup := run_worker(ops.Script{conn, "CREATE TEMP TABLE transfer_rows (id int); SELECT 1"})
	items, typed := script.([]pg.Outcome)
	defer pg.destroy_outcomes(items)
	if !testing.expect(t, setup == nil && typed && len(items) == 2 && items[0].err == nil && items[1].err == nil) do return
	f := Copy_Fixture{chunks = []string{"1\n2\n", "3\n"}}
	defer delete(f.output)
	loaded, input := run_worker(ops.Copy_In{conn, "COPY transfer_rows FROM STDIN", provide_chunk, &f})
	if !testing.expect(t, input == nil && count_is(loaded, 3)) do return
	request := ops.Copy_Out{conn, "COPY (SELECT id FROM transfer_rows ORDER BY id) TO STDOUT", collect_chunk, &f}
	saved, output := run_worker(request)
	testing.expect(t, output == nil && count_is(saved, 3) && string(f.output[:]) == "1\n2\n3\n")
	f.fail = true
	_, stopped := run_worker(request)
	testing.expect(t, stopped == pg.Error(pg.Failure.Conversion) && pg.transaction_status(conn) == .Idle)
	counter := Counter{limit = 2}
	rows, streamed := run_worker(ops.Stream{
		conn = conn, sql = "SELECT id, NULL FROM transfer_rows ORDER BY id",
		visit = visit, data = &counter,
	})
	testing.expect(t, streamed == nil && count_is(rows, 2) && counter.count == 2 && !counter.bad)
	if !testing.expect(t, pg.prepare(conn, "lookup", "SELECT id FROM transfer_rows WHERE id = $1") == nil) do return
	found, selected := run_worker(ops.Query{conn = conn, prepared = "lookup", args = []pg.Param{i32(3)}, binary = true})
	result, valid := found.(pg.Result)
	defer pg.destroy(&result)
	record: struct {id: int}
	testing.expect(t, selected == nil && valid && pg.scan_one(&result, &record) == nil && record.id == 3)
}
