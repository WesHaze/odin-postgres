# Changelog

## Unreleased

- Updated Odin to 4a2547a. Core TLS now handles optional TLS 1.3 certificate requests throughout the PostgreSQL integration suite.

- Added nonblocking connection setup, parameterized queries and cancellation with socket readiness, shared polling and optional verified OpenSSL 3 TLS.

- Added native PostgreSQL protocol 3.0 connections, verified TLS and SCRAM-SHA-256.
- Added parameterized queries, owned results, struct scanning and pinned transactions.
- Added a bounded pool with session reset, timeouts and statistics.
- Added offline checks and PostgreSQL 15–19 Docker integration tests.
- Added separate pool close and destroy operations for concurrent shutdown.
- Preserved server object names in error diagnostics and indexed regression cases against PostgreSQL and pgJDBC.
- Added connect and query deadlines, verified cancel requests, session-scoped prepared statement caching and streaming callbacks.
- Added UUID, date, timestamp, decimal, JSON and array bindings and scanning.
- Buffered transport reads and result storage, added a 256-thread workload and a three-driver benchmark.
- Added reproducible protocol input tests, interrupted-response fixtures, sanitizer support and a configurable TLS soak workload.
- Reject incomplete query cycles, truncated SASL mechanism lists and invalid error frames before session reuse.
- Added a standalone connection-string parser, environment defaults, named services, startup options and password files, host failover and Unix-domain sockets on POSIX.
- Added direct TLS with ALPN on PostgreSQL 17+, authentication method policies and both server bytea output formats.
- Added SCRAM password normalization, an optional OpenSSL 3 client for channel binding and client certificates, and opt-in legacy password methods over verified TLS.
- Added extended metadata and diagnostics, notice handlers, parameter tracking, notifications, explicit prepared statements, paged portals, simple scripts, batches and pipelines.
- Added opt-in protocol 3.2 negotiation with variable-length cancellation keys.
- Added binary parameters and results including multidimensional arrays, exact numeric, OIDs, time and interval values, streaming COPY, incremental binary COPY framing, a shared async event loop with reusable workers for blocking calls and callbacks, and transaction-scoped large objects.
- Added reusable UTF-8 identifier and literal quoting and binary row streaming.
- Added a libpq differential suite and five more Odin, libpq and pgx benchmark workloads.
