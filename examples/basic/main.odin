package main

import "core:fmt"
import "core:os"
import pg "postgres:client"

main :: proc() {
	cfg := pg.Config{
		host     = os.get_env("PGHOST", context.temp_allocator),
		user     = os.get_env("PGUSER", context.temp_allocator),
		password = os.get_env("PGPASSWORD", context.temp_allocator),
		database = os.get_env("PGDATABASE", context.temp_allocator),
	}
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
