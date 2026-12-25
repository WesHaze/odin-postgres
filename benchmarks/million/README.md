# One million indexed lookups per client

PostgreSQL 19.0, one million accounts, 32 open sessions. Each entry below is a separate million-query measurement. Every result passed validation. PostgreSQL reported 1,003,200 index scans per entry including warmup.

| Client | Run 1 queries/s | Run 2 queries/s | Run 1 p95 µs | Run 2 p95 µs |
| --- | ---: | ---: | ---: | ---: |
| C libpq, 32 threads | 495,376 | 527,534 | 120.3 | 122.7 |
| Odin sync, 32 threads | 343,006 | 415,479 | 166.4 | 143.2 |
| Go pgx/pgconn | 64,908 | 64,753 | 1,403.6 | 1,380.6 |
| Go lib/pq | 61,541 | 63,100 | 1,556.4 | 1,488.4 |
| C libpq, one loop | — | 36,139 | — | 923.6 |
| Odin, one loop | 36,436 | 33,908 | 934.2 | 1,332.9 |
| Odin async, 32 callers | 22,230 | 22,392 | 1,810.2 | 1,792.7 |

Each run used a fresh database. Run 2 reversed the order and added single-threaded libpq. A host-side Go tooling check overlapped part of the second Odin loop measurement. A third run used a fresh database for the two loops alone, with Odin first.

| Isolated repeat | Queries/s | Seconds | p50 µs | p95 µs | p99 µs |
| --- | ---: | ---: | ---: | ---: | ---: |
| Odin, one loop | 37,078 | 26.970 | 860.1 | 895.8 | 937.7 |
| C libpq, one loop | 36,240 | 27.594 | 879.0 | 914.6 | 979.3 |

## Interpreting the results

All 15 million measured lookups passed validation. The tests held the connection count at 32 and varied how the client serviced them. The 32-thread synchronous figures measure aggregate throughput across cores. They do not measure how fast one synchronous thread can run.

- **Threaded clients.** Odin sync reached 69–79% of threaded C libpq throughput and 5.3–6.4 times pgx throughput in the two runs. These figures apply to the specific client APIs and local indexed reads tested here.
- **Single-threaded clients.** One thread managed all 32 sessions in each loop. Odin and C libpq finished within 2.3% of each other in the isolated repeat. Their ordering changed between runs, so the data does not establish a consistent winner.
- **Go clients.** Both used 32 goroutines, one per connection. The Go runtime could schedule them across the container's 32 logical processors. We did not pin Go to one thread or measure how much time went to scheduling, garbage collection, network polling or decoding. Similar throughput across the two Go clients does not identify a bottleneck.
- **Shared async.** All 32 callers submitted a query and immediately waited for it. One background thread drove the sockets. This path had the lowest throughput at 22,230–22,392 queries/s, though its p99 stayed under 2 ms in both runs. Both Go clients exceeded 5 ms at p99. The test includes queueing and waking callers but does not isolate those costs or measure the benefit of doing other work before calling `finish`.

The [earlier async benchmark](../async/README.md) compared the shared loop with a worker per request on Windows using batches of short queries. Its thread counts and batch latencies belong to that experiment. This Linux benchmark measures individual lookups with independent callers. Neither experiment determines the optimal pool size or how much multiple event loops would improve throughput.

## Reproduce

From the repository root, run `node benchmarks/million/run.mjs`. Set `REVERSE=1` to reverse the order or `LOOPS_ONLY=1` to run the single-thread pair. The optional argument is the number of lookups per driver, divisible by 32, from 3,200 to 1,000,000. For a smoke test run `node benchmarks/million/run.mjs 3200`. Use the same Docker, Node, Go and optional `BENCH_IMAGE` setup as the [latency harness](../README.md).

The runner creates a fresh network-isolated container and initializes pgbench at scale 10. PostgreSQL and one client at a time share the same Linux environment. Each uses 32 persistent TCP connections to 127.0.0.1 with TLS disabled. Each connection keeps at most one query outstanding and refills independently. The SQL is identical across clients.

```sql
SELECT aid, bid, abalance FROM pgbench_accounts WHERE aid = $1
```

The measured key sequence is a permutation of all one million primary keys. Each connection warms up with 100 lookups, then executes 31,250 measured lookups. The clients bind text parameters, use unnamed extended queries and check the returned account ID, branch ID and zero balance. Errors or wrong answers abort the run. The runner also requires the server index scan delta to equal the measured count plus 3,200 warmups.

Wall time excludes connections, warmup, sorting and disconnects. Individual query times include generating the key, client scheduling, network and database work, consuming the result and validation. Percentiles use nearest ranks. All results are local to this host and workload. This does not measure connection storms, remote networks, TLS, writes, named statement caches or pipelines.

## Client paths

- **sync** uses 32 Odin threads with `pg.query`. **libpq** uses the same harness with `PQexecParams` on 32 threads.
- **loop** drives `pg.begin_query`, `pg.advance` and `pg.wait_any` on one thread. **pq-loop** drives nonblocking libpq on one thread with `PQsendQueryParams`, `PQconsumeInput` and `PQgetResult`.
- **async** uses 32 submitting threads. Each calls `ops.start` followed by `ops.finish` on its own connection. One shared background thread advances their I/O. This includes the cost of waking and synchronizing with each caller.
- **pgx** uses 32 goroutines with pgx v5.13.0's low-level `pgconn.ExecParams`. **go-pq** uses 32 goroutines with pinned `database/sql.Conn` connections and Go lib/pq v1.12.3, with `binary_parameters=yes` and string arguments to use the single-round-trip path.

The recorded environment was Linux amd64 in Docker with 32 logical processors, PostgreSQL and libpq 19.0, Odin 0987334 with `-o:speed`, and Go 1.26.1. In the [raw results](results.csv), libpq version 190000 is reported by the Odin benchmark executable which links libpq, and 0 denotes the Go executable.
