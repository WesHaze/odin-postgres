# Contributing

Use the compiler pinned in [CI](.github/workflows/ci.yml), Node.js 22 or later, Docker and OpenSSL 3. Linux tests load libssl.so.3 and libcrypto.so.3. On Windows the default paths use Git for Windows. Set PG_TEST_SSL and PG_TEST_CRYPTO to trusted library paths for other installations. Run `node scripts/test.mjs` for offline checks and `node scripts/test.mjs 15 16 17 18 19` for the database suite. The script generates disposable credentials and certificates, binds a random loopback port and removes its containers and volumes on exit. Each version runs a separate certificate-only phase after the regular integration suite. Run `node scripts/differential.mjs` to [compare against the PostgreSQL C client](tests/differential/README.md).

Follow the Odin core library conventions and .editorconfig. Use tabs, single-word packages, snake_case procedures, Ada_Case types and explicit ownership. Checks use `-strict-style -vet -warnings-as-errors`.

Include a regression test with fixes. For new protocol features, link the PostgreSQL specification and document allocator, session and failure behavior. Add each test name and its implementation link to the behavioral matrix in COVERAGE.md. The test runner checks the names against Odin's JSON report. Review [architecture and ownership](ARCHITECTURE.md) and update CHANGELOG.md as appropriate.

## Reliability checks

Run these commands from the repository root with the pinned compiler. The sanitizer commands require a Linux host with Clang's sanitizer runtimes. Shell examples use POSIX environment syntax.

```sh
odin test tests -collection:postgres=. -debug -sanitize:address -define:ODIN_TEST_INLINE=true -define:PG_FUZZ_CASES=1000000 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
PG_SANITIZER=thread TSAN_OPTIONS=halt_on_error=1 node scripts/test.mjs 19
PG_SOAK_SECONDS=300 node scripts/test.mjs 19
```

Set `-define:PG_FUZZ_SEED=12345` to change the deterministic input sequence. The case count applies separately to headers, columns and field values. Use the same seed and at least the failing case count to replay a failure.

Sanitizer runs execute test procedures sequentially while leaving application workers concurrent. Keep the platform's address-space and container security settings intact if a sanitizer cannot initialize. Use a compatible runner instead. Treat failures to initialize as missing coverage.

For a longer soak, select one database version and a duration from 1 to 86,400 seconds. On PowerShell, set `$env:PG_SOAK_SECONDS = '300'` before the command and remove it afterward with `Remove-Item Env:PG_SOAK_SECONDS`. The timer starts after setup. A healthy run shows increasing completed acquisitions, no timeouts, balanced leases and no worker errors.
