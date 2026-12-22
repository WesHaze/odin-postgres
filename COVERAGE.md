# Protocol coverage

| Area | Implemented | Limits |
| --- | --- | --- |
| Transport | TCP, PostgreSQL SSLRequest, verified TLS with system or custom roots | Requires a server compatible with Odin core TLS. No Unix sockets or client certificates. |
| Startup | Protocol 3.0, UTF-8, optional connection and statement deadlines | One endpoint, no failover or connection URI parser |
| Authentication | SCRAM-SHA-256 and server trust mode | No SASLprep normalization, channel binding, MD5, cleartext or GSS. Use ASCII passwords for interoperability. SCRAM accepts 4,096 to 1,000,000 iterations. |
| Queries | Extended Parse, Bind, Describe, Execute and Sync, text formats, SQLSTATE | One statement per call. Supports named LRU caching, streaming and cancellation. No pipelining, COPY or async notifications. |
| Data | Text, signed integers, floats, bool, hex bytea, nullable cells and struct scanning | UUID, dates, timestamps, exact decimals, JSON and one-dimensional arrays use typed text codecs. Custom types use strings. No automatic binary codecs. |
| Transactions | Session pinning, commit, rollback and error recovery | Manage savepoints with SQL on the transaction |
| Pool | Bounded capacity, wait timeouts, lazy expiry, health checks, session reset and stats | No maintenance thread or automatic query retries |

A backend frame can carry at most 64 MiB of payload. Buffered queries enforce a 256 MiB budget for row payloads and cells, excluding allocator overhead and decoded copies. Bound large queries in SQL. Unsupported COPY responses or oversized results invalidate the connection.

A zero statement timeout leaves the server setting unchanged. Acquisition timeout covers capacity waits. Client connect and query deadlines are opt-in. The server may continue executing after a local timeout. Manual cancellation uses a second connection. A lost connection during commit can leave the outcome unknown.

## Upstream comparison

