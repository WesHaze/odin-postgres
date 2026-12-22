# Changelog

## Unreleased

- Added native PostgreSQL protocol 3.0 connections, verified TLS and SCRAM-SHA-256.
- Added parameterized queries, owned results, struct scanning and pinned transactions.
- Added a bounded pool with session reset, timeouts and statistics.
- Added offline checks and PostgreSQL 16 and 18 Docker integration tests.
- Added separate pool close and destroy operations for concurrent shutdown.
- Preserved server object names in error diagnostics and indexed regression cases against PostgreSQL and pgJDBC.
