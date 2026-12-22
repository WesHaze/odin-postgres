package tests

import "core:testing"
import pg "postgres:client"
import lo "postgres:largeobject"

@(test)
large_object_round_trip :: proc(t: ^testing.T) {
	cfg := config(t)
	pool, pool_err := pg.pool_create(cfg)
	if !testing.expectf(t, pool_err == nil, "pool: %v", pool_err) do return
	defer pg.pool_destroy(pool)
	tx, begin_err := pg.begin(pool)
	if !testing.expectf(t, begin_err == nil, "begin: %v", begin_err) do return
	defer pg.rollback(&tx)
	oid, create_err := lo.create(&tx)
	if !testing.expectf(t, create_err == nil && oid != 0, "create: %v", create_err) do return
	obj, open_err := lo.open(&tx, oid, lo.READ|lo.WRITE)
	if !testing.expectf(t, open_err == nil, "open: %v", open_err) do return
	payload := []byte{0, 1, 127, 128, 255, 0, 42}
	written, write_err := lo.write(&obj, payload)
	if !testing.expectf(t, write_err == nil && written == len(payload), "write: %v", write_err) do return
	pos, tell_err := lo.tell(&obj)
	testing.expect(t, tell_err == nil && pos == i64(len(payload)))
	seek_err: pg.Error
	pos, seek_err = lo.seek(&obj, 0, .Start)
	testing.expect(t, seek_err == nil && pos == 0)
	buffer: [16]byte
	n, read_err := lo.read(&obj, buffer[:])
	testing.expect(t, read_err == nil && n == len(payload) && string(buffer[:n]) == string(payload))
	n, read_err = lo.read(&obj, buffer[:])
	testing.expect(t, read_err == nil && n == 0)
	// Sparse seek verifies that offsets and results do not truncate to int32.
	big := i64(1)<<31 + 17
	pos, seek_err = lo.seek(&obj, big, .Start)
	testing.expect(t, seek_err == nil && pos == big)
	pos, tell_err = lo.tell(&obj)
	testing.expect(t, tell_err == nil && pos == big)
	written, write_err = lo.write(&obj, payload[:1])
	testing.expect(t, write_err == nil && written == 1)
	testing.expect(t, lo.truncate(&obj, 3) == nil)
	pos, seek_err = lo.seek(&obj, 0, .End)
	testing.expect(t, seek_err == nil && pos == 3)
	testing.expect(t, lo.close(&obj) == nil)
	_, closed_err := lo.tell(&obj)
	testing.expect(t, closed_err == pg.Error(pg.Failure.State))
	obj, open_err = lo.open(&tx, oid, lo.READ)
	if !testing.expect(t, open_err == nil) do return
	n, read_err = lo.read(&obj, buffer[:])
	testing.expect(t, read_err == nil && n == 3 && string(buffer[:n]) == string(payload[:3]))
	testing.expect(t, lo.close(&obj) == nil)
	stale, reopen := lo.open(&tx, oid, lo.READ)
	if !testing.expect(t, reopen == nil) do return
	testing.expect(t, pg.commit(&tx) == nil)
	tx, begin_err = pg.begin(pool)
	if !testing.expect(t, begin_err == nil) do return
	_, outdated := lo.tell(&stale)
	testing.expect(t, outdated == pg.Error(pg.Failure.State))
	testing.expect(t, lo.unlink(&tx, oid) == nil)
	testing.expect(t, pg.commit(&tx) == nil)
}
