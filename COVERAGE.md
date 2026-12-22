# Protocol coverage

| Area | Implemented | Limits |
| --- | --- | --- |
| Transport | TCP, PostgreSQL SSLRequest, verified TLS with system or custom roots | Requires a server compatible with Odin core TLS. No Unix sockets or client certificates. |
| Startup | Protocol 3.0, UTF-8, optional statement timeout | One endpoint, no failover or connection URI parser |
| Authentication | SCRAM-SHA-256 and server trust mode | No SASLprep normalization, channel binding, MD5, cleartext or GSS. Use ASCII passwords for interoperability. SCRAM accepts 4,096 to 1,000,000 iterations. |
| Queries | Extended Parse, Bind, Describe, Execute and Sync, text formats, SQLSTATE | Single unnamed statement. No named statement cache, pipelining, COPY, async notifications or streaming. |
| Data | Text, signed integers, floats, bool, hex bytea, nullable cells and struct scanning | UUID, temporal, numeric, JSON, arrays and custom types use text. No automatic binary codecs. |
| Transactions | Session pinning, commit, rollback and error recovery | Manage savepoints with SQL on the transaction |
| Pool | Bounded capacity, wait timeouts, lazy expiry, health checks, session reset and stats | No maintenance thread or automatic query retries |

A backend frame can carry at most 64 MiB of payload. Buffered queries enforce a 256 MiB budget for row payloads and cells, excluding allocator overhead and decoded copies. Bound large queries in SQL. Unsupported COPY responses or oversized results invalidate the connection.

A zero statement timeout leaves the server setting unchanged. Acquisition timeout covers capacity waits. DNS, TCP, TLS and socket reads may block independently. There is no out-of-band cancellation. A lost connection during commit can leave the outcome unknown.

[Protocol tests](tests/protocol_test.odin) cover framing, truncated messages, mapping and invalid configuration. [Integration tests](tests/integration_test.odin) exercise authentication, TLS identity checks, binding, SQLSTATE recovery, session cleanup, transaction outcomes, statement timeout, backend termination and multi-thread contention.
