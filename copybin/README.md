# Binary COPY streams

`append_header`, `append_row` and `append_footer` append PostgreSQL binary COPY data to a caller-owned dynamic byte buffer. Rows contain `codec.Binary` fields. COPY omits OIDs, so the reader needs the column types separately. SQL NULL is distinct from an empty field. The caller manages the input field buffers and the output buffer.

`init` creates an incremental decoder using the supplied allocator. Set `columns` to enforce a known row width or let the decoder infer it from the first row. Later rows must have the same number of columns. Pass arbitrary chunks to `feed` and call `next` until it returns `Need_More`, `Done` or `Invalid`. Returned rows, fields and their bytes borrow decoder storage and expire on the next call to `feed`, `next` or `destroy`. Call `destroy` to release decoder storage. EOF before `Done` indicates an incomplete stream. The buffered input limit is 64 MiB.

Header and row handling follows PostgreSQL's [copyfromparse.c](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/backend/commands/copyfromparse.c).
