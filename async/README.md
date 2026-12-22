# Asynchronous operations

The caller can submit a request, do other work, check `poll` and retrieve the result with `finish`. Each in-flight request uses a worker thread with the regular blocking transport. This API has no file-descriptor event loop. Bound concurrency with a pool or an application limit.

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

`poll(op)` returns true when the worker is done. Call `finish(op)` exactly once even after an error or cancellation. It waits if necessary and frees the operation. Keep all request slices, strings, callback data, configuration and the leased connection alive until then. Use a thread-safe allocator that outlives the returned resources. The worker can invoke notice, stream and COPY callbacks. Keep their buffers alive and avoid simultaneous access from other threads. Set `Query.prepared` instead of `Query.sql` to execute a statement already prepared on the same connection.

| Request to start | Successful value | Cleanup |
| --- | --- | --- |
| `pg.Config` | `^pg.Connection` | `pg.disconnect` |
| `ops.Query` | `pg.Result` | `pg.destroy` |
| `ops.Stream` | `i64` rows delivered | Callback data belongs to the caller |
| `ops.Copy_In`, `ops.Copy_Out` | `i64` rows transferred | Callback data belongs to the caller |
| `ops.Script`, `ops.Pipeline` | `[]pg.Outcome` | Inspect each error and call `pg.destroy_outcomes` |
| `ops.Wait_Notification` | `pg.Notification` | `pg.destroy_notification` |
| `ops.Cancel` | nil | Check the original query for SQLSTATE 57014 |

A worker requires exclusive ownership of the session. A second worker may submit a cancellation while a query is active. Finish both operations before releasing or disconnecting. A cancel request arriving before the query is active returns `Failure.State`.
