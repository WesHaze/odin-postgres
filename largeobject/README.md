# PostgreSQL large objects

This package calls the server's large-object functions on a `client.Transaction`.
Create an OID with `create`, open it with `open` and `READ`, `WRITE`, or both,
then use `read`, `write`, `seek`, `tell`, `truncate`, and `close`. `unlink`
removes the object. Seek offsets, positions, and truncate sizes use 64-bit
integers. A read or write is limited to 16 MiB. Use repeated calls for larger
transfers. Reads fill the caller's buffer and return the number of bytes read.

The transaction and its dedicated pooled connection must remain alive for the
entire descriptor lifetime. Close descriptors before committing or rolling
back, and do not copy or reuse an `Object` after its transaction ends. The
server closes descriptors at transaction end. The client also checks the pool
and lease identifier before using a descriptor. Methods return
the underlying client error, including PostgreSQL diagnostics. A server error
may leave the transaction aborted and require rollback. The object itself
does not allocate persistent client memory.

The operations correspond to libpq's `src/interfaces/libpq/fe-lobj.c` at
commit `4aa1e5c0253bac094fc11b2c3216ca4ef4df3379`. They use SQL calls to the
same server functions. Local file
import and export are outside this package.
