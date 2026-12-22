# Contributing

Use the compiler pinned in [CI](.github/workflows/ci.yml), Node.js 22 or later, Docker and OpenSSL. Run `node scripts/test.mjs` for offline checks and `node scripts/test.mjs 15 16 17 18 19` for the database suite. The script generates disposable credentials and certificates, binds a random loopback port and removes its containers and volumes on exit.

Follow the Odin core library conventions and .editorconfig. Use tabs, single-word packages, snake_case procedures, Ada_Case types and explicit ownership. Checks use `-strict-style -vet -warnings-as-errors`.

Include a regression test with fixes. For new protocol features, link the PostgreSQL specification and document allocator, session and failure behavior. Add each test name and its implementation link to the behavioral matrix in COVERAGE.md. The test runner checks the names against Odin's JSON report. Review [architecture and ownership](ARCHITECTURE.md) and update CHANGELOG.md as appropriate.
