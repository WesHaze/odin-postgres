// Run with a trusted PGHOST, PGUSER and PGDATABASE. This example creates
// a temporary table on one dedicated session and writes CSV to stdout.
package main

import "core:fmt"
import pg "postgres:client"
import ci "postgres:conninfo"
import "postgres:codec"

source :: proc(data: rawptr) -> ([]byte, pg.Error) {
	pending := (^string)(data)
	chunk := pending^
	pending^ = ""
	return transmute([]byte)chunk, nil
}

sink :: proc(chunk: []byte, data: rawptr) -> pg.Error {
	fmt.print(string(chunk))
	return nil
}

run :: proc(cfg: pg.Config) -> pg.Error {
	c := pg.connect(cfg) or_return
	defer pg.disconnect(c)
	_ = pg.exec(c, "CREATE TEMP TABLE examples (id bigint PRIMARY KEY, label text)") or_return

	csv := "1,one\n2,two\n"
	_ = pg.copy_in(c, "COPY examples FROM STDIN (FORMAT csv)", source, &csv) or_return
	items := pg.pipeline(c, []pg.Command{
		{sql = "UPDATE examples SET label = $1 WHERE id = $2", args = []pg.Param{"updated", i64(2)}},
		{sql = "SELECT count(*) FROM examples"},
	}) or_return
	defer pg.destroy_outcomes(items)
	for item in items {
		if item.err != nil do return item.err
	}
	fmt.println("rows", items[1].result.cells[0].text)

	key, valid := codec.encode(i64(2))
	if !valid do return pg.Failure.Invalid_Parameter
	defer codec.free_binary(key)
	res := pg.query_binary(c, "SELECT id, label FROM examples WHERE id = $1", key) or_return
	defer pg.destroy(&res)
	record: struct {id: i64, label: string}
	pg.scan_one(&res, &record) or_return
	fmt.println("lookup", record.id, record.label)
	_ = pg.copy_out(c, "COPY (SELECT * FROM examples ORDER BY id) TO STDOUT (FORMAT csv)", sink) or_return
	return nil
}

main :: proc() {
	options, err := ci.load()
	if err != .None {
		fmt.eprintln("Invalid connection settings", err)
		return
	}
	defer ci.destroy(options)
	cfg := pg.config_from_options(options)
	if failure := run(cfg); failure != nil {
		if e, ok := failure.(pg.Server_Error); ok {
			fmt.eprintln("Database error", string(e.code[:]))
		} else {
			fmt.eprintln("Client error", failure.(pg.Failure))
		}
	}
}
