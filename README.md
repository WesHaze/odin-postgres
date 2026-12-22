# odin-postgres

[![CI](https://github.com/WesHaze/odin-postgres/actions/workflows/ci.yml/badge.svg)](https://github.com/WesHaze/odin-postgres/actions/workflows/ci.yml)

A synchronous PostgreSQL client for Odin with a thread-safe connection pool. It speaks wire protocol 3.0 directly using Odin's core packages. No libpq or C bindings are required.

**Preview** · Tested against PostgreSQL 15–19. See [coverage and limitations](COVERAGE.md) before deploying.

## Getting started

Use Odin nightly 2026-12-20 (0987334) or a compatible build with `core:crypto/tls`. Clone this repository and register its directory as an Odin collection.

```sh
git clone https://github.com/WesHaze/odin-postgres.git
cd odin-postgres
odin run examples/basic -collection:postgres=.
```

Set `PGHOST`, `PGUSER`, `PGPASSWORD` and optionally `PGDATABASE` in the environment for the [example](examples/basic/main.odin). Use a DNS name matching the server certificate. The library itself takes explicit configuration.

## Querying a pool

```odin
import pg "postgres:client"
import "core:fmt"
import "core:time"

User :: struct {
	id:   i64,
	name: string,
}

show_user :: proc(pool: ^pg.Pool, id: i64) -> pg.Error {
	result := pg.query(pool, "SELECT id, name FROM users WHERE id = $1", id) or_return
	defer pg.destroy(&result)

	user: User
	pg.scan_one(&result, &user) or_return
	fmt.println(user.name)
	return nil
}
```

Create one pool for the application. For example, inside a procedure returning `pg.Error` with a password supplied by the caller,

```odin
pool := pg.pool_create({
	host              = "db.example.com",
	user              = "app",
	password          = password,
	database          = "app",
	min_connections   = 2,
	max_connections   = 12,
	acquire_timeout   = 3*time.Second,
	connect_timeout   = 5*time.Second,
	query_timeout     = 12*time.Second,
	statement_timeout = 10*time.Second,
	idle_timeout      = 5*time.Minute,
	max_lifetime      = 30*time.Minute,
}) or_return
defer pg.pool_destroy(pool)
return show_user(pool, 42)
```

- `pg.query` returns an owned result. Call `pg.destroy` once. Rows survive release of the connection. `pg.row(&result, i)` returns a borrowed slice of cells.
- `pg.scan` maps a row by exact field name. Use SQL aliases to rename columns. `pg.scan_one` also requires exactly one row. Strings and decoded byte slices expire with the result.
- `pg.exec` discards returned rows and reports the affected count from the command tag. Use one statement per call. Bind values with `$1`, `$2` and so on. Use typed numeric literals when Odin needs help selecting a union variant.
- Parameters accept strings, booleans, signed integers (`int`, `i16`, `i32`, `i64`), `f32`, `f64`, `[]byte` and `pg.Param(nil)` for SQL NULL. Use `pg.Cell` for nullable output and inspect `is_null`. See the additional types below. Use strings for other PostgreSQL types.
- A server failure carries SQLSTATE in `string(e.code[:])` and the primary message in `string(e.message[:e.length])` after a successful `e, ok := err.(pg.Server_Error)` assertion. Use `pg.error_name(&e.column)` for a server-supplied identifier. The same helper accepts `schema`, `table`, `data_type` and `constraint`. It borrows up to 63 bytes from the error and returns an empty string for absent fields. Client failures use `pg.Failure`.

## Additional types

Bind typed values directly and use the same types in fields passed to `pg.scan`. Wire values use text format. Copy borrowed data before destroying the result.

| PostgreSQL | Odin | Representation |
| --- | --- | --- |
| uuid | `pg.UUID` | `core:encoding/uuid.Identifier` |
| date | `pg.Date` | `core:time/datetime.Date`, finite ISO years 0001–9999 |
| timestamp | `pg.Timestamp` | `datetime.DateTime` with no timezone |
| timestamptz | `pg.Timestamp_TZ` | `core:time.Time` converted to UTC |
| numeric | `pg.Decimal{"123.4500"}` | Exact decimal text, no arithmetic |
| json, jsonb | `pg.JSON{"[1,2]"}` | Validated JSON text, available as `.text` |
| bigint[] | `[]i64` | One-dimensional, no NULL elements |
| text[] | `pg.Text_Array` | One-dimensional `[]pg.Cell` with nullable elements |

Time parameters reject sub-microsecond precision. Use ISO DateStyle for scanning. Use text for infinite timestamps, nonstandard array bounds and nested arrays. Arrays and the text inside JSON and decimal fields borrow result storage.

## Streaming

```odin
print_name :: proc(columns: []pg.Column, cells: []pg.Cell, data: rawptr) -> bool {
	if !cells[0].is_null do fmt.println(cells[0].text)
	return true
}

list_names :: proc(pool: ^pg.Pool) -> pg.Error {
	count := pg.stream(pool, "SELECT name FROM users ORDER BY id", print_name, nil) or_return
	fmt.println(count)
	return nil
}
```

A callback receives one borrowed row at a time. Copy any data you keep. Returning false stops callback delivery and drains the remaining server response, including late errors. Use a SQL LIMIT to avoid producing unnecessary rows. A callback runs synchronously and cannot issue another query on the same connection. Rows delivered before a failure may be incomplete as a set. Check the final error before treating the operation as successful.

## Transactions

```odin
transfer :: proc(pool: ^pg.Pool, from, to, amount: i64) -> pg.Error {
	tx := pg.begin(pool) or_return
	defer pg.rollback(&tx)

	sql := "UPDATE accounts SET balance = balance + $1 WHERE id = $2"
	debit := pg.exec(&tx, sql, -amount, from) or_return
	credit := pg.exec(&tx, sql, amount, to) or_return
	if debit != 1 || credit != 1 do return pg.Failure.Row_Count
	return pg.commit(&tx)
}
```

A transaction pins a connection. Commit and rollback release it. Deferred rollback is safe after commit. Keep a single owner of each transaction, connection and result. Use `pg.acquire(pool)` with `defer pg.release(pool, c)` for session-scoped work, or `pg.connect(cfg)` and `pg.disconnect(c)` for a dedicated connection.

## Pool behavior

The default pool opens connections on demand, with a limit of 10 and a five-second wait for capacity. The default port is 5432 and the database defaults to the user name. The minimum prewarms connections and limits idle eviction. Expiration and health checks run on use. Broken connections are replaced on demand. A clean release runs `DISCARD ALL`, adding a round trip and clearing session state. An unfinished transaction causes the pool to close that connection. Inspect `pg.stats(pool)` for capacity, waits, timeouts and discards.

Config strings and the optional certificate store must outlive the pool. Use a thread-safe, long-lived allocator for shared pools. Query results use the caller's context allocator. For concurrent shutdown, call `pg.pool_close(pool)` to wake waiters, join workers, then call `pg.pool_destroy(pool)`. See [architecture and ownership](ARCHITECTURE.md).

## Deadlines and cancellation

- `connect_timeout` bounds waiting for DNS, TCP, TLS and authentication. A timed-out operating system dial may finish in a background worker that closes any late socket.
- `query_timeout` bounds the network exchange, including the time spent in callbacks. The timer interrupts socket I/O and retires the connection. It cannot interrupt application callback code. Server work may continue after a network timeout.
- `statement_timeout` asks the server to stop a long statement. Give it a shorter limit than the client deadline to receive the SQL error and keep a synchronized session.
- These three settings default to zero. Client deadlines are then disabled and the server retains its configured statement timeout. `acquire_timeout` separately covers waiting for pool capacity.

For manual cancellation, acquire a connection and run the query on it. From a second thread call `pg.cancel(c)` while that query is active. Keep the lease until both calls return. The cancel request uses the original peer and TLS policy and has a five-second default timeout. A successful send cannot confirm cancellation. Check the query for SQLSTATE 57014. The driver retires a session if the request raced a successful result. Never automatically replay a write after losing the connection.

## Statement cache

Set `statement_cache_capacity` to 1–1024 to enable a per-session LRU cache for parameterized SQL up to 64 KiB. Zero disables it. Repeated calls on one acquired connection or inside a transaction can reuse a prepared statement. Returning a connection to the pool still runs DISCARD ALL and clears the cache. Reserve statement names beginning with `odin_pg_` for the driver. If a plan becomes invalid the caller sees the error. The next explicit call reparses the statement.

## Performance

See the [Odin, libpq and pgx benchmark](benchmarks/README.md) for eight workloads, median and p95 timings, and reproduction steps. The benchmark runs in an isolated Docker container.

## Development

```sh
node scripts/test.mjs
node scripts/test.mjs 15 16 17 18 19
```

The first command checks the example and runs offline tests. The second runs the suite against disposable Docker databases. See [contributing](CONTRIBUTING.md) and [security](SECURITY.md).

| Package | Responsibility |
| --- | --- |
| [client](client) | Connections, SCRAM, SQL, mapping, transactions and pools |
| [protocol](protocol) | Big-endian message construction and bounded reads |
| [transport](transport) | TCP and verified TLS |

Protocol references include PostgreSQL's [message flow](https://www.postgresql.org/docs/current/protocol-flow.html), [message formats](https://www.postgresql.org/docs/current/protocol-message-formats.html) and [SASL authentication](https://www.postgresql.org/docs/current/sasl-authentication.html). The pool's release behavior draws on [pgxpool](https://github.com/jackc/pgx/blob/master/pgxpool/conn.go).

[MIT license](LICENSE)
