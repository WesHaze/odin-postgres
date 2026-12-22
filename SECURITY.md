# Security

Report vulnerabilities privately through [GitHub Security Advisories](https://github.com/WesHaze/odin-postgres/security/advisories/new). Include a commit, compiler version, platform and reproduction using synthetic inputs. Remove credentials, query data and connection details.

TLS verification is on by default. To trust a private CA, supply a populated `core:crypto/cert_store.Store` via `Config.roots`. Set `server_name` when the expected certificate name differs from the connection address. Use `disable_tls` only for isolated development environments. The driver never falls back to plaintext after a TLS failure.

Use parameter binding for values and an allowlist for dynamic identifiers. Avoid logging config, raw server errors and result data. Run with a least-privilege database role. Review [known limits](COVERAGE.md) and set deployment-level resource and network limits. This preview has not had an independent security audit.
