# PostgreSQL connection options

Use `parse(input)` for a keyword string or PostgreSQL URI. It reads no files or environment variables. Use `parse_service(input, contents)` to provide an in-memory service file. A named service that cannot be resolved returns `.Service`.

Use `load(input)` for environment defaults, named services and password files. Only pass trusted input. An explicit setting wins over a service setting, which wins over the corresponding environment variable. The first occurrence of a key within the selected service wins. In a connection string the last occurrence wins.

Each entry point returns a caller-owned `^Options`. Call `destroy` once. The supplied allocator owns the handle and backs an internal arena that holds strings, endpoints and parsing scratch space. `pg.config_from_options` borrows the result. Keep the options alive until a dedicated connection finishes opening or a pool is destroyed. Password copies can remain in the arena until destruction and are not securely erased.

| Keywords | Environment | Behavior |
| --- | --- | --- |
| `host`, `hostaddr`, `port` | `PGHOST`, `PGHOSTADDR`, `PGPORT` | Comma-separated endpoints. A single port applies to all hosts. Defaults are localhost and 5432. |
| `user`, `dbname`, `password` | `PGUSER`, `PGDATABASE`, `PGPASSWORD` | `load` falls back to USER or USERNAME. The database defaults to the user. |
| `passfile` | `PGPASSFILE` | Look up a password for each host when no password was supplied. |
| `service` | `PGSERVICE` | Select a named group from the service file. |
| `application_name`, `fallback_application_name` | `PGAPPNAME` | The fallback is used if no application name is set. |
| `options`, `client_encoding` | `PGOPTIONS`, `PGCLIENTENCODING` | Startup options are sent verbatim. The client supports UTF-8 only. |
| `connect_timeout` | `PGCONNECT_TIMEOUT` | Seconds per endpoint. Zero disables the deadline. |
| `target_session_attrs` | `PGTARGETSESSIONATTRS` | any, primary, standby, prefer-standby, read-write or read-only |
| `min_protocol_version`, `max_protocol_version` | `PGMINPROTOCOLVERSION`, `PGMAXPROTOCOLVERSION` | 3.0, 3.2 or latest. The default request is 3.0. |
| `sslmode`, `sslrootcert` | `PGSSLMODE`, `PGSSLROOTCERT` | disable, require or verify-full. Both enabled modes verify the server identity. |
| `sslnegotiation` | `PGSSLNEGOTIATION` | postgres (default) or direct. Direct TLS needs PostgreSQL 17+ and cannot be combined with disabled TLS. |
| `require_auth` | `PGREQUIREAUTH` | A list of permitted or excluded authentication methods. See below. |
| `sslcert`, `sslkey` | `PGSSLCERT`, `PGSSLKEY` | Supply both files and configure the [OpenSSL adapter](../transport/openssl/README.md). |
| `channel_binding` | `PGCHANNELBINDING` | prefer, require or disable. Requiring binding needs OpenSSL. |

Unknown keywords and unsupported modes return an error. When both host and hostaddr are supplied, the numeric address selects the peer and the hostname is used for TLS and password matching. Empty hostname entries use localhost.

## Authentication policy

Use `require_auth=scram-sha-256` to require SCRAM. Add `channel_binding=require` for SCRAM-PLUS. The other supported method names are `password`, `md5` and `none`. The latter means no explicit server challenge, including trust or certificate-only authentication. Use `!none` to reject these logins.

Separate methods with commas. Prefix every method with `!` to exclude it. Mixed lists, duplicates, unknown methods and empty entries are invalid. An empty option leaves defaults in effect. For a typed configuration, use `cfg.require_auth.methods = {.SCRAM}` or call `parse_auth`. The returned policy is a value and needs no cleanup.

The client sends a cleartext password or MD5 response only over verified TLS and only when explicitly enabled. Include the method in a positive list or enable the corresponding client flag. An exclusion list can restrict these choices and never enables a legacy method on its own.

See the PostgreSQL [authentication](https://www.postgresql.org/docs/19/libpq-connect.html#LIBPQ-CONNECT-REQUIRE-AUTH) and [TLS negotiation](https://www.postgresql.org/docs/19/libpq-connect.html#LIBPQ-CONNECT-SSLNEGOTIATION) options.

## Service and password files

`load` checks `PGSERVICEFILE` or the per-user file at `~/.pg_service.conf` on Unix and `%APPDATA%/postgresql/.pg_service.conf` on Windows. Set `PGSYSCONFDIR` to enable a system-wide fallback to `pg_service.conf` in that directory. Files are limited to 1 MiB. Section entries use `key=value`. Nested services and LDAP lookups are unsupported.

For passwords, `load` checks `passfile`, `PGPASSFILE` or the platform default at `~/.pgpass` on Unix and `%APPDATA%/postgresql/pgpass.conf` on Windows. The first matching entry wins. Missing files and files with group or world permissions on Unix are ignored. `match_password` can also be called directly. Delete its returned string with the allocator passed to it.

See the [PostgreSQL service file format](https://www.postgresql.org/docs/current/libpq-pgservice.html), [C parser](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-connect.c#L6041) and [URI regression cases](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/t/001_uri.pl).
