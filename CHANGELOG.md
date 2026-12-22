# Changelog

## Unreleased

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
