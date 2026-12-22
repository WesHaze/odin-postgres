// Compare the native driver and the libpq test adapter against one server.
package main

import "core:fmt"
import "core:os"
import pg "postgres:client"
import libpq "postgres:tests/libpq"

check :: proc(ok: bool, what: string) {
	if !ok {
		fmt.eprintfln("differential mismatch: %s", what)
		os.exit(1)
	}
}

main :: proc() {
	compare_uri("postgresql://alice:p%40ss@localhost:5432/db%20name", true)
	compare_uri("postgresql://alice@host1:5400,[::1]:5433,host3/db", true)
	compare_uri("postgresql://alice@%2Ftmp:5433/db", true)
	compare_uri("postgresql://alice@localhost/db? application_name = %20hello%20world%20 & port = 5432 ", true)
	compare_uri("postgresql://alice@localhost/db?application_name=hello world", false)
	compare_uri("postgresql://alice@localhost/my db", false)
	compare_uri("postgres://bob@localhost/db?password=x%2By", true)
	compare_uri("postgresql://alice@localhost/db?application_name=hello%20world", true)
	compare_uri("postgresql://alice@localhost/db?application_name=%00", false)
	compare_uri("postgresql://alice@localhost/db?application_name=%GG", false)
	compare_uri("postgresql://alice@localhost/db?unknown_option=x", false)
	c := libpq.PQconnectdb("host=127.0.0.1 dbname=postgres user=postgres sslmode=disable gssencmode=disable")
	check(c != nil && libpq.PQstatus(c) == 0, "libpq connect")
	defer libpq.PQfinish(c)
	cfg := pg.Config{host = "127.0.0.1", user = "postgres", password = os.get_env("PGPASSWORD", context.temp_allocator), disable_tls = true}
	native, err := pg.connect(cfg)
	check(err == nil, "Odin connect")
	defer pg.disconnect(native)
	compare_query(native, c, "SELECT 42::int4 AS answer, NULL::text AS missing, ''::text AS empty, 'λ'::text AS unicode")
	compare_query(native, c, "SELECT oid, datname FROM pg_database ORDER BY oid")
	compare_query(native, c, "SELECT 1::numeric(8,2) AS amount WHERE false")
	compare_query(native, c, "SELECT 42::int4 AS answer, NULL::text AS missing, 'λ'::text AS unicode", true)
	compare_query(native, c, "SELECT '[0:2][0:2]={{1,2,3},{4,NULL,6},{7,8,9}}'::int4[] AS grid", true)
	compare_parameter(native, c)
	compare_bytea(native, c)
	compare_copy(native, c)
	compare_copy_in(native, c)
	compare_pipeline(native, c)
	compare_prepared(native, c)
	compare_portal(native, c)
	compare_script(native, c)
	compare_events(native, c)
	compare_error(native, c, "SELECT 1/0", "22012")
	compare_error(native, c, "SELECT missing_column", "42703")
	compare_error(native, c, "DO $case$ BEGIN RAISE EXCEPTION 'failure' USING DETAIL = 'more', HINT = 'retry'; END $case$", "P0001")
	compare_quoting(c)
	compare_cancel(native, c)
	compare_service()
	compare_auth()
	compare_unix()
	fmt.printfln("differential comparisons passed (libpq %d)", libpq.PQlibVersion())
}