The source links in the matrix pin the reviewed revisions of [PostgreSQL](https://github.com/postgres/postgres/tree/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/test/modules/libpq_pipeline) and [pgJDBC](https://github.com/pgjdbc/pgjdbc/tree/60790d5fe6b1385aa0c5fa1b198ed8783a7e9c8a/pgjdbc/src/test/java/org/postgresql/test). Each new case checks the overlapping behavior through the Odin API. The comparison covers selected test suites and is not an exhaustive compatibility claim.

- **Already exercised** · [division errors](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/test/modules/libpq_pipeline/libpq_pipeline.c#L902), [statement cancellation SQLSTATE](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/test/modules/libpq_pipeline/libpq_pipeline.c#L152), transaction rollback and server identity checks.
- **Added from the comparison** · The linked rows below cover result metadata and tags, values, bind limits, transaction states, errors after partial results, diagnostics, savepoints and isolation.
- **Partial equivalents** · Pipeline tests use synchronous execution here. Upstream array, decimal and date cases exercise text. Additional round trips check typed values. Binary streams use a buffered bytea value. Warnings are drained without a callback. The parameter limit uses one Bind message without JDBC batch rewriting.
- **Requires new functionality** · [Pipeline mode](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/test/modules/libpq_pipeline/libpq_pipeline.c#L1648), [URI parsing](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/test/libpq_uri_regress.c), [SASLprep](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/test/authentication/t/002_saslprep.pl#L71), asynchronous pipelines and URI-based failover require more work.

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
| Docker | `field_type_oids` | [values](tests/integration/values_test.odin) | Check field count, aliases and type OIDs even when no rows match · [libpq](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/test/modules/libpq_pipeline/libpq_pipeline.c#L1258) |
| Docker | `empty_query` | [values](tests/integration/values_test.odin) | An empty statement yields no data and leaves the session ready · [Statement](https://github.com/pgjdbc/pgjdbc/blob/60790d5fe6b1385aa0c5fa1b198ed8783a7e9c8a/pgjdbc/src/test/java/org/postgresql/test/jdbc2/StatementTest.java#L149) |
| Docker | `command_counts` | [values](tests/integration/values_test.odin) | Validate DDL, CTAS, INSERT, UPDATE, DELETE and zero matches · [Statement](https://github.com/pgjdbc/pgjdbc/blob/60790d5fe6b1385aa0c5fa1b198ed8783a7e9c8a/pgjdbc/src/test/java/org/postgresql/test/jdbc2/StatementTest.java#L157) |
| Docker | `quoted_placeholders` | [values](tests/integration/values_test.odin) | Ignore parameter-like text and semicolons inside dollar quotes and comments · [PreparedStatement](https://github.com/pgjdbc/pgjdbc/blob/60790d5fe6b1385aa0c5fa1b198ed8783a7e9c8a/pgjdbc/src/test/java/org/postgresql/test/jdbc2/PreparedStatementTest.java#L634) |
| Docker | `trailing_spaces` | [values](tests/integration/values_test.odin) | Preserve whitespace across text, varchar and fixed-width character values · [PreparedStatement](https://github.com/pgjdbc/pgjdbc/blob/60790d5fe6b1385aa0c5fa1b198ed8783a7e9c8a/pgjdbc/src/test/java/org/postgresql/test/jdbc2/PreparedStatementTest.java#L450) |
| Docker | `null_rebinding` | [values](tests/integration/values_test.odin) | Reuse SQL with NULL, empty text and a nonempty value · [PreparedStatement](https://github.com/pgjdbc/pgjdbc/blob/60790d5fe6b1385aa0c5fa1b198ed8783a7e9c8a/pgjdbc/src/test/java/org/postgresql/test/jdbc2/PreparedStatementTest.java#L493) |
| Docker | `alternating_parameter_types` | [values](tests/integration/values_test.odin) | Reuse one statement with different Odin values and no stale binding · [PreparedStatement](https://github.com/pgjdbc/pgjdbc/blob/60790d5fe6b1385aa0c5fa1b198ed8783a7e9c8a/pgjdbc/src/test/java/org/postgresql/test/jdbc2/PreparedStatementTest.java#L1822) |
| Docker | `boolean_values` | [values](tests/integration/values_test.odin) | Both boolean values bind and scan correctly · [ResultSet](https://github.com/pgjdbc/pgjdbc/blob/60790d5fe6b1385aa0c5fa1b198ed8783a7e9c8a/pgjdbc/src/test/java/org/postgresql/test/jdbc2/ResultSetTest.java#L343) |
| Docker | `signed_limits` | [values](tests/integration/values_test.odin) | Round trip signed minima and maxima and reject text outside i64 · [ResultSet](https://github.com/pgjdbc/pgjdbc/blob/60790d5fe6b1385aa0c5fa1b198ed8783a7e9c8a/pgjdbc/src/test/java/org/postgresql/test/jdbc2/ResultSetTest.java#L648) |
| Docker | `special_floats` | [values](tests/integration/values_test.odin) | NaN and positive and negative infinity for float4 and float8 · [PreparedStatement](https://github.com/pgjdbc/pgjdbc/blob/60790d5fe6b1385aa0c5fa1b198ed8783a7e9c8a/pgjdbc/src/test/java/org/postgresql/test/jdbc2/PreparedStatementTest.java#L930) |
| Docker | `bytea_boundaries` | [values](tests/integration/values_test.odin) | Empty bytea and a payload spanning several TLS records · [PreparedStatement](https://github.com/pgjdbc/pgjdbc/blob/60790d5fe6b1385aa0c5fa1b198ed8783a7e9c8a/pgjdbc/src/test/java/org/postgresql/test/jdbc2/PreparedStatementTest.java#L136) |
| Docker | `date_text` | [values](tests/integration/values_test.odin) | Leap day and infinite dates through the text interface · [Date](https://github.com/pgjdbc/pgjdbc/blob/60790d5fe6b1385aa0c5fa1b198ed8783a7e9c8a/pgjdbc/src/test/java/org/postgresql/test/jdbc2/DateTest.java#L88) |
| Docker | `array_text` | [values](tests/integration/values_test.odin) | Distinguish NULL elements, literal NULL and embedded commas in text arrays · [Array](https://github.com/pgjdbc/pgjdbc/blob/60790d5fe6b1385aa0c5fa1b198ed8783a7e9c8a/pgjdbc/src/test/java/org/postgresql/test/jdbc2/ArrayTest.java#L479) |
| Docker | `transaction_states` | [session](tests/integration/session_test.odin) | Follow ReadyForQuery from idle to open to failed and back to idle · [TransactionState](https://github.com/pgjdbc/pgjdbc/blob/60790d5fe6b1385aa0c5fa1b198ed8783a7e9c8a/pgjdbc/src/test/java/org/postgresql/test/jdbc2/TransactionStateTest.java#L135) |
| Docker | `savepoint_recovery` | [session](tests/integration/session_test.odin) | Recover from an error and reuse the same savepoint twice · [Jdbc3Savepoint](https://github.com/pgjdbc/pgjdbc/blob/60790d5fe6b1385aa0c5fa1b198ed8783a7e9c8a/pgjdbc/src/test/java/org/postgresql/test/jdbc3/Jdbc3SavepointTest.java#L155) |
| Docker | `invalid_savepoint` | [session](tests/integration/session_test.odin) | Reject missing savepoints and roll back cleanly · [Jdbc3Savepoint](https://github.com/pgjdbc/pgjdbc/blob/60790d5fe6b1385aa0c5fa1b198ed8783a7e9c8a/pgjdbc/src/test/java/org/postgresql/test/jdbc3/Jdbc3SavepointTest.java#L209) |
| Docker | `constraint_sqlstates` | [session](tests/integration/session_test.odin) | Unique, NOT NULL, check and foreign-key SQLSTATEs with recovery · [ServerError](https://github.com/pgjdbc/pgjdbc/blob/60790d5fe6b1385aa0c5fa1b198ed8783a7e9c8a/pgjdbc/src/test/java/org/postgresql/test/jdbc2/ServerErrorTest.java#L58) |
| Docker | `server_column_error` | [session](tests/integration/session_test.odin) | NOT NULL error retains schema, table and column across queries · [ServerError](https://github.com/pgjdbc/pgjdbc/blob/60790d5fe6b1385aa0c5fa1b198ed8783a7e9c8a/pgjdbc/src/test/java/org/postgresql/test/jdbc2/ServerErrorTest.java#L77) |
| Docker | `notice_drain` | [session](tests/integration/session_test.odin) | A PostgreSQL warning does not contaminate the next result · [Statement](https://github.com/pgjdbc/pgjdbc/blob/60790d5fe6b1385aa0c5fa1b198ed8783a7e9c8a/pgjdbc/src/test/java/org/postgresql/test/jdbc2/StatementTest.java#L480) |
| Docker | `partial_row_error` | [session](tests/integration/session_test.odin) | Discard partially received rows on error and resynchronize · [libpq](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/test/modules/libpq_pipeline/libpq_pipeline.c#L885) |
| Docker | `transaction_tags` | [session](tests/integration/session_test.odin) | Verify exact command tags and affected row count through commit · [libpq](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/test/modules/libpq_pipeline/libpq_pipeline.c#L1112) |
| Docker | `untyped_parameter` | [session](tests/integration/session_test.odin) | Server resolves an unconstrained parameter as text · [libpq](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/test/modules/libpq_pipeline/libpq_pipeline.c#L1651) |
| Docker | `series_cardinality` | [session](tests/integration/session_test.odin) | Zero, one and many rows with an inclusive bound · [libpq](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/test/modules/libpq_pipeline/libpq_pipeline.c#L1711) |
| Docker | `domain_diagnostics` | [session](tests/integration/session_test.odin) | Domain name and constraint survive a validation failure · [ServerError](https://github.com/pgjdbc/pgjdbc/blob/60790d5fe6b1385aa0c5fa1b198ed8783a7e9c8a/pgjdbc/src/test/java/org/postgresql/test/jdbc2/ServerErrorTest.java#L94) |
| Docker | `transaction_isolation` | [session](tests/integration/session_test.odin) | Transaction-local isolation level is restored after rollback · [Connection](https://github.com/pgjdbc/pgjdbc/blob/60790d5fe6b1385aa0c5fa1b198ed8783a7e9c8a/pgjdbc/src/test/java/org/postgresql/test/jdbc2/ConnectionTest.java#L431) |
| Docker | `read_only_transaction` | [session](tests/integration/session_test.odin) | Read-only mode rejects DDL and recovers after rollback · [Connection](https://github.com/pgjdbc/pgjdbc/blob/60790d5fe6b1385aa0c5fa1b198ed8783a7e9c8a/pgjdbc/src/test/java/org/postgresql/test/jdbc2/ConnectionTest.java#L313) |
| Docker | `numeric_text_precision` | [session](tests/integration/session_test.odin) | Retain decimal digits and scale without converting to floating point · [PreparedStatement](https://github.com/pgjdbc/pgjdbc/blob/60790d5fe6b1385aa0c5fa1b198ed8783a7e9c8a/pgjdbc/src/test/java/org/postgresql/test/jdbc2/PreparedStatementTest.java#L739) |
| Docker | `parameter_count_limit` | [session](tests/integration/session_test.odin) | 65,535 binds accepted and 65,536 rejected locally · [BatchedInsertReWriteEnabled](https://github.com/pgjdbc/pgjdbc/blob/60790d5fe6b1385aa0c5fa1b198ed8783a7e9c8a/pgjdbc/src/test/java/org/postgresql/test/jdbc2/BatchedInsertReWriteEnabledTest.java#L413) |
| Offline | `invalid_ports` | [connection](client/connection.odin) | Reject out-of-range port numbers before dialing · [Driver](https://github.com/pgjdbc/pgjdbc/blob/60790d5fe6b1385aa0c5fa1b198ed8783a7e9c8a/pgjdbc/src/test/java/org/postgresql/test/jdbc2/DriverTest.java#L317) |
| Docker | `server_major` | [workloads](tests/integration/workloads_test.odin) | The actual server major matches the requested container |
| Docker | `indexed_range` | [workloads](tests/integration/workloads_test.odin) | Decode 1,000 ordered account records across message boundaries |
| Docker | `returning_and_rollback` | [workloads](tests/integration/workloads_test.odin) | UPDATE RETURNING count and value, followed by rollback |
| Docker | `large_utf8_text` | [workloads](tests/integration/workloads_test.odin) | Preserve multi-byte text and byte counts beyond 64 KiB |
| Docker | `json_uuid` | [workloads](tests/integration/workloads_test.odin) | Bind a JSON document and UUID and check typed metadata |
| Docker | `pooled_session_objects` | [workloads](tests/integration/workloads_test.odin) | Clear prepared statements and temp objects on the same backend |
| Docker | `startup_deadline` | [implementation](transport/deadline.odin) | Silent startup peer is cut off |
| Docker | `query_deadline` | [implementation](transport/deadline.odin) | TLS deadline discards a blocked connection and replaces it |
| Docker | `cancel_tcp` | [implementation](client/cancel.odin) | Cancel an active backend and reuse its session |
| Docker | `cancel_tls` | [implementation](client/cancel.odin) | Cancel over verified TLS and reuse the session |
| Docker | `pool_stress` | [implementation](client/pool.odin) | 256 threads complete 2,048 leases with at most eight sessions |
| Docker | `stream_many` | [implementation](client/stream.odin) | Stream 100,000 ordered rows with NULL cells |
| Docker | `stream_drain` | [implementation](client/stream.odin) | Early callback exit drains the portal and surfaces late SQL errors |
| Docker | `late_cancel` | [implementation](client/cancel.odin) | Retire an ambiguously cancelled session |
| Docker | `statement_lru` | [implementation](client/cache.odin) | Server plan usage, LRU eviction and DEALLOCATE ALL |
| Docker | `plan_invalidation` | [implementation](client/cache.odin) | Surface a stale result shape and reparse on the next call |
| Docker | `cache_session_boundary` | [implementation](client/cache.odin) | Discard prepared statements across leases |
| Docker | `native_scalars` | [implementation](client/types.odin) | UUID, exact decimal scale and JSONB |
| Docker | `native_temporal` | [implementation](client/types.odin) | Leap date, timestamp, fractional seconds and non-hour time zone |
| Docker | `native_arrays` | [implementation](client/types.odin) | Integer and text arrays with escapes, NULLs and empty lists |
| Docker | `invalid_native_values` | [implementation](client/types.odin) | Reject invalid dates, JSON, decimals, lossy time and unsupported arrays |
| Offline | `generated_headers` | [implementation](protocol/messages.odin) | Frame lengths and boundary values |
| Offline | `generated_fields` | [implementation](protocol/messages.odin) | NULL, invalid lengths, truncated values and sticky failures |
| Offline | `generated_columns` | [implementation](protocol/messages.odin) | Generated column metadata, invalid formats and missing terminators |
| Offline | `startup_list_termination` | [implementation](client/scram.odin) | Require complete SASL mechanism list |
| Offline | `incomplete_exchange` | [implementation](client/query.odin) | Reject truncated replies, missing completion or invalid error metadata |
| Offline | `commit_disconnect` | [implementation](client/transaction.odin) | Drop connection after receiving COMMIT and check lease disposal |
| Offline | `fragmented_frames` | [implementation](transport/socket.odin) | Reassemble responses written one byte at a time |

## Deadline, cache and stream references

The driver uses the [PostgreSQL message flow](https://www.postgresql.org/docs/19/protocol-flow.html) and protocol 3.0 BackendKeyData. Review references include [libpq connection timing](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-connect.c), [libpq cancellation](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-cancel.c#L242), [libpq result processing](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-exec.c#L2079), [pgconn cancellation races](https://github.com/jackc/pgx/blob/v5.13.0/pgconn/pgconn.go#L3190), [pgx invalidation](https://github.com/jackc/pgx/blob/v5.13.0/conn.go#L1455), [pgconn drain tests](https://github.com/jackc/pgx/blob/v5.13.0/pgconn/pgconn_test.go#L4756) and [pgx cache tests](https://github.com/jackc/pgx/blob/v5.13.0/conn_test.go#L1762). The native client has no runtime dependency on these projects.

## Reliability checks

The [generated parser tests](tests/fuzz_test.odin) use a reproducible seed. The [loopback peer](tests/peer_test.odin) fragments or truncates responses without contacting a database. The [soak workload](tests/soak/main.odin) runs 24 workers over six verified TLS sessions, forces turnover every 15 seconds and verifies lease accounting, progress and reset behavior. See [running the checks](CONTRIBUTING.md).

## Remaining risks

These checks measure behavior. Line and branch coverage are unmeasured. The deterministic parser campaign covers frame sizes, field lengths and column metadata. It does not cover every server message or replace coverage-guided fuzzing. The loopback peer tests interrupted COMMIT, truncated frames and authentication framing. A five-minute run exercises pool churn. Multi-hour runs, stalled writes, wider network fault testing and independent security review remain open. See [architecture](ARCHITECTURE.md) for the ownership rules.
