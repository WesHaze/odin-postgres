# Optional OpenSSL 3 transport

Use this adapter to present a client certificate or use SCRAM channel binding. Core TLS handles optional certificate requests without a client certificate. The pinned Odin core TLS API cannot present a certificate or expose its verified peer certificate. Core TLS remains the default. Neither transport retries in plaintext.

Load the matching crypto and TLS libraries once from trusted paths. On Windows, pass absolute paths to the OpenSSL 3 DLLs. On Linux, typical system names are `libcrypto.so.3` and `libssl.so.3`. Library selection is application code and cannot be set by a connection string.

```odin
import ssl "postgres:transport/openssl"
import pg "postgres:client"

connect_bound :: proc(lib: ^ssl.Context, cfg: pg.Config) -> (^pg.Connection, pg.Error) {
	options := cfg
	options.openssl = lib
	options.channel_binding = .Require
	return pg.connect(options)
}
```

Initialize a zeroed `lib: ssl.Context` with `ssl.init(&lib, crypto_path, ssl_path)`. Check the boolean before use. Call `ssl.destroy(&lib)` after all connections, pool workers and cancellations have finished. Do not copy the context or reload it while it is in use.

- Supply a PEM CA file in `sslrootcert` or use OpenSSL's default verify paths. This adapter cannot use an Odin `cert_store.Store`. TLS 1.2 or newer and a verified peer name or IP are required.
- Set both `sslcert` (PEM chain) and `sslkey` (unencrypted PEM private key) for a client identity. Protect the key file with owner-only permissions. The adapter will not prompt for a passphrase.
- `.Prefer` selects SCRAM-SHA-256-PLUS when the server offers it and the peer digest is available. `.Require` rejects any authentication that does not complete SCRAM-PLUS, including a certificate-only login. Use `.Prefer` for certificate-only authentication.
- Cancellation reconnects to the original peer with the same verification and client identity settings. Keep the referenced files available.

The binding uses the verified leaf certificate and the digest selection in [libpq's OpenSSL adapter](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-secure-openssl.c#L398). See [OpenSSL host verification](https://docs.openssl.org/3.5/man3/SSL_set1_host/) and [certificate loading](https://docs.openssl.org/3.5/man3/SSL_CTX_use_certificate/).
