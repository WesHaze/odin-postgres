# Protocol coverage

| Area | Implemented | Limits |
| --- | --- | --- |
| Connections | Keyword strings, PostgreSQL URIs, PG environment, named services, passfiles, host lists, numeric addresses, target session attributes | [Supported options](conninfo/README.md) only. No LDAP. System-wide services require `PGSYSCONFDIR`. Empty host entries use localhost. |
| Transport | TCP, Unix-domain sockets on POSIX, PostgreSQL SSLRequest or direct TLS with ALPN, verified TLS with system or custom roots | Local sockets require explicit TLS disablement. Presenting a client certificate requires the optional [OpenSSL 3 adapter](transport/openssl/README.md). |
| Startup | Protocol 3.0 and 3.2, variable-length cancellation keys, UTF-8, per-host connect deadline, statement and query timeouts | Defaults to 3.0. Request 3.2 explicitly. |
| Authentication | Authentication policy, trust, SCRAM-SHA-256 with SASLprep, SCRAM-SHA-256-PLUS and client certificates with OpenSSL, opt-in password and legacy MD5 over TLS | SCRAM accepts 4,096 to 1,000,000 iterations. No GSS, SSPI or OAuth. |
| Queries | Extended and simple protocol, named statements, paged portals, LRU caching, streaming, cancellation, batches, pipeline Sync boundaries | Bind uses a single statement. Simple scripts take trusted SQL. Resumable portals require a transaction. |
| Bulk transfer | Streaming COPY FROM STDIN and TO STDOUT, text, CSV and binary, transaction-bound large objects | Use the COPY methods. COPY BOTH and replication are unsupported. |
| [Nonblocking sockets](async/README.md#nonblocking-sockets) | Connect, authenticate, query, cancel and poll multiple sessions on one thread | Single numeric TCP endpoint or POSIX local socket. TLS requires OpenSSL 3. |
| Events | Parameter status, notice callbacks, queued notifications and blocking waits | Queue limit of 1,024 notifications per connection. |
| Results | Column origin, type and format, command tags, SQLSTATE, diagnostic fields, text and binary parameters and results | [Typed codecs](codec/README.md) cover selected types. Text arrays use one dimension. Binary arrays support up to six. Diagnostic text has bounded inline storage. |
| Transactions and pooling | Session pinning, commit, rollback, reset, wait timeouts, lazy expiry, health checks and stats | Use SQL for savepoints. No background pool maintenance or automatic query retries. |

The frame payload limit is 64 MiB. Buffered queries charge column metadata, tags, row bytes and cell storage against a 256 MiB budget. Pipeline and simple-query results share that budget, including outcome records. Block slack, allocator overhead and decoded copies can add memory. A pipeline accepts at most 65,535 commands and limits serialized requests to approximately 128 MiB. Bound large results in SQL or use streaming. Oversized responses, malformed messages and unsupported COPY modes retire the connection.

A zero statement timeout leaves the server setting unchanged. Acquisition timeout covers capacity waits. Connect and query deadlines are opt-in. Server work may continue after a client timeout. Cancellation uses a second connection. A lost connection during commit can leave the outcome unknown.

## Remaining libpq work

These are the main known gaps. The [differential suite](tests/differential/README.md) checks selected behavior against libpq 19. A complete inventory of public libpq functions and connection options is still open.

| Area | Work left | How to verify it |
| --- | --- | --- |
| Nonblocking I/O | Expose caller-driven polling for COPY, streams and endpoint selection. | Compare readiness, partial writes, cancellation and result order with libpq. |
| Replication | Add replication startup and bidirectional COPY BOTH. The current COPY API transfers in one direction at a time. | Stream changes from a disposable cluster, acknowledge progress, reconnect and verify the resume position. |
| Authentication | Add GSSAPI, Windows SSPI and OAuth. Keep each provider independent of the query code. | Test successful login, rejection and method restrictions against configured servers with both clients. |
| Connection options | Add LDAP service lookup and inventory options missing from [conninfo](conninfo/README.md). Document intentional differences such as always verifying the server when TLS is enabled. | Compare resolved options, precedence and failure behavior with libpq using isolated fixtures. |

For each area, link the relevant PostgreSQL C implementation and regression case in the [source map](#upstream-comparison). Track longer stress tests, network faults and security review separately under [remaining risks](#remaining-risks).

## Upstream comparison

[Run the differential suite](tests/differential/README.md) to compare native Odin and libpq against the same PostgreSQL 19 server. It checks URI fields, services, protocol versions, text and binary values, metadata, NULLs, binding, quoting, COPY, pipeline errors and recovery, prepared statements, portals, scripts, events, cancellation, Unix sockets and diagnostics. The [benchmark](benchmarks/README.md) also compares result checksums with pgx. Both harnesses link libpq separately from the driver.

The following source map pins PostgreSQL's C implementation and regression fixtures. The Odin tests adapt their behavior to the public API. The matrix below also links selected [pgJDBC cases](https://github.com/pgjdbc/pgjdbc/tree/60790d5fe6b1385aa0c5fa1b198ed8783a7e9c8a/pgjdbc/src/test/java/org/postgresql/test). Coverage is selective.

| Odin regression | PostgreSQL reference | Behavior |
| --- | --- | --- |
| [Negotiation and authentication policy](tests/integration/negotiation_test.odin) | [Direct TLS](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-connect.c#L1830), [ALPN](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-secure-openssl.c#L1516), [method lists](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-connect.c#L1484), [challenge checks](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-auth.c#L937) | Enforce method lists and direct TLS on the original and cancellation sockets |
| [Binary arrays](tests/integration/array_test.odin) | [array_recv](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/backend/utils/adt/arrayfuncs.c#L1270), [bounds](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/backend/utils/adt/arrayutils.c#L127), [array fixtures](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/test/regress/sql/arrays.sql#L125) | Preserve signed lower bounds and NULL elements in row-major order, validate sizes and compare with array_send |
| [Text codecs](tests/text_test.odin) and [C comparisons](tests/differential/results.odin) | [Array token rules](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/backend/utils/adt/arrayfuncs.c#L795), [PQunescapeBytea](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-exec.c#L4673) | Treat escaped NULL as text and compare all 256 bytes with both server output formats |
| [Connection strings](tests/conninfo_test.odin) | [URI helper](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/test/libpq_uri_regress.c#L33), [fixtures](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/t/001_uri.pl#L109), [URI parsing](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-connect.c#L6856), [passfiles](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-connect.c#L7955) | Decode after splitting, bracketed hosts, port placeholders and first matching password |
| [Services](tests/service_test.odin) | [Service precedence](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-connect.c#L6041) | Select a named group and preserve explicit overrides |
| [Version and keys](tests/version_test.odin) and [live cancel](tests/integration/version_test.odin) | [Version selection](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-connect.c#L2124), [downgrade validation](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-protocol3.c#L1444), [key lengths](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-protocol3.c#L1585), [cancel packet](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-cancel.c#L472) | Default 3.0, opt in to 3.2 and preserve the full secret when cancelling |
| [Quoting](tests/quote_test.odin) | [Identifier and literal escaping](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-exec.c#L4287) | UTF-8, quote doubling and escape-string prefixes |
| [SCRAM transcript](tests/scram_test.odin) | [State transitions](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-auth-scram.c#L209), [RFC 7677](https://www.rfc-editor.org/rfc/rfc7677#section-3) | Check an independent proof and signature and reject out-of-order messages |
| [Exact decimal](tests/integration/numeric_test.odin) | [Binary input](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/backend/utils/adt/numeric.c#L1083), [binary output](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/backend/utils/adt/numeric.c#L1168) | Compare canonical text and bytes for scale, exponents, NaN and signed infinities |
| [Time and interval](tests/integration/time_test.odin) | [Time](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/backend/utils/adt/date.c#L1652), [time with zone](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/backend/utils/adt/date.c#L2490), [interval](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/backend/utils/adt/timestamp.c#L1023), [OID](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/backend/utils/adt/oid.c#L71) | Check 24:00, offset direction, mixed signs and unsigned OIDs |
| [Portals](tests/integration/portal_test.odin) | [Bind](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/backend/tcop/postgres.c#L1675), [Execute](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/backend/tcop/postgres.c#L2168), [describe](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-exec.c#L2491), [close](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-exec.c#L2556) | Resume suspended pages and preserve column formats and statement names |
| [Failover](tests/integration/config_test.odin) | [Target selection](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-connect.c#L4402) | Keep the TLS name when dialing an address, check primary or standby and retry for prefer-standby |
| [Authentication](tests/integration/auth_test.odin) and [SASLprep](tests/saslprep_test.odin) | [Mechanism choice](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-auth.c#L489), [SCRAM header](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-auth-scram.c#L396), [certificate digest](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-secure-openssl.c#L398), [Unicode normalization](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/common/saslprep.c#L1047) | Require binding, disable binding, normalize passwords and reject mismatched certificates |
| [Metadata and events](tests/integration/events_test.odin) | [Columns](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-protocol3.c#L519), [diagnostics](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-protocol3.c#L899), [parameter status](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-protocol3.c#L1554), [notifications](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-protocol3.c#L1649) | Preserve origin fields and SQLSTATE, handle out-of-band messages between responses |
| [Pipelines and prepared statements](tests/integration/commands_test.odin) | [Building commands](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-exec.c#L1774), [multiple groups](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/test/modules/libpq_pipeline/libpq_pipeline.c#L568), [abort](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/test/modules/libpq_pipeline/libpq_pipeline.c#L729), [partial rows](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/test/modules/libpq_pipeline/libpq_pipeline.c#L885), [prepared execution](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/test/modules/libpq_pipeline/libpq_pipeline.c#L1229) | Preserve ordering, skip until Sync, discard partial buffered results and recover |
| [COPY](tests/integration/copy_test.odin) and [binary data](tests/integration/binary_test.odin) | [COPY end](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-exec.c#L2766), [COPY input](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/backend/commands/copyfromparse.c#L326), [binary header](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/backend/commands/copyto.c#L480) | Fragment fields, recover from CopyFail and compare bytes with server send functions |
| [Large objects](tests/integration/largeobject_test.odin) | [Descriptor lifecycle](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-lobj.c#L55), [64-bit seek](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-lobj.c#L383) | Binary reads and writes, sparse seek, truncate and reject a stale descriptor |
| [Async operations](tests/integration/async_test.odin) | [Pipeline cancellation](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/test/modules/libpq_pipeline/libpq_pipeline.c#L295), [result collection](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-exec.c#L2079) | Multiplex work on a shared loop, cancel and reuse a synchronized session |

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
| Docker | `authentication` | [SCRAM](client/scram.odin) | Optional TLS 1.3 client certificate request, wrong hostname, wrong password SQLSTATE and plaintext login |
| Docker | `untrusted_certificate` | [transport](transport/socket.odin) | Empty trust store rejects the server |
| Docker | `parameter_round_trip` | [query](client/query.odin) | Verified TLS, SQL-like input, UTF-8, numeric precision, bytea, NULL and empty text |
| Docker | `statement_boundary` | [query](client/query.odin) | Extended protocol refuses a second statement and accepts the next query |
| Docker | `error_resynchronization` | [exchange](client/exchange.odin) | NUL rejection and 1,000 rows after a division error |
| Docker | `result_ownership` | [result](client/result.odin) | Data survives pool destruction |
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
| Docker | `bytea_boundaries` | [values](tests/integration/values_test.odin) | Hex and escape bytea including empty values and payloads spanning several TLS records · [PreparedStatement](https://github.com/pgjdbc/pgjdbc/blob/60790d5fe6b1385aa0c5fa1b198ed8783a7e9c8a/pgjdbc/src/test/java/org/postgresql/test/jdbc2/PreparedStatementTest.java#L136) |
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
| Offline | `incomplete_exchange` | [exchange](client/exchange.odin) | Reject truncated replies, invalid diagnostics and malformed discarded rows before reuse |
| Offline | `commit_disconnect` | [implementation](client/transaction.odin) | Drop connection after receiving COMMIT and check lease disposal |
| Offline | `fragmented_frames` | [implementation](transport/socket.odin) | Reassemble responses written one byte at a time |
| Offline | `nonblocking_frames` | [client](client/nonblocking.odin) | Fragmented header and payload, exclusive ownership and timeout |
| Offline | `nonblocking_backpressure` | [transport](transport/nonblocking.odin) | Withhold reads until Would_Block, resume and verify every byte |
| Offline | `stalled_write` | [implementation](transport/deadline.odin) | A paused peer cannot indefinitely block a parameter send |
| Offline | `connection_strings` | [parse](conninfo/parse.odin) | Quoted fields, URI escapes, IPv6, host lists and invalid options |
| Offline | `password_matching` | [password](conninfo/password.odin) | First match, wildcards, escaping and CRLF |
| Offline | `connection_addresses` | [parse](conninfo/parse.odin) | Host address and port alignment |
| Offline | `password_file_loading` | [password](conninfo/password.odin) | File loading and password precedence |
| Docker | `connection_failover` | [config](client/config.odin) | Host order, host identity and session targeting |
| Docker | `copy_stream` | [copy](client/copy.odin) | Split text rows, NULL, abort, direction mismatch, error drain and reuse |
| Offline | `binary_arrays` | [codec](codec/codec.odin) | Nullable text and bigint array encoding |
| Offline | `binary_scalars` | [codec](codec/codec.odin) | Binary values and invalid lengths |
| Offline | `binary_copy_chunks` | [copybin](copybin/copybin.odin) | Fragmented binary COPY rows and header |
| Docker | `binary_postgres_send` | [codec](codec/codec.odin) | Wire agreement with PostgreSQL binary send functions |
| Offline | `saslprep_examples` | [prepare](saslprep/prepare.odin) | Unicode 3.2 normalization and mapping |
| Offline | `saslprep_rejections` | [prepare](saslprep/prepare.odin) | Prohibited characters and bidirectional text |
| Offline | `saslprep_ascii` | [prepare](saslprep/prepare.odin) | ASCII normalization and ownership |
| Docker | `binary_query_copy` | [binary](client/binary.odin) | Binary binds, results and COPY round trip |
| Docker | `pipeline_sync` | [pipeline](client/pipeline.odin) | Skip through Sync, rollback and independent batch recovery |
| Docker | `pipeline_windows` | [pipeline](client/pipeline.odin) | Flush boundaries, large request and skipped work |
| Docker | `explicit_statements` | [prepared](client/prepared.odin) | Describe, execute, duplicate and close |
| Docker | `simple_results` | [pipeline](client/pipeline.odin) | Multiple results, empty query and late SQL error |
| Offline | `binary_validation_allocator` | [codec](codec/codec.odin) | Allocation and malformed payload checks |
| Offline | `binary_time_boundaries` | [codec](codec/codec.odin) | Pre-epoch time values and rejection of infinities |
| Docker | `large_object_round_trip` | [largeobject](largeobject/largeobject.odin) | Transaction-scoped reads, writes, seeks, truncation and unlink |
| Docker | `server_events` | [events](client/events.odin) | Notices, parameters, verbose errors and complete field metadata |
| Docker | `async_notifications` | [notify](client/notify.odin) | Quoted channels, TLS wait timeout, queued and live delivery |
| Docker | `openssl_channel_binding` | [session](transport/openssl/session.odin) | Root file, expected hostname, channel binding and cancellation |
| Docker | `password_methods` | [scram](client/scram.odin) | Opt-in password methods on verified TLS and SCRAM normalization |
| mTLS | `client_certificate` | [OpenSSL](transport/openssl/session.odin) | Certificate-only login, rejection without a certificate and binding requirement |
| Docker | `nonblocking_sessions` | [readiness](client/nonblocking.odin) | Multiplex plaintext and verified TLS sessions, cancel and reuse after Sync |
| Docker | `async_operations` | [operation](async/operation.odin) | Non-blocking TLS connect, query, cancellation, polling and pipeline reuse |
| Docker | `shared_async_loop` | [loop](async/loop.odin) | Wake a sleeping poller, finish cached queries on a second connection and cancel the first |
| Docker | `exchange_leases` | [lease](client/lease.odin) | Pool and transaction ownership across binary, COPY and pipeline calls |
| Docker | `deferred_pipeline_error` | [pipeline](client/pipeline.odin) | Constraint failure during Sync and next-group recovery |
| Offline | `diagnostic_bounds` | [metadata](protocol/metadata.odin) | Truncation flags, future fields and partial error frames |
| Offline | `copy_formats` | [frontend](protocol/frontend.odin) | COPY format codes, column counts and truncation |
| Docker | `copy_large_chunks` | [copy](client/copy.odin) | CSV rows spanning frames and late client abort rollback |
| Docker | `pipeline_cancellation` | [cancel](client/cancel.odin) | Cancellation in a group, Sync, subsequent success and safe session reuse |
| Offline | `scram_transcript` | [client](protocol/scram/client.odin) | RFC 7677 client proof and server signature vector |
| Offline | `scram_sequence` | [client](protocol/scram/client.odin) | SCRAM challenge validation, GS2 headers and message order |
| Offline | `binary_decimal` | [numeric](codec/numeric.odin) | Exact decimals, scale, exponents, special values and invalid binary groups |
| Docker | `numeric_wire` | [numeric](codec/numeric.odin) | Binary numeric parameters and scans compared with numeric_send and numeric_out |
| Offline | `protocol_negotiation` | [version](protocol/version.odin) | Version ranges and invalid negotiation replies |
| Offline | `backend_key_lengths` | [version](protocol/version.odin) | BackendKeyData bounds and byte-exact cancellation packets |
| Docker | `negotiated_cancel` | [connection](client/connection.odin) | Request 3.2, enforce a minimum, negotiate with older servers and cancel |
| Offline | `named_service` | [service](conninfo/service.odin) | Named services, explicit override precedence, malformed and missing groups |
| Offline | `binary_clock` | [time](codec/time.odin) | Binary time, UTC offset and interval bounds and OIDs |
| Docker | `time_interval_wire` | [time](codec/time.odin) | Compare time, timetz, OID and interval with backend binary output |
| Docker | `portal_pages` | [portal](client/portal.odin) | Describe a bound portal, resume binary pages, finish and close |
| Docker | `prepared_pipeline` | [prepared](client/prepared.odin) | Named statements in binary queries, exec and a pipeline with a failed command |
| Docker | `binary_stream` | [stream](client/stream.odin) | Binary callback, early stop and complete drain |
| Offline | `sql_quoting` | [quote](quote/quote.odin) | UTF-8 identifier and literal quoting including invalid inputs |
| Offline | `binary_copy_width` | [copybin](copybin/copybin.odin) | Wide binary COPY rows fragmented byte by byte, schema width and trailing input |
| Offline | `target_deadline` | [config](client/config.odin) | Bound a fallback target-session probe by the remaining connect timeout |
| Docker | `notification_worker` | [operation](async/operation.odin) | Timeout followed by delivery and ownership transfer on the shared loop |
| Docker | `worker_transfers` | [requests](async/requests.odin) | Worker COPY callbacks, early row stop, named binary execution and script ownership |
| Offline | `text_arrays` | [array](codec/array.odin) | Quoted, escaped and whitespace-delimited array elements and rollback on invalid input |
| Offline | `text_scalars` | [text](codec/text.odin) | Fractional timestamp and offset precision, invalid dates and decimal syntax |
| Offline | `bytea_formats` | [bytea](codec/bytea.odin) | Hex, octal, backslash, empty and malformed bytea values |
| Offline | `auth_options` | [auth](conninfo/auth.odin) | Authentication allowlists and exclusions, duplicates and TLS negotiation options |
| Docker | `direct_tls` | [socket](transport/socket.odin) | Direct PostgreSQL ALPN, cancellation and peer verification with core TLS and OpenSSL |
| Docker | `require_auth` | [scram](client/scram.odin) | Require or reject SCRAM, password and MD5 challenges without implicit legacy opt-in |
| Offline | `array_dimensions` | [binary_array](codec/binary_array.odin) | Dimensions, non-default bounds, NULLs, shape overflow, mixed OIDs and truncated fields |
| Docker | `binary_matrix` | [binary_array](codec/binary_array.odin) | Compare zero-based two-dimensional binary array values with array_send and SQL subscripts |

## Deadline, cache and stream references

The driver uses the [PostgreSQL message flow](https://www.postgresql.org/docs/19/protocol-flow.html) and [protocol 3.0 and 3.2 BackendKeyData](https://www.postgresql.org/docs/current/protocol-message-formats.html#PROTOCOL-MESSAGE-FORMATS-BACKENDKEYDATA). Review references include [libpq connection timing](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-connect.c), [libpq cancellation](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-cancel.c#L242), [libpq result processing](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-exec.c#L2079), [pgconn cancellation races](https://github.com/jackc/pgx/blob/v5.13.0/pgconn/pgconn.go#L3190), [pgx invalidation](https://github.com/jackc/pgx/blob/v5.13.0/conn.go#L1455), [pgconn drain tests](https://github.com/jackc/pgx/blob/v5.13.0/pgconn/pgconn_test.go#L4756) and [pgx cache tests](https://github.com/jackc/pgx/blob/v5.13.0/conn_test.go#L1762). The native client has no runtime dependency on these projects.

## Reliability checks

The [generated parser tests](tests/fuzz_test.odin) use a reproducible seed. The [loopback peer](tests/peer_test.odin) fragments or truncates responses without contacting a database. The [soak workload](tests/soak/main.odin) runs 24 workers over six verified TLS sessions, forces turnover every 15 seconds and verifies lease accounting, progress and reset behavior. The eleven workloads include SQL errors and recovery, streams, binary decimals, prepared queries, COPY, notifications, scripts and pipeline recovery. See [running the checks](CONTRIBUTING.md).

## Remaining risks

These checks measure behavior. Line and branch coverage are unmeasured. The deterministic parser campaign covers frame sizes, field lengths and column metadata. It does not cover every server message or replace coverage-guided fuzzing. The loopback peer tests interrupted COMMIT, truncated frames, stalled writes and authentication framing. A five-minute run exercises pool churn. Multi-hour runs, wider network fault testing and independent security review remain open. See [architecture](ARCHITECTURE.md) for the ownership rules.
