# Async scheduler benchmark

Run `odin run benchmarks/async -collection:postgres=. -o:speed` from the repository root with `PG_TEST_PORT` and `PG_TEST_PASSWORD` set for a disposable PostgreSQL instance on 127.0.0.1. The harness uses the postgres user, plaintext TCP and 32 persistent connections. It runs only SELECT statements.

Each wave submits one request per connection, finishes every request, verifies the first column and destroys every result. Latency measures the whole wave from the first submission through the last cleanup. Throughput counts individual queries. Connection setup, one thread-sampling wave and ten warmup waves per workload are excluded. The short query runs 300 measured waves per width. The sleep query runs 100.

## Local comparison

Windows amd64 client, 32 logical processors, Odin dev-2026-12-nightly 0987334 with `-o:speed`, PostgreSQL 18.1 in a local Docker container. The baseline used one worker per request with the same nonblocking transport. Three runs per build alternated against the same server, beginning with the shared loop. The table gives the median of each run statistic. OS process thread counts sampled every 20 ms peaked at 37 for the original client and 6 for the shared loop in all three pairs.

| Query | Sessions | Worker queries/s | Loop queries/s | Worker p50 / p95 ms | Loop p50 / p95 ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| SELECT 1 | 1 | 1,444 | 1,937 | 0.679 / 0.784 | 0.512 / 0.589 |
| SELECT 1 | 8 | 7,840 | 10,538 | 1.012 / 1.221 | 0.734 / 0.912 |
| SELECT 1 | 32 | 13,430 | 19,417 | 2.368 / 2.708 | 1.613 / 2.091 |
| SELECT 1, pg_sleep(0.005) | 32 | 4,428 | 4,545 | 7.199 / 7.500 | 7.017 / 7.466 |

Short queries benefit most from lower scheduling overhead. With a 5 ms server delay the difference was small. The measurements describe this local workload. TLS, callback workers, cold connection setup and remote network latency were outside the benchmark.
