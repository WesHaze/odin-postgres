# Native Odin, libpq and pgx latency

Run from the root of the repository on a Linux amd64 Docker engine with Node.js 22 or later and Go 1.26.1 or later.

```sh
node benchmarks/run.mjs
node benchmarks/run.mjs results.md samples.csv
```

The optional output paths must be new files. The runner downloads the CI-pinned Odin compiler and checks its SHA-256 inside the build. Set `ODIN_LINUX_TAR` to an existing copy of the archive for local use. Docker caches the compiler layer. Only the benchmark binary links libpq.

## Current results

Three fresh PostgreSQL 19.0 databases, libpq 19.0, pgx v5.13.0 and Odin nightly 0987334. The table shows microseconds per operation, pooled across three runs. All corresponding result checksums matched.

| Scenario | Samples each | Odin p50 | libpq p50 | pgx p50 | Odin p95 | libpq p95 | pgx p95 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Connect + close | 360 | 1982.4 | 2938.6 | 1832.2 | 2364.0 | 3292.9 | 2179.1 |
| SELECT 1 | 3600 | 94.9 | 96.2 | 144.1 | 125.3 | 124.4 | 178.4 |
| Indexed lookup | 3600 | 130.0 | 131.6 | 179.8 | 172.3 | 172.4 | 221.3 |
| Lookup + reset | 3600 | 236.3 | 239.1 | 335.7 | 317.1 | 327.6 | 413.6 |
| 100 rows | 3600 | 164.0 | 164.1 | 220.0 | 208.6 | 214.6 | 284.0 |
| 1000 rows | 900 | 302.9 | 315.3 | 299.3 | 358.6 | 371.4 | 632.1 |
| 64 KiB text | 3600 | 209.5 | 212.5 | 222.4 | 271.3 | 266.9 | 357.7 |
| Update + rollback | 3600 | 350.8 | 351.6 | 488.2 | 456.0 | 473.0 | 593.5 |

The 1,000-row median fell from 535.0 µs in the earlier sample to 302.9 µs after buffering reads and copying row payloads into stable blocks. The corresponding libpq median moved from 322.6 to 315.3 µs. The pgx median was close to Odin on this workload. Treat small differences as machine and run specific.

The [Go adapter](pgx/main.go) runs pgconn ExecParams in a separate process in the same container. It materializes text results with Read, executes the same SQL and hashes each field. Set `PGX_FIRST=1` to run it before the other two drivers. These runs used 1, 0 and 1 in order. The Odin and libpq measurements alternate inside the same process. Go and libpq are used only by the benchmark. The harness measures the default uncached buffered path with optional client deadlines disabled.

## Earlier two-driver baseline

PostgreSQL 19.0, libpq 19.0 and Odin nightly 0987334 with `-o:speed`. Docker Desktop on an AMD Ryzen 9 9950X3D host. Latencies are microseconds per completed operation, including result consumption and destruction. Lower is faster. A ratio above 1 means Odin took longer.

| Scenario | Samples each | Odin p50 µs | libpq p50 µs | Odin p95 µs | libpq p95 µs | Odin / libpq p50 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Connect + close | 360 | 1963.8 | 2989.5 | 2353.0 | 3364.5 | 0.66× |
| SELECT 1 | 3600 | 95.9 | 96.4 | 128.5 | 127.0 | 1.00× |
| Indexed lookup | 3600 | 128.4 | 129.6 | 169.2 | 172.3 | 0.99× |
| Lookup + reset | 3600 | 239.1 | 240.1 | 325.2 | 327.1 | 1.00× |
| 100 rows | 3600 | 207.1 | 172.7 | 280.1 | 227.3 | 1.20× |
| 1000 rows | 900 | 535.0 | 322.6 | 665.0 | 395.9 | 1.66× |
| 64 KiB text | 3600 | 212.4 | 213.8 | 270.6 | 274.6 | 0.99× |
| Update + rollback | 3600 | 347.3 | 347.9 | 459.1 | 467.3 | 1.00× |

Indexed reads differed by about 1%. Fetching 1,000 rows took 1.59–1.66 times as long with Odin across the three runs. A single 64 KiB field was close to parity. This motivated changes to [row decoding](../client/query.odin) and [socket reads](../transport/socket.odin). The timings alone cannot isolate allocator and system call costs.

## Method

- Each invocation creates a fresh network-isolated container without published ports. PostgreSQL's [pgbench](https://www.postgresql.org/docs/19/pgbench.html) initializes the standard schema at scale 1, with 100,000 accounts. The workloads are custom SQL, independent of pgbench's transaction rate test.
- Odin and libpq run in one Linux process on TCP loopback, with TLS disabled and SCRAM-SHA-256 authentication. Each driver keeps a dedicated session except during the connection scenario.
- [The harness](main.odin) uses the unnamed extended protocol, text parameters and text results. libpq calls [PQexecParams](https://www.postgresql.org/docs/19/libpq-exec.html). All paths check row and column counts and consume all returned bytes. The runner compares checksums in sample order. Result ownership and internal buffering differ between libraries.
- The indexed point and range queries read three integer fields using the same deterministic keys. The reset case uses a warm one-slot Odin pool and a persistent libpq connection with explicit DISCARD ALL. This compares equivalent reset policies. libpq has no built-in pool. The update case uses BEGIN, UPDATE RETURNING and ROLLBACK, with no durable commit.
- Each case runs a warm-up block per driver and six measured rounds, alternating which driver goes first. The separate pgx process runs the same number of warm-up and measured rounds. A round contains 20 connection cycles, 50 large range reads, or 200 operations for each other case. Sample rows are ordered by run, scenario, zero-based round and driver. The table uses nearest-rank percentiles across all individual samples from three runs. One invocation prints its own summary.
- This is a serial, warm-cache latency comparison. Concurrent throughput, TLS, WAN latency, sustained writes and memory consumption need separate measurements. Results depend on the machine, server configuration and build.
