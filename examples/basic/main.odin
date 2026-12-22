package main

import "core:fmt"
import ci "postgres:conninfo"
import pg "postgres:client"

main :: proc() {
	options, parse_err := ci.load()
	if parse_err != .None {
		fmt.eprintln("Invalid connection settings", parse_err)
		return
	}
	defer ci.destroy(options)
	cfg := pg.config_from_options(options)
	cfg.max_connections = 8
	pool, err := pg.pool_create(cfg)
	if err != nil {
		fmt.eprintln(err)
		return
	}
	defer pg.pool_destroy(pool)

	result, query_err := pg.query(pool, "SELECT $1::bigint AS id, current_database() AS name", i64(42))
	if query_err != nil {
		fmt.eprintln(query_err)
		return
	}
	defer pg.destroy(&result)

	Record :: struct {
		id:   i64,
		name: string,
	}
	record: Record
	if scan_err := pg.scan_one(&result, &record); scan_err != nil {
		fmt.eprintln(scan_err)
		return
	}
	fmt.println(record.id, record.name)
}
