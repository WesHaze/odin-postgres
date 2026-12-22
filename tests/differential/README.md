# libpq differential suite

From the repository root, run `node scripts/differential.mjs` with Node.js 22 or newer and Docker. It builds a pinned PostgreSQL 19 image with a checksum-verified Odin compiler, starts a disposable cluster with SCRAM authentication and runs both clients against it. The container uses only loopback, with no published ports. The runner removes the container and cluster on exit.

The first build needs network access. Set `ODIN_LINUX_TAR` to the pinned compiler archive to skip the download. Alternatively, set `DIFF_IMAGE` to an existing compatible image with PostgreSQL 19, clang, `/odin/odin` and a linkable `libpq.so`. The caller controls the contents of that image. The suite and benchmark share the [test adapter](../libpq/bindings.odin) and [runner](../../scripts/comparison.mjs). No driver package links libpq.

The comparisons use [pinned PostgreSQL C sources and regression cases](../../COVERAGE.md#upstream-comparison). The two clients execute independently against the same server. A mismatch fails the process. The cases are grouped by [connections](connection.odin), [commands](commands.odin), [results](results.odin) and [COPY](copy.odin).

- URI options, host lists, percent decoding and rejected inputs
- Service-file precedence over environment defaults, explicit overrides and protocol 3.2
- Authentication allowlists and exclusions with SCRAM and local trust, including password-use reporting
- Text and binary rows, zero-based multidimensional arrays, column metadata, NULL and empty values, bound parameters, quoting and both bytea output formats
- COPY IN and OUT, pipeline abort and Sync, named statements and portal description and close
- Simple-query result order, session settings, notification order and Unix sockets
- Active and idle transaction status, server version, live cancellation through `PQcancelBlocking`, and reuse after SQLSTATE 57014
- SQLSTATE, severity, primary message, detail, hint, source location, routine and successful reuse after an error

The suite covers a shared subset of both drivers. Authentication rejection, TLS and diagnostic truncation have [separate regression tests](../../COVERAGE.md#behavioral-test-matrix). Odin results and connection options use their owning client's cleanup procedures. Libpq objects are released with their matching C routines.
