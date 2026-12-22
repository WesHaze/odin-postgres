# Architecture and ownership

The application imports `postgres:client`. Only the client combines protocol state and socket I/O. The lower packages have no dependency on each other or the pool.

```text
Application
  └── client
       ├── pool.odin          capacity, admission, reset and shutdown
       ├── transaction.odin   exclusive lease until commit or rollback
       ├── mapping.odin       exact field matches and conversion
       ├── query.odin         extended query cycle and owned results
       ├── connection.odin    startup, framing and connection state
       ├── scram.odin         authentication using core crypto
       ├── ../protocol        byte order, length fields and bounded reads
       └── ../transport       TCP and verified TLS
```

## From query to release

1. A pooled query reserves a slot under the mutex. Dialing, handshaking, health checks, queries, resets and disconnects run outside the mutex.
2. One caller owns the connection. It sends Parse, Bind, Describe, Execute and Sync together. User values enter the Bind message. The client never interpolates them into SQL.
3. The connection is marked broken during the exchange. A server error is saved while the client reads through ReadyForQuery. Only a valid transaction status clears the broken flag. Loss of the socket prevents reuse.
4. Results copy names, values and command tags before the next socket read. Scanning writes a temporary struct before assigning the caller's destination. A failed conversion leaves that destination unchanged.
5. The pool runs DISCARD ALL only on an idle, healthy connection within its lifetime. A reset failure, active transaction or unknown session state closes the connection. The next acquisition can create a replacement. No submitted SQL is automatically retried.

## Lifetimes

| Resource | Owner | End of lifetime |
| --- | --- | --- |
| Config strings and trust store | Application | After pool destruction or dedicated connection startup |
| Pool and its allocator | Application | Close admission, join callers, then destroy |
| Idle connection and reusable buffers | Pool | Eviction or shutdown |
| Exclusive lease | One caller | Release exactly once to the originating pool |
| Transaction | One caller | Commit or rollback consumes the lease |
| Query result | Caller | Destroy once with the original allocator still alive |
| Strings, cells and byte slices from a result | Borrowed from result | Destroying the result invalidates them |

The pool mutex protects the idle list, counters and closed flag. Total includes idle connections, checked-out connections and in-flight reservations. Failed opens give back their reservation. A lease counts toward the limit until reset or disconnect completes.

## Shutdown

Call `pg.pool_close(pool)` while workers may still be running. Waiters and new callers receive `Failure.Closed`. Workers with active connections must finish and release them. Join the workers before `pg.pool_destroy(pool)`. A single-threaded owner can directly defer destruction when it has no outstanding leases. A caller that destroys a pool while holding its only lease can deadlock.

## Review checklist

For changes to query handling, verify which messages can end the exchange and whether the connection is reusable on every exit. For pool changes, check capacity and wakeups on failed opens, shutdown and expired connections. For new codecs, specify NULL semantics and the lifetime of returned values. Link each regression to a named test in [the coverage matrix](COVERAGE.md).
