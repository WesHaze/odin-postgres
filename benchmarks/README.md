# Native Odin, libpq and pgx latency

For sustained throughput across 32 connections, see the [million-lookup comparison](million/README.md). It includes the shared async API, single-threaded event loops, C libpq, pgx and Go lib/pq.

Run from the root of the repository on a Linux amd64 Docker engine with Node.js 22 or later and Go 1.26.1 or later.

```sh
node benchmarks/run.mjs
node benchmarks/run.mjs --runs 3 results.md samples.csv
```

The optional output paths must be new files. Each run creates a fresh database. With multiple runs the CSV gains a one-based run column and the runner alternates whether pgx goes first. Set `PGX_FIRST` to 0 or 1 to fix the order. The runner downloads the CI-pinned Odin compiler and checks its SHA-256 inside the build. Set `ODIN_LINUX_TAR` to an existing copy of the archive for local use. Docker caches the compiler layer. Set `BENCH_IMAGE` to a compatible prebuilt image containing PostgreSQL, clang, `/odin/odin` and linkable libpq to avoid a build and compiler download. The benchmark and [differential suite](../tests/differential/README.md) share a [test-only libpq adapter](../tests/libpq/bindings.odin).

## Current results

Three fresh PostgreSQL 19.0 databases, libpq 19.0, pgx v5.13.0 and Odin nightly 0987334. The table shows microseconds per completed operation, pooled across three runs. The runner verified every corresponding sample checksum before aggregation.

| Scenario | Samples each | Odin p50 µs | libpq p50 µs | pgx p50 µs | Odin p95 µs | libpq p95 µs | pgx p95 µs | Odin / libpq p50 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Connect + close | 360 | 2203.5 | 3225.6 | 2035.1 | 2627.9 | 3696.3 | 2436.0 | 0.68× |
| SELECT 1 | 3600 | 99.0 | 100.7 | 149.2 | 166.9 | 156.9 | 194.7 | 0.98× |
| Indexed lookup | 3600 | 137.5 | 137.6 | 187.2 | 214.6 | 230.7 | 237.7 | 1.00× |
| Lookup + reset | 3600 | 226.9 | 229.0 | 319.4 | 347.2 | 343.7 | 421.5 | 0.99× |
| 100 rows | 3600 | 170.6 | 167.5 | 211.9 | 250.5 | 241.9 | 316.1 | 1.02× |
| 1000 rows | 900 | 315.6 | 330.7 | 307.9 | 419.4 | 455.9 | 666.9 | 0.95× |
| 64 KiB text | 3600 | 217.5 | 219.2 | 229.7 | 305.0 | 326.3 | 377.7 | 0.99× |
| Update + rollback | 3600 | 333.3 | 339.3 | 459.6 | 484.9 | 490.6 | 610.7 | 0.98× |
| Pipeline 8 | 540 | 138.8 | 137.3 | 176.6 | 189.3 | 207.4 | 250.4 | 1.01× |
| Batch 8 | 540 | 447.8 | 447.1 | 186.7 | 498.1 | 522.3 | 350.2 | 1.00× |
| Binary int4 | 540 | 107.3 | 107.1 | 149.9 | 153.9 | 148.8 | 212.1 | 1.00× |
| COPY OUT 100 | 540 | 144.9 | 141.7 | 172.2 | 187.1 | 195.7 | 256.7 | 1.02× |
| COPY IN 3 | 540 | 1857.0 | 1897.9 | 2284.3 | 2169.4 | 3049.8 | 3274.5 | 0.98× |

Pipeline sends eight independent `SELECT 123::int4` statements before one Sync. The
batch inserts a Sync after each statement. libpq's sync calls and pgx's buffered
sync calls have different flush behavior, so the batch numbers include those
client API costs. Binary requests one int4 in binary form and hashes its wire
bytes. COPY OUT hashes 100 CSV rows. COPY IN truncates a session-local table,
loads three CSV rows, then reads and hashes count, sum and ordered values. Its
measurement therefore includes truncate and verification. Each feature case
has 30 samples per round. All timings include consumption and cleanup.

## Earlier pooled results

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

The [Go adapter](pgx/main.go) runs pgconn ExecParams in a separate process in the same container. It materializes text results with Read, executes the same SQL and hashes each field. The earlier pooled runs used PGX_FIRST values of 1, 0 and 1 in order. The basic read cases measure the default uncached buffered path with optional client deadlines disabled.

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

Indexed reads differed by about 1%. Fetching 1,000 rows took 1.59–1.66 times as long with Odin across the three runs. A single 64 KiB field was close to parity. This motivated changes to [row decoding](../client/result.odin) and [socket reads](../transport/socket.odin). The timings alone cannot isolate allocator and system call costs.

## Method

- Each invocation creates a fresh network-isolated container without published ports. PostgreSQL's [pgbench](https://www.postgresql.org/docs/19/pgbench.html) initializes the standard schema at scale 1, with 100,000 accounts. The workloads are custom SQL, independent of pgbench's transaction rate test.
- Odin and libpq run in one Linux process on TCP loopback, with TLS disabled and SCRAM-SHA-256 authentication. Each driver keeps a dedicated session except during the connection scenario.
- The basic [query cases](main.odin) use the unnamed extended protocol, text parameters and text results. The [additional workloads](features.odin) exercise pipelines, batch execution, binary results and COPY. libpq calls [PQexecParams](https://www.postgresql.org/docs/19/libpq-exec.html). All paths check row and column counts and consume all returned bytes. The runner compares checksums in sample order. Result ownership and internal buffering differ between libraries.
- The indexed point and range queries read three integer fields using the same deterministic keys. The reset case uses a warm one-slot Odin pool and a persistent libpq connection with explicit DISCARD ALL. This compares equivalent reset policies. libpq has no built-in pool. The update case uses BEGIN, UPDATE RETURNING and ROLLBACK, with no durable commit.
- Each case runs a warm-up block per driver and six measured rounds, alternating which driver goes first. The separate pgx process runs the same number of warm-up and measured rounds. A round contains 20 connection cycles, 50 large range reads, 30 operations for the five feature cases or 200 operations for each other case. Sample rows are ordered by run, scenario, zero-based round and driver. The table uses nearest-rank percentiles across all individual samples from three runs. The default is one run. Use `--runs 3` to reproduce the aggregation.
- This is a serial, warm-cache latency comparison. Concurrent throughput, TLS, WAN latency, sustained writes and memory consumption need separate measurements. Results depend on the machine, server configuration and build.
