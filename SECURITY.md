# Security

Report vulnerabilities privately through [GitHub Security Advisories](https://github.com/WesHaze/odin-postgres/security/advisories/new). Include a commit, compiler version, platform and reproduction using synthetic inputs. Remove credentials, query data and connection details.

TLS verification is on by default. To trust a private CA, supply a populated `core:crypto/cert_store.Store` via `Config.roots`. Set `server_name` when the expected certificate name differs from the connection address. Use `disable_tls` only for isolated development environments. The driver never falls back to plaintext after a TLS failure.

Only accept trusted connection options. Hosts, service files, startup options, password files, CA files and private-key paths control where the client connects and what it reads. Use `conninfo.parse` when the caller must control configuration without environment or password-file lookup. Avoid logging parsed options. The client does not guarantee erasure of password copies.

For SCRAM channel binding or client certificates, load the [OpenSSL adapter](transport/openssl/README.md) from trusted library paths. Set `channel_binding = .Require` to fail closed without SCRAM-PLUS. Plain password and deprecated MD5 authentication are disabled by default and require explicit opt-in over verified TLS. Prefer SCRAM. For Unix sockets, choose a directory controlled by a trusted account.

Keep SQL scripts passed to `simple` and statements passed to COPY under application control. Use parameter binding for values and an allowlist for dynamic identifiers. Avoid logging config, raw server errors and result data. Run with a least-privilege database role. Review [known limits](COVERAGE.md) and set deployment-level resource and network limits. This preview has not had an independent security audit.
