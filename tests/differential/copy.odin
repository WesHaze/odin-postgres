package main

import "core:c"
import pg "postgres:client"
import libpq "postgres:tests/libpq"

copy_sink :: proc(chunk: []byte, data: rawptr) -> pg.Error {
	output := (^[dynamic]byte)(data)
	append(output, ..chunk)
	return nil
}

compare_copy :: proc(native: ^pg.Connection, pqconn: rawptr) {
	sql :: "COPY (SELECT * FROM (VALUES (1, 'a,b'), (2, NULL), (3, 'λ')) AS t(n, v) ORDER BY n) TO STDOUT WITH (FORMAT csv)"
	r := libpq.PQexecParams(pqconn, sql, 0, nil, nil, nil, nil, 0)
	check(r != nil && libpq.PQresultStatus(r) == 3, "libpq COPY start")
	libpq.PQclear(r)
	expected: [dynamic]byte
	defer delete(expected)
	for {
		buf: cstring
		n := libpq.PQgetCopyData(pqconn, &buf, 0)
		if n == -1 do break
		check(n > 0, "libpq COPY data")
		append(&expected, ..([^]byte)(buf)[:int(n)])
		libpq.PQfreemem(rawptr(buf))
	}
	r = libpq.PQgetResult(pqconn)
	check(r != nil && libpq.PQresultStatus(r) == 1, "libpq COPY completion")
	libpq.PQclear(r)
	check(libpq.PQgetResult(pqconn) == nil, "libpq COPY drain")
	actual: [dynamic]byte
	defer delete(actual)
	count, err := pg.copy_out(native, sql, copy_sink, &actual)
	check(err == nil && count == 3, "Odin COPY completion")
	check(string(actual[:]) == string(expected[:]), "COPY bytes")
	compare_query(native, pqconn, "SELECT 43 AS recovered_after_copy")
}

Copy_Input :: struct {sent: bool}
copy_source :: proc(data: rawptr) -> ([]byte, pg.Error) {
	input := (^Copy_Input)(data)
	if input.sent do return nil, nil
	input.sent = true
	return transmute([]byte)string("1,a\n2,\n3,λ\n"), nil
}

compare_copy_in :: proc(native: ^pg.Connection, pqconn: rawptr) {
	create :: "CREATE TEMP TABLE differential_copy (n int, v text)"
	r := libpq.PQexecParams(pqconn, create, 0, nil, nil, nil, nil, 0)
	check(r != nil && libpq.PQresultStatus(r) == 1, "libpq create table")
	libpq.PQclear(r)
	_, err := pg.exec(native, create)
	check(err == nil, "Odin create table")
	sql :: "COPY differential_copy FROM STDIN WITH (FORMAT csv)"
	r = libpq.PQexecParams(pqconn, sql, 0, nil, nil, nil, nil, 0)
	check(r != nil && libpq.PQresultStatus(r) == 4, "libpq COPY IN start")
	libpq.PQclear(r)
	payload :: "1,a\n2,\n3,λ\n"
	check(libpq.PQputCopyData(pqconn, payload, c.int(len(payload))) == 1, "libpq COPY IN data")
	check(libpq.PQputCopyEnd(pqconn, nil) == 1, "libpq COPY IN end")
	r = libpq.PQgetResult(pqconn)
	check(r != nil && libpq.PQresultStatus(r) == 1, "libpq COPY IN completion")
	libpq.PQclear(r)
	check(libpq.PQgetResult(pqconn) == nil, "libpq COPY IN drain")
	input: Copy_Input
	count, copy_err := pg.copy_in(native, sql, copy_source, &input)
	check(copy_err == nil && count == 3, "Odin COPY IN completion")
	compare_query(native, pqconn, "SELECT n+0 AS n, v||'' AS v FROM differential_copy ORDER BY n")
}
