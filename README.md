# odin-postgres

[![CI](https://github.com/WesHaze/odin-postgres/actions/workflows/ci.yml/badge.svg)](https://github.com/WesHaze/odin-postgres/actions/workflows/ci.yml)

A native PostgreSQL protocol 3.0 and 3.2 client for Odin with a thread-safe pool, synchronous calls, [nonblocking sockets](async/README.md#nonblocking-sockets) and a shared async event loop. The default build uses Odin core packages and needs no libpq installation.

**Preview** · Tested against PostgreSQL 15–19. See [coverage and limitations](COVERAGE.md) and [remaining libpq work](COVERAGE.md#remaining-libpq-work).

## Getting started

Use Odin nightly 2026-12-25 (4a2547a) or a compatible build containing the [TLS 1.3 empty certificate fix](https://github.com/odin-lang/Odin/commit/eb802a366a2bf0014b366289d738df32d77818ea). Clone this repository and register its directory as an Odin collection.

```sh
git clone https://github.com/WesHaze/odin-postgres.git
cd odin-postgres
odin run examples/basic -collection:postgres=.
```

Both the [pool example](examples/basic/main.odin) and [COPY and pipeline example](examples/features/main.odin) read standard PostgreSQL settings with `ci.load()`. Set `PGHOST`, `PGUSER` and `PGDATABASE` as needed and supply a password file or `PGPASSWORD`. Use a DNS name matching the server certificate. Use explicit configuration or the connection-string helpers below.

## Connection strings and failover

```odin
import ci "postgres:conninfo"
import pg "postgres:client"

open_session :: proc() -> (conn: ^pg.Connection, err: pg.Error) {
	options, parse_err := ci.load("postgresql://db1.example.com,db2.example.com/app?target_session_attrs=read-write")
	if parse_err != .None do return nil, pg.Failure.Invalid_Config
	defer ci.destroy(options)
	return pg.connect(pg.config_from_options(options))
}
```

`ci.parse` accepts a URI or a keyword string without reading files or environment variables. `ci.parse_service` also accepts in-memory service file contents. `ci.load` applies [environment defaults, named services and password files](conninfo/README.md). Explicit options take precedence. For a pool, keep the options alive until after `pool_destroy`. A dedicated connection copies the settings it needs after startup. Supply trusted input only.

The default protocol request is 3.0. Set `max_protocol_version = .V3_2` to negotiate 3.2 with a fallback to 3.0, or `min_protocol_version = .V3_2` to require it. Read `c.protocol_version` after opening the connection.

Endpoints are tried in order. Each has its own connection timeout. `target_session_attrs` accepts `any`, `primary`, `standby`, `prefer-standby`, `read-write` and `read-only`. Authentication rejection stops failover. No submitted SQL is retried.

For same-machine connections, use loopback TCP (`host=127.0.0.1`). On POSIX, you can also use a Unix-domain socket by specifying the server socket directory and disabling TLS, for example `host=/var/run/postgresql sslmode=disable`.

Server identity verification is on by default. Use `roots` or `sslrootcert` for a private CA. PostgreSQL 17 and later can skip SSLRequest with `sslnegotiation=direct` or `Config.direct_tls`. Both TLS adapters require the server to select the PostgreSQL ALPN identifier in direct mode. Cancellation follows the same negotiation policy.

Set `require_auth=scram-sha-256` to reject a server that omits the password challenge or requests a different method. For channel binding or a client certificate, see the [optional OpenSSL 3 adapter](transport/openssl/README.md). Password and legacy MD5 challenges each require verified TLS and an explicit opt-in through `allow_password`, `allow_md5` or a positive [authentication list](conninfo/README.md#authentication-policy).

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

Bind typed values directly and use the same types in fields passed to `pg.scan`. These APIs default to text format. Copy borrowed data before destroying the result.

| PostgreSQL | Odin | Representation |
| --- | --- | --- |
| oid | `u32` | Unsigned 32-bit object identifier |
| uuid | `pg.UUID` | `core:encoding/uuid.Identifier` |
| date | `pg.Date` | `core:time/datetime.Date`, finite ISO years 0001–9999 |
| timestamp | `pg.Timestamp` | `datetime.DateTime` with no timezone |
| timestamptz | `pg.Timestamp_TZ` | `core:time.Time` converted to UTC |
| numeric | `pg.Decimal{"123.4500"}` | Exact decimal text, no arithmetic |
| json, jsonb | `pg.JSON{"[1,2]"}` | Validated JSON text, available as `.text` |
| bigint[] | `[]i64` | One-dimensional, no NULL elements |
| text[] | `pg.Text_Array` | One-dimensional `[]pg.Cell` with nullable elements |

Time parameters reject sub-microsecond precision. Use ISO DateStyle for scanning. Use text for infinite timestamps. Use binary results for nested arrays and nonstandard bounds. Arrays and the text inside JSON and decimal fields borrow result storage.

## Streaming

Use `pg.stream` for text or `pg.stream_binary` for binary cells. Both use the same callback signature. Inspect each column's OID and format before decoding binary values.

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

- `connect_timeout` bounds waiting for DNS, TCP, TLS and authentication. Only hostname lookup may continue in a resolver worker after the connection attempt times out.
- `query_timeout` bounds the network exchange, including the time spent in callbacks. An expired deadline retires the connection. It cannot interrupt application callback code. Server work may continue after a network timeout.
- `statement_timeout` asks the server to stop a long statement. Give it a shorter limit than the client deadline to receive the SQL error and keep a synchronized session.
- These three settings default to zero. Client deadlines are then disabled and the server retains its configured statement timeout. `acquire_timeout` separately covers waiting for pool capacity.

For manual cancellation, acquire a connection and run the query on it. From a second thread call `pg.cancel(c)` while that query is active. Keep the lease until both calls return. The cancel request uses the original peer and TLS policy and has a five-second default timeout. A successful send cannot confirm cancellation. Check the query for SQLSTATE 57014. The driver retires a session if the request raced a successful result. Never automatically replay a write after losing the connection.

## Statement cache

Set `statement_cache_capacity` to 1–1024 to enable a per-session LRU cache for parameterized SQL up to 64 KiB. Zero disables it. Repeated calls on one acquired connection or inside a transaction can reuse a prepared statement. Returning a connection to the pool still runs DISCARD ALL and clears the cache. Reserve statement names beginning with `odin_pg_` for the driver. If a plan becomes invalid the caller sees the error. The next explicit call reparses the statement.

## Binary queries and COPY

[Run the feature example](examples/features/main.odin) with `odin run examples/features -collection:postgres=.` using the connection environment above. It loads CSV into a temporary table, pipelines two commands, scans a binary result and streams CSV back out.

- Pass a [codec](codec/README.md) value from `codec.encode` to any parameterized query. Keep its bytes until the call returns and use `codec.free_binary`. SQL NULL uses `pg.Param(nil)` or a typed `pg.Binary{oid = ..., is_null = true}`. Binary parameters bypass the automatic statement cache because their OIDs affect parsing.
- Use `codec.encode_array` and `pg.Binary_Array` for [multidimensional arrays](codec/README.md#binary-arrays) with signed lower bounds and nullable elements.
- Binary mode also supports exact `pg.Decimal`, `pg.Time_Of_Day`, `pg.Time_TZ` and `pg.Interval`. See [wire types and units](codec/README.md).
- `pg.query_binary` requests binary output for all columns. Use `pg.scan` for supported destinations, `pg.Binary` for nullable raw bytes or `pg.Cell` for the raw payload. The bytes in `cell.text` can include zeros. Read the column's `format` and `oid` before interpreting them.
- `pg.copy_in(target, sql, source, data)` calls `source(data)` for the next byte slice and error. An empty slice means EOF. A source error sends CopyFail. `pg.copy_out(target, sql, sink, data)` calls `sink(chunk, data)` with borrowed bytes, stops delivery on callback error and drains the response. Both return the server row count and an error. Use one COPY statement with STDIN or STDOUT. Callbacks run synchronously and cannot use the same session.
- The [copybin package](copybin/README.md) reads and writes binary COPY streams independently of the connection. For transaction-scoped file-like data, see [large objects](largeobject/README.md).

## Multiple commands

```odin
items := pg.pipeline(pool, []pg.Command{
	{sql = "SELECT $1::int AS n", args = []pg.Param{i32(7)}},
	{sql = "SELECT current_database()", sync_after = true},
	{sql = "SELECT current_user"},
}) or_return
defer pg.destroy_outcomes(items)
for item in items {
	if item.err != nil do return item.err
	fmt.println(item.result.cells[0].text)
}
```

Set `Command.prepared` to a statement name and leave `Command.sql` empty to reuse a prepared statement in a pipeline or batch on the same connection or transaction.

`pg.pipeline` ends each marked group and the final command with Sync. A server error skips later commands in the same group with `Failure.Pipeline_Aborted`. Without explicit BEGIN the group runs in an implicit transaction. An earlier success can still roll back. `pg.batch` sends Sync after every command. Inside an explicit transaction, a SQL error still requires rollback or rollback to a savepoint. Both methods validate the submission before sending it.

`pg.simple(target, sql)` executes a trusted script and returns one outcome per completed command, including any terminating SQL error. Never concatenate untrusted input into a script. For all three methods, check both the outer exchange error and each outcome. Release the whole slice once with `pg.destroy_outcomes`. These methods, COPY and binary queries accept a connection, transaction or pool.

## Prepared statements and paged results

Use `pg.prepare(c, name, sql, oids)` on a dedicated session. The parameter OID list is optional. Execute with `pg.query_prepared`, `pg.query_prepared_binary` or `pg.exec_prepared`. Use `pg.describe_prepared` to get an owned result with parameter OIDs and columns. Close the statement with `pg.close_prepared`. Pool reset removes prepared statements and listeners.

To fetch one page at a time, bind a named portal in a transaction. The following code runs inside a procedure returning `pg.Error`. Each page owns its rows, including after the next fetch. The portal holds the query position on the server.

```odin
tx := pg.begin(pool) or_return
defer pg.rollback(&tx)
c := tx.conn
pg.prepare(c, "series", "SELECT generate_series(1, $1::int) AS n") or_return
pg.bind_portal(c, "page", "series", []pg.Param{i32(1000)}) or_return
for {
	page := pg.fetch_portal(c, "page", 100) or_return
	defer pg.destroy(&page)
	for i in 0..<page.rows do fmt.println(pg.row(&page, i)[0].text)
	if !page.suspended do break
}
pg.close_portal(c, "page") or_return
return pg.commit(&tx)
```

Set `binary = true` when binding to request binary rows. Use `pg.describe_portal` to inspect the actual formats without advancing. A full page can set `suspended` even when no rows remain. Fetch again to receive completion. A limit of zero reads to completion.

## Session APIs

- `c.auth_method` reports `.SCRAM`, `.Password`, `.MD5` or `.None` after startup. `.None` includes certificate-only and trust logins. `c.channel_bound` indicates SCRAM-SHA-256-PLUS.
- `pg.backend_pid(c)` and `pg.server_version(c)` return the session PID and numeric server version, or zero when unavailable. `pg.transaction_status(c)` reports `.Idle`, `.Active`, `.In_Transaction`, `.In_Error` or `.Unknown`. It can be polled while an asynchronous query runs. Keep the connection leased until the operation is finished.
- `pg.parameter(c, name)` borrows a server setting until it changes or the session ends. Set `Config.notice` and `notice_data` to receive diagnostics during startup or queries. Copy the notice to retain it. `pg.error_field` reads severity, detail, hint and context (`where_`). Check `truncated` and the one-based `position` when available.
- Use `pg.listen` and `pg.unlisten` on a dedicated connection. `pg.notify(c, channel, payload)` binds both values. `pg.next_notification` pops a queued event. `pg.wait_notification(c, timeout)` also reads the socket and waits indefinitely if timeout is zero. Call `pg.destroy_notification` on every received event. A timeout while idle leaves the session usable. A timeout mid-frame retires it.
- [Nonblocking sockets](async/README.md#nonblocking-sockets) let one event loop drive connection setup, parameterized queries and cancellation. Use `pg.advance` with your own poller or `pg.wait_any`.
- [Asynchronous operations](async/README.md#background-operations) expose start, poll and finish for connections, queries, prepared statements, COPY, streams, scripts, pipelines, cancellation and notification waits. The shared event loop drives eligible sockets. Reusable workers handle blocking adapters and callbacks.

## Performance

See the [Odin, libpq and pgx benchmark](benchmarks/README.md) for thirteen workloads, median and p95 timings, and reproduction steps. The [million-lookup comparison](benchmarks/million/README.md#interpreting-the-results) measures sustained throughput with 32 connections. The [concurrency guide](async/README.md#choosing-an-execution-model) explains when to use synchronous calls, a caller-driven event loop or background operations.

## Development

```sh
node scripts/test.mjs
node scripts/test.mjs 15 16 17 18 19
node scripts/differential.mjs
```

The first command checks both examples and runs offline tests. The second also runs the examples over verified TLS, checks their output and tests the driver against disposable Docker databases. The third [compares against libpq](tests/differential/README.md). See [contributing](CONTRIBUTING.md) and [security](SECURITY.md).

| Package | Responsibility |
| --- | --- |
| [client](client) | Connections, SQL execution, mapping, transactions and pools |
| [conninfo](conninfo/README.md) | URIs, keyword options, environment and password files |
| [codec](codec/README.md) | Text and binary value codecs |
| [quote](quote/README.md) | UTF-8 identifier and literal quoting |
| [copybin](copybin/README.md) | Binary COPY framing and incremental decoding |
| [protocol](protocol) | Message builders, bounded readers, metadata and diagnostics |
| [protocol/scram](protocol/scram/README.md) and [saslprep](saslprep/README.md) | SCRAM proofs and password normalization |
| [transport](transport) and [transport/openssl](transport/openssl/README.md) | TCP, Unix sockets, timeouts and verified TLS |
| [async](async/README.md) | Background event loop, submission and polling |
| [largeobject](largeobject/README.md) | Transaction-scoped object I/O |

Protocol references include PostgreSQL's [message flow](https://www.postgresql.org/docs/current/protocol-flow.html), [message formats](https://www.postgresql.org/docs/current/protocol-message-formats.html) and [SASL authentication](https://www.postgresql.org/docs/current/sasl-authentication.html). The pool's release behavior draws on [pgxpool](https://github.com/jackc/pgx/blob/master/pgxpool/conn.go).

[MIT license](LICENSE)
