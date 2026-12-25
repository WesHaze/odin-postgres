# Architecture and ownership

The application can import just `postgres:client`. Lower-level packages accept bytes, strings or protocol state and can be used without opening a connection. Only the client combines PostgreSQL exchanges with socket I/O. The optional upper layers call the same public client API.

```text
async ─────────┐
largeobject ───┴── client
                    ├── conninfo ── protocol   options, service files and passwords
                    ├── codec ─────────┐   text and binary values
                    ├── protocol ◄─────┘   bounded reads, metadata and frontend frames
                    ├── quote              UTF-8 identifiers and literals
                    ├── protocol/scram ── saslprep
                    └── transport ─────── transport/openssl (optional at runtime)

copybin ── codec + protocol               incremental binary COPY streams
tests/libpq                              C adapter used only by comparison tools
```

| Client files | Responsibility |
| --- | --- |
| [config](client/config.odin), [connection](client/connection.odin), [scram](client/scram.odin) | Validate options, select an endpoint, start a session, negotiate authentication |
| [pool](client/pool.odin), [transaction](client/transaction.odin), [lease](client/lease.odin) | Admission, session reset, shutdown and exclusive ownership |
| [query](client/query.odin), [bind](client/bind.odin), [cache](client/cache.odin), [prepared](client/prepared.odin), [portal](client/portal.odin) | Typed parameters, named statement lifecycle and paged portal execution |
| [exchange](client/exchange.odin), [pipeline](client/pipeline.odin), [copy](client/copy.odin) | Response validation, deadlines, Sync boundaries and COPY transfer |
| [result](client/result.odin), [mapping](client/mapping.odin), [binary](client/binary.odin), [types](client/types.odin) | Own row storage, match fields and map decoded data into Odin values |
| [status](client/status.odin), [events](client/events.odin), [notify](client/notify.odin), [stream](client/stream.odin), [cancel](client/cancel.odin) | Deliver callbacks, wait for notifications and cancel over a secondary socket |

## From query to release

1. A pooled query reserves a slot under the mutex. Dialing, handshaking, health checks, queries, resets and disconnects run outside the mutex.
2. One caller owns the connection. It sends Parse, Bind, Describe, Execute and Sync together. A prepared cache hit omits Parse. User values enter the Bind message. The client never interpolates them into SQL.
3. The connection is marked broken during the exchange. A server error is saved while the client reads through ReadyForQuery. Only a valid transaction status clears the broken flag. Loss of the socket prevents reuse.
4. Results copy names, values and command tags before the next socket read. Scanning writes a temporary struct before assigning the caller's destination. A failed conversion leaves that destination unchanged.
5. The pool runs DISCARD ALL only on an idle, healthy connection within its lifetime. A reset failure, active transaction or unknown session state closes the connection. The next acquisition can create a replacement. No submitted SQL is automatically retried.

## Exchange boundaries

Every active exchange sets `broken` before writing. The owner clears it only after the last expected ReadyForQuery with a known transaction status. A malformed response, timeout, lost connection or unsupported protocol mode keeps the connection retired. The statement cache is bypassed for explicitly typed binary binds and multi-command submissions.

- A pipeline builds the whole request before the first send. Small commands share an 8 KiB send window. A larger command has a window of its own. Flush allows reading results before sending more bytes without committing an implicit transaction. An error skips commands through the next Sync, even across windows. A failure at implicit commit is assigned to the group's last outcome.
- A named portal binds once inside a transaction. Fetch issues Describe, Execute and Sync. A suspended page has no command tag. Its rows remain valid after the next page is fetched.
- The simple protocol uses one Query frame. PostgreSQL determines statement boundaries. A server error ends the script and earlier outcomes remain readable.
- COPY starts with an extended query. The server ignores the initial Sync on input. CopyDone or CopyFail is followed by another Sync. A stopped output callback drains the response to allow reuse. A failed transfer can leave an explicit transaction aborted.
- NoticeResponse, NotificationResponse and ParameterStatus can arrive between ordinary messages. Notice handlers run on the owner thread. Parameter values are replaced in connection-owned storage. Pool reset clears queued notifications before handing a session to a new caller.

## Lifetimes

