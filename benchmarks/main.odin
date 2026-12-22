// Linux benchmark only. No package in the client imports these bindings.
package main

import "core:c"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:time"
import pg "postgres:client"

foreign import pq "system:pq"

foreign pq {
	PQlibVersion :: proc() -> c.int ---
	PQconnectdb :: proc(conninfo: cstring) -> rawptr ---
	PQstatus :: proc(conn: rawptr) -> c.int ---
	PQfinish :: proc(conn: rawptr) ---
	PQexecParams :: proc(conn: rawptr, sql: cstring, n: c.int, types: rawptr, values: ^cstring,
		lengths, formats: rawptr, result_format: c.int) -> rawptr ---
	PQresultStatus :: proc(res: rawptr) -> c.int ---
	PQntuples :: proc(res: rawptr) -> c.int ---
	PQnfields :: proc(res: rawptr) -> c.int ---
	PQgetvalue :: proc(res: rawptr, row, col: c.int) -> cstring ---
	PQgetlength :: proc(res: rawptr, row, col: c.int) -> c.int ---
	PQgetisnull :: proc(res: rawptr, row, col: c.int) -> c.int ---
	PQclear :: proc(res: rawptr) ---
}

Driver :: enum {Native, Libpq}
Case :: enum {Connect, Ping, Lookup, Reset, Small, Large, Payload, Write}
Session :: struct {
	config: pg.Config,
	native: ^pg.Connection,
	pool:   ^pg.Pool,
	pq:     rawptr,
}

Sample :: struct {
	ns:   i64,
	hash: u64,
}

open_pq :: proc() -> rawptr {
	c := PQconnectdb("host=127.0.0.1 dbname=postgres user=postgres sslmode=disable gssencmode=disable")
	ensure(c != nil && PQstatus(c) == 0, "libpq connection failed")
	return c
}

open_native :: proc(cfg: pg.Config) -> ^pg.Connection {
	c, err := pg.connect(cfg)
	ensure(err == nil, "native connection failed")
	return c
}

// All selected expressions are non-null. Hash lengths and bytes, including
// the padding on bpchar fields, to require equivalent consumption.
consume :: proc(h: u64, value: string) -> u64 {
	v := h ~ u64(len(value))
	for i in 0..<len(value) do v = (v ~ u64(value[i])) * 1099511628211
	return v
}

query :: proc(s: ^Session, d: Driver, sql: cstring, rows, cols: int, arg: cstring = nil,
              pooled := false) -> u64 {
	hash: u64 = 14695981039346656037
	if d == .Libpq {
		param := arg
		res := PQexecParams(s.pq, sql, 1 if arg != nil else 0, nil, &param, nil, nil, 0)
		ensure(res != nil, "libpq execution failed")
		defer PQclear(res)
		ensure(PQresultStatus(res) == (2 if cols > 0 else 1), "libpq status")
		ensure(int(PQntuples(res)) == rows && int(PQnfields(res)) == cols, "libpq shape")
		for i in 0..<rows {
			for j in 0..<cols {
				r, k := c.int(i), c.int(j)
				ensure(PQgetisnull(res, r, k) == 0, "libpq unexpected NULL")
				data := ([^]byte)(PQgetvalue(res, r, k))
				hash = consume(hash, string(data[:int(PQgetlength(res, r, k))]))
			}
		}
	} else {
		res: pg.Result
		err: pg.Error
		if pooled {
			res, err = pg.query(s.pool, string(sql), string(arg))
		} else if arg != nil {
			res, err = pg.query(s.native, string(sql), string(arg))
		} else {
			res, err = pg.query(s.native, string(sql))
		}
		ensure(err == nil, "native execution failed")
		defer pg.destroy(&res)
		ensure(res.rows == rows && len(res.columns) == cols, "native shape")
		for cell in res.cells {
			ensure(!cell.is_null, "native unexpected NULL")
			hash = consume(hash, cell.text)
		}
	}
	return hash
}

measure :: proc(s: ^Session, d: Driver, scenario: Case, arg: cstring) -> Sample {
	LOOKUP :: "SELECT aid, bid, abalance FROM pgbench_accounts WHERE aid = $1"
	h: u64
	start := time.tick_now()
	switch scenario {
	case .Connect:
		if d == .Native {
			pg.disconnect(open_native(s.config))
		} else {
			PQfinish(open_pq())
		}
	case .Ping:
		h = query(s, d, "SELECT 1", 1, 1)
	case .Lookup:
		h = query(s, d, LOOKUP, 1, 3, arg)
	case .Reset:
		h = query(s, d, LOOKUP, 1, 3, arg, true)
		if d == .Libpq do _ = query(s, d, "DISCARD ALL", 0, 0)
	case .Small:
		h = query(s, d, "SELECT aid, bid, abalance FROM pgbench_accounts WHERE aid >= $1 ORDER BY aid LIMIT 100", 100, 3, arg)
	case .Large:
		h = query(s, d, "SELECT aid, bid, abalance FROM pgbench_accounts WHERE aid >= $1 ORDER BY aid LIMIT 1000", 1000, 3, arg)
	case .Payload:
		h = query(s, d, "SELECT repeat('abcdefgh',8192)", 1, 1)
	case .Write:
		_ = query(s, d, "BEGIN", 0, 0)
		h = query(s, d, "UPDATE pgbench_accounts SET abalance = abalance + 1 WHERE aid = $1 RETURNING aid, abalance", 1, 2, arg)
		_ = query(s, d, "ROLLBACK", 0, 0)
	}
	return {i64(time.tick_since(start)), h}
}

main :: proc() {
	s: Session
	s.config = {
		host            = "127.0.0.1",
		user            = "postgres",
		password        = os.get_env("PGPASSWORD", context.allocator),
		disable_tls     = true,
		min_connections = 1,
		max_connections = 1,
	}
	defer delete(s.config.password)
	s.native = open_native(s.config)
	defer pg.disconnect(s.native)
	s.pq = open_pq()
	defer PQfinish(s.pq)
	pool, err := pg.pool_create(s.config)
	ensure(err == nil, "pool creation failed")
	s.pool = pool
	defer pg.pool_destroy(pool)
	fmt.printfln("libpq %d", PQlibVersion())
	labels := [8]string{"Connect + close", "SELECT 1", "Indexed lookup", "Lookup + reset",
		"100 rows", "1000 rows", "64 KiB text", "Update + rollback"}
	for scenario in Case {
		n := 200
		if scenario == .Connect do n = 20
		if scenario == .Large do n = 50
		samples := make([]Sample, n)
		defer delete(samples)
		for round in -1..<6 {
			for turn in 0..<2 {
				driver := Driver((round+2+turn)%2)
				for i in 0..<n {
					buf: [32]byte
					id := 1 + ((round+2)*7919 + i*3571)%99000
					text := strconv.write_int(buf[:31], i64(id), 10)
					samples[i] = measure(&s, driver, scenario, cstring(raw_data(text)))
				}
				if round < 0 do continue
				for sample in samples {
					fmt.printfln("%s,%d,%s,%d,%d", labels[int(scenario)], round,
						"odin" if driver == .Native else "libpq", sample.ns, sample.hash)
				}
			}
		}
	}
}
