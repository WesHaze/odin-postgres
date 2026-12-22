# PostgreSQL quoting

`quote.identifier` quotes a single UTF-8 identifier for a PostgreSQL command. Quote the schema and table separately for a qualified name. The driver uses this helper for LISTEN and UNLISTEN.

Use bound parameters for data values whenever possible. `quote.literal` supplies the complete quoted literal for a command that cannot accept parameters. Backslashes trigger escape-string syntax with a leading space, matching [PQescapeInternal](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/interfaces/libpq/fe-exec.c#L4287).

Both procedures return a caller-owned string and a success flag. Delete the string using the same allocator. Invalid UTF-8 and embedded zero bytes are rejected. Quoting does not check whether a name is authorized or short enough for a given PostgreSQL server.
