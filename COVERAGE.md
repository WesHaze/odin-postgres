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

## Behavioral test matrix

The runner compares Odin's JSON results to this table for every suite it runs. It fails on missing, extra or failed tests and enables failure on tracked memory errors. CI logs the names for each run. See the [offline tests](tests/protocol_test.odin) and [Docker tests](tests/integration/client_test.odin).

| Suite | Test | Implementation | Behavior checked |
| --- | --- | --- | --- |
| Offline | `wire_format` | [messages](protocol/messages.odin) | Type byte, size, NULL and empty values |
| Offline | `truncated_messages` | [messages](protocol/messages.odin) | Short integers, unterminated strings and negative sizes |
| Offline | `integer_boundaries` | [messages](protocol/messages.odin) | Signed 32-bit wire limits |
| Offline | `strict_mapping` | [mapping](client/mapping.odin) | Field order, overflow, NULL and cardinality |
| Offline | `ambiguous_columns` | [mapping](client/mapping.odin) | Duplicate and missing names preserve the original destination |
| Offline | `invalid_config` | [connection](client/connection.odin) | Invalid host and pool settings |
| Docker | `authentication` | [SCRAM](client/scram.odin) | Wrong hostname, wrong password SQLSTATE and plaintext login |
| Docker | `untrusted_certificate` | [transport](transport/socket.odin) | Empty trust store rejects the server |
| Docker | `parameter_round_trip` | [query](client/query.odin) | Verified TLS, SQL-like input, UTF-8, numeric precision, bytea, NULL and empty text |
| Docker | `statement_boundary` | [query](client/query.odin) | Extended protocol refuses a second statement and accepts the next query |
| Docker | `error_resynchronization` | [query](client/query.odin) | NUL rejection and 1,000 rows after a division error |
| Docker | `result_ownership` | [query](client/query.odin) | Data survives pool destruction |
| Docker | `transaction_outcomes` | [transaction](client/transaction.odin) | Committed DDL persists and rolled-back inserts disappear |
| Docker | `aborted_commit` | [transaction](client/transaction.odin) | Failed transaction cannot report successful commit |
| Docker | `statement_timeout` | [startup](client/connection.odin) | Server interrupts a sleeping query with SQLSTATE 57014 |
| Docker | `pool_capacity_and_reset` | [pool](client/pool.odin) | Wait timeout at capacity and cleared application name |
| Docker | `unfinished_lease` | [pool](client/pool.odin) | An open transaction causes discard |
| Docker | `backend_termination` | [pool](client/pool.odin) | Replacement after the server terminates a session |
| Docker | `failed_dial_releases_capacity` | [pool](client/pool.odin) | Two authentication failures leave no slots reserved |
| Docker | `tcp_contention` | [pool](client/pool.odin) | Eight callers share at most three TCP sessions |
| Docker | `tls_contention` | [pool](client/pool.odin) | Eight callers share at most three TLS sessions |
| Docker | `shutdown_with_waiter` | [pool](client/pool.odin) | Closing wakes a waiter and keeps the existing lease usable |
| Docker | `idle_eviction` | [pool](client/pool.odin) | Idle session expires on checkout |
| Docker | `lifetime_eviction` | [pool](client/pool.odin) | Old session expires on release |

## Remaining risks

These checks measure behavior. Line and branch coverage are unmeasured. There is no wire-level fuzzing, long-duration load test, race detector run or independent security review. Fault injection for partial writes, malformed authentication exchanges and connection loss during COMMIT remains open. See [architecture](ARCHITECTURE.md) for the ownership rules.
