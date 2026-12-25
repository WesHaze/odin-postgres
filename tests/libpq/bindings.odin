// Test-only adapter shared by benchmarks and differential cases.
package libpq

import "core:c"

foreign import pq "system:pq"
foreign pq {
	PQlibVersion :: proc() -> c.int ---
	PQconnectdb :: proc(conninfo: cstring) -> rawptr ---
	PQconnectionUsedPassword :: proc(conn: rawptr) -> c.int ---
	PQescapeIdentifier :: proc(conn: rawptr, s: cstring, length: c.size_t) -> cstring ---
	PQescapeLiteral :: proc(conn: rawptr, s: cstring, length: c.size_t) -> cstring ---
	PQunescapeBytea :: proc(s: cstring, length: ^c.size_t) -> [^]byte ---
	PQparameterStatus :: proc(conn: rawptr, name: cstring) -> cstring ---
	PQnotifies :: proc(conn: rawptr) -> ^Notify ---
	PQbackendPID :: proc(conn: rawptr) -> c.int ---
	PQexec :: proc(conn: rawptr, sql: cstring) -> rawptr ---
	PQsocket :: proc(conn: rawptr) -> c.int ---
	PQsetnonblocking :: proc(conn: rawptr, arg: c.int) -> c.int ---
	PQflush :: proc(conn: rawptr) -> c.int ---
	PQconsumeInput :: proc(conn: rawptr) -> c.int ---
	PQisBusy :: proc(conn: rawptr) -> c.int ---
	PQsendQuery :: proc(conn: rawptr, sql: cstring) -> c.int ---
	PQcmdStatus :: proc(res: rawptr) -> cstring ---
	PQfullProtocolVersion :: proc(conn: rawptr) -> c.int ---
	PQserverVersion :: proc(conn: rawptr) -> c.int ---
	PQtransactionStatus :: proc(conn: rawptr) -> c.int ---
	PQcancelCreate :: proc(conn: rawptr) -> rawptr ---
	PQcancelBlocking :: proc(cancel: rawptr) -> c.int ---
	PQcancelFinish :: proc(cancel: rawptr) ---
	PQstatus :: proc(conn: rawptr) -> c.int ---
	PQerrorMessage :: proc(conn: rawptr) -> cstring ---
	PQfinish :: proc(conn: rawptr) ---
	PQexecParams :: proc(conn: rawptr, sql: cstring, n: c.int, types: rawptr, values: ^cstring, lengths, formats: rawptr, result_format: c.int) -> rawptr ---
	PQresultStatus :: proc(res: rawptr) -> c.int ---
	PQntuples :: proc(res: rawptr) -> c.int ---
	PQnfields :: proc(res: rawptr) -> c.int ---
	PQfname :: proc(res: rawptr, col: c.int) -> cstring ---
	PQftable :: proc(res: rawptr, col: c.int) -> u32 ---
	PQftablecol :: proc(res: rawptr, col: c.int) -> c.int ---
	PQftype :: proc(res: rawptr, col: c.int) -> u32 ---
	PQfsize :: proc(res: rawptr, col: c.int) -> c.int ---
	PQfmod :: proc(res: rawptr, col: c.int) -> c.int ---
	PQfformat :: proc(res: rawptr, col: c.int) -> c.int ---
	PQgetvalue :: proc(res: rawptr, row, col: c.int) -> cstring ---
	PQgetlength :: proc(res: rawptr, row, col: c.int) -> c.int ---
	PQgetisnull :: proc(res: rawptr, row, col: c.int) -> c.int ---
	PQresultErrorField :: proc(res: rawptr, field: c.int) -> cstring ---
	PQclear :: proc(res: rawptr) ---
	PQgetCopyData :: proc(conn: rawptr, buffer: ^cstring, async: c.int) -> c.int ---
	PQgetResult :: proc(conn: rawptr) -> rawptr ---
	PQprepare :: proc(conn: rawptr, name, sql: cstring, count: c.int, types: rawptr) -> rawptr ---
	PQdescribePortal :: proc(conn: rawptr, name: cstring) -> rawptr ---
	PQclosePortal :: proc(conn: rawptr, name: cstring) -> rawptr ---
	PQdescribePrepared :: proc(conn: rawptr, name: cstring) -> rawptr ---
	PQnparams :: proc(res: rawptr) -> c.int ---
	PQparamtype :: proc(res: rawptr, index: c.int) -> u32 ---
	PQexecPrepared :: proc(conn: rawptr, name: cstring, n: c.int, values: ^cstring, lengths, formats: rawptr, result_format: c.int) -> rawptr ---
	PQclosePrepared :: proc(conn: rawptr, name: cstring) -> rawptr ---
	PQenterPipelineMode :: proc(conn: rawptr) -> c.int ---
	PQexitPipelineMode :: proc(conn: rawptr) -> c.int ---
	PQsendQueryParams :: proc(conn: rawptr, sql: cstring, n: c.int, types: rawptr, values: ^cstring, lengths, formats: rawptr, result_format: c.int) -> c.int ---
	PQpipelineSync :: proc(conn: rawptr) -> c.int ---
	PQputCopyData :: proc(conn: rawptr, data: cstring, length: c.int) -> c.int ---
	PQputCopyEnd :: proc(conn: rawptr, errormsg: cstring) -> c.int ---
	PQconninfoParse :: proc(input: cstring, errmsg: ^cstring) -> [^]PQ_Option ---
	PQconninfoFree :: proc(options: [^]PQ_Option) ---
	PQfreemem :: proc(ptr: rawptr) ---
}

Notify :: struct {
	relname: cstring,
	be_pid: c.int,
	extra: cstring,
	next: ^Notify,
}

PQ_Option :: struct { keyword, envvar, compiled, val, label, dispchar: cstring, dispsize: c.int }
