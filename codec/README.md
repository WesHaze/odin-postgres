# PostgreSQL value codecs

Use this package independently of a session. It has no client or transport dependency.

## Text

`append_text` writes an unframed text value into the caller's dynamic byte buffer. The caller handles SQL NULL and binary values separately. Byte slices use hexadecimal bytea. `parse_bytea` accepts hexadecimal and escape output, rejects malformed sequences and returns an owned byte slice. Delete it with the same allocator. `parse_date` and `parse_timestamp` accept ISO output. The timestamp offset is in seconds east of UTC. `valid_decimal` checks finite decimal syntax and the PostgreSQL special values.

`parse_array` takes the source string, a caller-owned byte slice at least as large as the string and a dynamic array of cells. It appends cells whose text borrows the byte slice. On failure the original cell count is preserved. Use a fresh byte slice for each call while earlier cells are live. Unquoted, unescaped NULL is case-insensitive. Quoted and escaped forms are text.

## Binary

`encode` returns a `Binary` with an OID and owned bytes. Release it with `free_binary` using the same allocator. For SQL NULL, set `Binary.is_null` and the desired OID. `decode` expects a non-null field's OID and actual bytes.

`decode` borrows strings, byte slices, JSON and text-array elements from its input. It allocates decimal text and array containers using the supplied allocator. Release a decoded `Value` with `free_value` before freeing the input. When using `pg.scan`, the result tracks those allocations and releases them in `pg.destroy`.

| PostgreSQL | Odin binary value |
| --- | --- |
| bool, int2, int4, int8, oid | `bool`, `i16`, `i32`, `i64`, `u32` |
| float4, float8 | `f32`, `f64` |
| numeric | `Decimal` preserves decimal scale without floating-point conversion. Includes NaN and signed infinities. |
| text, bytea, uuid | `string`, `[]byte`, `UUID` |
| date, timestamp, timestamptz | `Date`, `Timestamp`, `Timestamp_TZ` |
| time, timetz | `Time_Of_Day` counts microseconds from midnight through 24:00. `Time_TZ.offset` is in seconds east of UTC. |
| interval | `Interval` stores microseconds, days and months separately. |
| json, jsonb | `JSON`, `JSONB`. Binary encoding preserves the supplied bytes. PostgreSQL validates the JSON. |
| int8[], text[] | `[]i64`, `Text_Array` with nullable text elements |

The slice types above accept one dimension with lower bound 1. Use `Binary_Array` for other bounds, shapes or nullable integers. Infinite dates and timestamps require raw values. Odin's `time.Time` limits timestamptz to its nanosecond range. Timestamp values must have no time zone and microsecond precision. For other types the client can return raw bytes and an OID in a `pg.Binary` field.

## Binary arrays

`encode_array(array_oid, element_oid, dims, fields)` takes up to six dimensions and a flat list of encoded fields in row-major order. Each `Dimension` specifies a length and a signed lower bound. Set the lower bound to 1 for the usual SQL indexing. Use nil dimensions and nil fields for an empty array. Non-null fields must carry the element OID. For a NULL, set `is_null`. The output owns a copy of the encoded fields and can be passed as a parameter. Call `free_binary` on it and release each owned input separately.

`decode_array(data)` checks the shape, flags and field lengths without allocating. The returned `Binary_Array` and all its elements borrow the original bytes. Use `view.dimensions[:view.rank]` for the bounds. Start a cursor with `it := codec.elements(view)` and call `codec.next_element(&it)` to read each `Binary`. Check `is_null` before decoding the field. The cursor supports any element OID, including application-defined types.

The client can scan a binary result into `pg.Binary_Array` directly. Keep the result alive through the last access. See the [round-trip test](../tests/integration/array_test.odin) for a zero-based integer array with a NULL.

See [numeric_send](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/backend/utils/adt/numeric.c#L1168), [time_send](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/backend/utils/adt/date.c#L1652), [interval_send](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/backend/utils/adt/timestamp.c#L1023) and [array routines](https://github.com/postgres/postgres/blob/4aa1e5c0253bac094fc11b2c3216ca4ef4df3379/src/backend/utils/adt/arrayfuncs.c).
