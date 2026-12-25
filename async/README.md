# Asynchronous operations

## Choosing an execution model

An event loop lets one thread keep several connections busy. For example, while PostgreSQL executes a query on connection A, the thread can send a query on B and read a reply on C. A synchronous caller waits for A to finish before it can do that work. The benefit is more concurrent work per client thread. An individual query still takes time to execute.

| Choose | When it fits | Who waits for socket readiness |
| --- | --- | --- |
| `pg.query` | The caller can wait, or the application already has a pool of worker threads | The calling thread |
| `pg.begin_query` and `pg.advance` | One application thread needs to service several sessions or integrate with an existing poller | The application event loop |
| `ops.start` and `ops.finish` | The caller has other work to do and wants requests to progress independently | A shared background loop for eligible sessions, with [worker fallbacks](#background-operations) |

If you always call `ops.finish` immediately after `ops.start`, the caller waits for the result and pays for the handoff to the scheduler. Prefer `pg.query` in that case. If you drive the loop yourself, advance every ready operation before waiting again.

Keep the connection pool bounded. Each concurrent query in the [million-lookup benchmark](../benchmarks/million/README.md#interpreting-the-results) used a separate PostgreSQL session. Sharing a client thread reduces the number of threads needed to watch those sockets. Each session still consumes server resources. Size the pool against database capacity and measured wait times.

## Nonblocking sockets

Use `postgres:client` to drive several sessions on one thread. Start each operation once, call `pg.advance` immediately and schedule its next call according to the returned interest.

| Interest | Action |
| --- | --- |
| `.Read`, `.Write` | Watch the borrowed `op.fd` for that direction, errors and hangups. Advance again on readiness or deadline. TLS can change direction. |
| `.Again` | Schedule another turn immediately. Buffered data or a large transfer can still make progress. |
| `.Done` | Remove the descriptor from the poller and call `pg.finish` exactly once to retrieve the value and error. |

With your own poller, include `pg.remaining(op)` in its timeout whenever `op.limit > 0`. Otherwise use `pg.wait_any` to wait for any active operation or its deadline. Advance all pending operations after each wakeup and remove completed operations before waiting again. This helper drives one operation to completion.

```odin
import pg "postgres:client"

drive :: proc(op: ^pg.Pending) -> (pg.Completion, pg.Error) {
	for pg.advance(op) != .Done {
		if err := pg.wait_any({op}); err != nil {
			_, _ = pg.finish(op)
			return nil, err
		}
	}
	return pg.finish(op)
}

lookup :: proc(c: ^pg.Connection, id: i64) -> (result: pg.Result, err: pg.Error) {
	op := pg.begin_query(c, "SELECT $1::bigint AS id", id) or_return
	value := drive(op) or_return
	return value.(pg.Result), nil
}
```

- `pg.begin_connect(cfg)` returns a pending connection. Supply a numeric IPv4 or IPv6 host and set `server_name` for hostname verification. TLS requires the [OpenSSL 3 adapter](../transport/openssl/README.md) and supports SSLRequest and direct ALPN. Use `disable_tls` explicitly for plaintext or local Unix-domain sockets on POSIX. Hostname resolution, endpoint lists, target probes and core TLS are unsupported here. Keep configuration alive through finish. The successful value is a `^pg.Connection` owned by the caller.
- `pg.begin_query(c, sql, args..)` serializes parameters immediately and uses the unnamed statement. The successful value is an owned `pg.Result`. Call `pg.destroy` after use. The connection can also come from a synchronous plaintext or OpenSSL session.
- Once the query is `.Active` according to `pg.transaction_status(c)`, `pg.begin_cancel(query)` opens a separate socket. Finish the cancellation before releasing the session. A successful cancel operation has a nil value. Keep driving the query through ReadyForQuery and check its SQLSTATE for 57014.

Keep the connection exclusively leased and the allocator alive through finish. An early finish abandons the operation and returns `Failure.State`. Abandoning a query, timing out or losing framing retires the session. After finish, ordinary client calls manage readiness internally. Call `pg.disconnect` on a standalone connection when done. Certificate file reads, SCRAM computation and callbacks execute on the calling thread.

See the [multi-session test](../tests/integration/nonblocking_test.odin) for a complete loop with cancellation.

## Background operations

The caller can submit a request, do other work, check `poll` and retrieve the result with `finish`. A shared background thread advances eligible sockets even when no caller polls. Plaintext and OpenSSL queries, prepared and binary queries, scripts, pipelines, cancellation and notification waits use this loop. Single-address startup also uses it. SCRAM computation and certificate loading can delay other sessions during startup.

Core TLS, hostname or multi-host setup, target probes, streams, COPY and sessions with notice callbacks use reusable workers to isolate blocking calls and application code. A worker is created when none is idle. Simultaneous blocking requests can still use one thread each. The loop and workers retire after a second of inactivity. Bound concurrency with a pool or an application limit.

```odin
import pg "postgres:client"
import ops "postgres:async"

start_lookup :: proc(c: ^pg.Connection, args: []pg.Param) -> (^ops.Operation, pg.Error) {
	return ops.start(ops.Query{conn = c, sql = "SELECT $1::bigint AS id", args = args})
}

finish_lookup :: proc(op: ^ops.Operation) -> (result: pg.Result, err: pg.Error) {
	value := ops.finish(op) or_return
	return value.(pg.Result), nil
}
```

`poll(op)` returns true when the operation is done. Call `finish(op)` exactly once even after an error or cancellation. It waits if necessary and frees the operation. Keep all request slices, strings, callback data, configuration and the leased connection alive until then. Use a thread-safe allocator that outlives the returned resources. The worker can invoke notice, stream and COPY callbacks. Keep their buffers alive and avoid simultaneous access from other threads. Set `Query.prepared` instead of `Query.sql` to execute a statement already prepared on the same connection.

| Request to start | Successful value | Cleanup |
| --- | --- | --- |
| `pg.Config` | `^pg.Connection` | `pg.disconnect` |
| `ops.Query` | `pg.Result` | `pg.destroy` |
| `ops.Stream` | `i64` rows delivered | Callback data belongs to the caller |
| `ops.Copy_In`, `ops.Copy_Out` | `i64` rows transferred | Callback data belongs to the caller |
| `ops.Script`, `ops.Pipeline` | `[]pg.Outcome` | Inspect each error and call `pg.destroy_outcomes` |
| `ops.Wait_Notification` | `pg.Notification` | `pg.destroy_notification` |
| `ops.Cancel` | nil | Check the original query for SQLSTATE 57014 |

Each operation requires exclusive ownership of the session. A cancellation can run alongside an active query. Finish both operations before releasing or disconnecting. A cancel request arriving before the query is active returns `Failure.State`.
