# SCRAM-SHA-256 client

This package builds a PostgreSQL SASL exchange without a socket. Use a fresh `Client` and a scratch allocator for the entire exchange. The strings and intermediate allocations use the current context allocator. Release the arena when authentication ends. Never log the transcript or credentials.

1. Call `first` to generate a nonce. For SCRAM-PLUS pass the verified TLS server endpoint digest. Pass `support = true` without a digest only when channel binding is available locally and the server offered plain SCRAM alone.
2. Pass the server's first message and the password to `proof`. Stop on failure. The implementation uses Odin's PBKDF2, HMAC and SHA-256 routines and the independent [SASLprep package](../../saslprep/README.md).
3. Pass the server's final message to `verify` exactly once. The caller also checks PostgreSQL's AuthenticationOk message and the configured channel-binding policy.

The state machine follows [fe-auth-scram.c](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-auth-scram.c#L209). [Independent tests](../../tests/scram_test.odin) use the example in [RFC 7677](https://www.rfc-editor.org/rfc/rfc7677#section-3).