| Resource | Owner | End of lifetime |
| --- | --- | --- |
| Config strings and trust store | Application | Keep config strings for pool lifetime and the trust store through the last cancellation and disconnect |
| Pool and its allocator | Application | Close admission, join callers, then destroy |
| Idle connection and reusable buffers | Pool | Eviction or shutdown |
| Exclusive lease | One caller | Release exactly once to the originating pool |
| Transaction | One caller | Commit or rollback consumes the lease |
| Query result | Caller | Destroy once with the original allocator still alive |
| Strings, cells and byte slices from a result | Borrowed from result | Destroying the result invalidates them |
| Connection options | Caller | Destroy after the last pool using the borrowed endpoints and strings |
| OpenSSL context | Caller | Destroy after all sessions and cancellations using it finish |
| Pipeline, batch or script outcomes | Caller | Destroy the whole slice once. Child results belong to it |
| Named portal | Current transaction | Close it explicitly or let the transaction end. Fetched pages are independent owned results. |
| Notice | Callback | Copy the inline diagnostic before returning to retain it |
| Notification | Connection until popped, then caller | Destroy each popped notification with its stored allocator |
| COPY chunk or streamed row | Producer | Copy sink data before callback return. Source data must last until the next call |
| Async operation | Caller | Keep the request and its data alive through finish. Finish transfers the result and frees the operation |
| Large object descriptor | Transaction | Close before commit or rollback. The pool lease ID detects transaction variable reuse |

The pool mutex protects the idle list, counters and closed flag. Total includes idle connections, checked-out connections and in-flight reservations. Failed opens give back their reservation. A lease counts toward the limit until reset or disconnect completes.

## Concurrent operations and invalidation

A connection accepts a single query owner. A cancellation caller locks the activity state, checks the active exchange and connects to the original peer using the session's TLS policy. Query completion waits for that critical section and publishes a transaction status snapshot under the same mutex. If a cancel request races completion without a cancellation SQLSTATE, the connection is retired. This avoids a timing delay as a synchronization mechanism.

All connections start with nonblocking sockets. Plaintext and OpenSSL keep that mode for their lifetime. Synchronous calls and async workers drive the same read and write cursors, waiting in poll or WSAPoll with the remaining deadline. Core TLS requires blocking mode after the upgrade and uses a monitor thread for timed operations. Only timed hostname lookups require a resolver worker. It owns a hostname copy and never opens a database socket.

The [async scheduler](async/loop.odin) drains a mutex-protected queue and polls all active descriptors together. A loopback datagram wakes a blocked poller on new submissions. It carries no request data. Each ready operation gets a bounded turn. Publication under the operation mutex wakes finish and ends scheduler access to caller-owned storage. Blocking adapters and callbacks use separate reusable workers. Scheduler resources use the heap so the submitting allocator can be released after all of its operations and results are destroyed.

The [nonblocking client](client/nonblocking.odin) keeps dial, TLS, startup, request and response state in a caller-owned pending operation. The event loop borrows the descriptor until finish returns control to the client or closes it. A monotonic deadline bounds the whole operation across readiness changes. No monitor or resolver worker runs on this path. Cancellation has an independent descriptor and deadline and borrows the session's original peer and TLS settings.

The [transport cursors](transport/nonblocking.odin) count committed bytes across short transfers. Header and payload reads have separate phases. TLS retries preserve the buffer and can reverse the requested readiness. Both client paths use the same authentication and response handlers. A nonblocking query stays retired until finish sees a validated ReadyForQuery and checks for ambiguous cancellation.

The statement cache keeps a bounded ordered list. Evicting a slot sends Close and Parse in the next exchange. Failed binds or execution invalidate the slot. The next explicit query closes the old name before reuse. No stale-plan failure triggers an implicit retry.

Buffered reads reuse a 16 KiB socket buffer. An owned result keeps stable blocks for row payloads. Streaming skips the payload copy and reuses the cell list. A callback sees valid data until it returns. On early exit the exchange keeps reading through ReadyForQuery and reports any intervening server error.

## Shutdown

Call `pg.pool_close(pool)` while workers may still be running. Waiters and new callers receive `Failure.Closed`. Workers with active connections must finish and release them. Join the workers before `pg.pool_destroy(pool)`. A single-threaded owner can directly defer destruction when it has no outstanding leases. A caller that destroys a pool while holding its only lease can deadlock.

## Review checklist

For changes to query handling, verify which messages can end the exchange and whether the connection is reusable on every exit. For pool changes, check capacity and wakeups on failed opens, shutdown and expired connections. For new codecs, specify NULL semantics and the lifetime of returned values. Link each regression to a named test in [the coverage matrix](COVERAGE.md).
