package tests

import "core:crypto/cert_store"
import "core:testing"
import "core:time"
import pg "postgres:client"

capture_notice :: proc(d: ^pg.Server_Error, data: rawptr) {
	(^pg.Server_Error)(data)^ = d^
}

@(test)
server_events :: proc(t: ^testing.T) {
	notice: pg.Server_Error
	cfg := config(t)
	cfg.notice, cfg.notice_data = capture_notice, &notice
	cfg.application_name = "events-example"
	c, err := pg.connect(cfg)
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(c)
	name, ok := pg.parameter(c, "application_name")
	testing.expect(t, ok && name == "events-example")
	_, changed := pg.exec(c, "SET application_name TO 'changed'")
	name, ok = pg.parameter(c, "application_name")
	testing.expect(t, changed == nil && ok && name == "changed")
	_, warned := pg.exec(c, "DO $$ BEGIN RAISE WARNING 'check' USING DETAIL = 'more', HINT = 'try'; END $$")
	testing.expect(t, warned == nil && pg.error_field(&notice.severity) == "WARNING")
	testing.expect(t, pg.error_field(&notice.detail) == "more" && pg.error_field(&notice.hint) == "try")
	_, bad := pg.query(c, "SELECT unknown_column")
	server, reported := bad.(pg.Server_Error)
	testing.expect(t, reported && server.position == 8 && pg.error_field(&server.severity) == "ERROR")
	_, create := pg.exec(c, "CREATE TEMP TABLE fields (id int4, name varchar(12))")
	if !testing.expect(t, create == nil) do return
	result, fields := pg.query(c, "SELECT name, id, 42 AS literal FROM fields")
	defer pg.destroy(&result)
	if !testing.expect(t, fields == nil && len(result.columns) == 3) do return
	a, b, d := result.columns[0], result.columns[1], result.columns[2]
	testing.expect(t, a.table_oid != 0 && a.table_oid == b.table_oid && a.attribute == 2 && b.attribute == 1)
	testing.expect(t, a.modifier == 16 && a.size == -1 && b.size == 4 && b.format == .Text && d.table_oid == 0)
}

@(test)
async_notifications :: proc(t: ^testing.T) {
	roots: cert_store.Store
	cfg := config(t, &roots)
	defer cert_store.destroy(&roots)
	listener, err := pg.connect(cfg)
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(listener)
	sender, open_err := pg.connect(cfg)
	if !testing.expect(t, open_err == nil) do return
	defer pg.disconnect(sender)
	channel := "odd\"; channel"
	if !testing.expect(t, pg.listen(listener, channel) == nil) do return
	_, idle := pg.wait_notification(listener, 40*time.Millisecond)
	if !testing.expect(t, idle == pg.Error(pg.Failure.Timeout) && !listener.broken) do return
	if !testing.expect(t, pg.notify(sender, channel, "a'b") == nil) do return
	n, delivered := pg.wait_notification(listener, 2*time.Second)
	defer pg.destroy_notification(&n)
	testing.expect(t, delivered == nil && n.channel == channel && n.payload == "a'b" && n.pid != 0)
	if !testing.expect(t, pg.notify(listener, channel, "queued") == nil) do return
	queued, found := pg.next_notification(listener)
	defer pg.destroy_notification(&queued)
	testing.expect(t, found && queued.payload == "queued" && queued.pid == pg.backend_pid(listener) && n.pid == pg.backend_pid(sender))
	testing.expect(t, pg.unlisten(listener, channel) == nil)
}
