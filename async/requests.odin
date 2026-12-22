package async

import "core:time"
import pg "../client"

Query :: struct {
	conn: ^pg.Connection,
	sql, prepared: string,
	args: []pg.Param,
	binary: bool,
}

@(private)
run_query :: proc(r: Query) -> (pg.Result, pg.Error) {
	if r.prepared != "" {
		if r.sql != "" do return {}, pg.Failure.Invalid_Parameter
		if r.binary do return pg.query_prepared_binary(r.conn, r.prepared, ..r.args)
		return pg.query_prepared(r.conn, r.prepared, ..r.args)
	}
	if r.binary do return pg.query_binary(r.conn, r.sql, ..r.args)
	return pg.query(r.conn, r.sql, ..r.args)
}

Script :: struct {
	conn: ^pg.Connection,
	sql: string,
}

Copy_In :: struct {
	conn: ^pg.Connection,
	sql: string,
	source: pg.Copy_Source,
	data: rawptr,
}

Copy_Out :: struct {
	conn: ^pg.Connection,
	sql: string,
	sink: pg.Copy_Sink,
	data: rawptr,
}

Stream :: struct {
	conn: ^pg.Connection,
	sql: string,
	args: []pg.Param,
	visit: pg.Row_Proc,
	data: rawptr,
	binary: bool,
}

@(private)
run_stream :: proc(r: Stream) -> (int, pg.Error) {
	if r.binary do return pg.stream_binary(r.conn, r.sql, r.visit, r.data, ..r.args)
	return pg.stream(r.conn, r.sql, r.visit, r.data, ..r.args)
}

Pipeline :: struct {
	conn: ^pg.Connection,
	commands: []pg.Command,
	batch: bool,
}

Cancel :: struct {
	conn: ^pg.Connection,
	timeout: time.Duration,
}

Wait_Notification :: struct {
	conn: ^pg.Connection,
	timeout: time.Duration,
}

Request :: union {pg.Config, Query, Script, Stream, Copy_In, Copy_Out, Pipeline, Cancel, Wait_Notification}
Value :: union {^pg.Connection, pg.Result, []pg.Outcome, pg.Notification, i64}
