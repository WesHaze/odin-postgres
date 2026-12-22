package main

import "core:c"
import "core:strconv"
import pg "postgres:client"
import libpq "postgres:tests/libpq"
import p "postgres:protocol"
import "postgres:quote"

compare_query :: proc(native: ^pg.Connection, pqconn: rawptr, sql: cstring, binary := false) {
	r := libpq.PQexecParams(pqconn, sql, 0, nil, nil, nil, nil, 1 if binary else 0)
	check(r != nil && libpq.PQresultStatus(r) == 2, "libpq query")
	defer libpq.PQclear(r)
	actual: pg.Result
	err: pg.Error
	if binary {
		actual, err = pg.query_binary(native, string(sql))
	} else {
		actual, err = pg.query(native, string(sql))
	}
	check(err == nil, "Odin query")
	defer pg.destroy(&actual)
	check(actual.rows == int(libpq.PQntuples(r)) && len(actual.columns) == int(libpq.PQnfields(r)), "shape")
	for col, i in actual.columns {
		n := c.int(i)
		check(col.name == string(libpq.PQfname(r, n)), "column name")
		check(col.table_oid == libpq.PQftable(r, n) && int(col.attribute) == int(libpq.PQftablecol(r, n)), "column source")
		check(col.oid == libpq.PQftype(r, n) && int(col.size) == int(libpq.PQfsize(r, n)), "column type")
		check(col.modifier == i32(libpq.PQfmod(r, n)) && int(col.format) == int(libpq.PQfformat(r, n)), "column format/modifier")
	}
	for cell, i in actual.cells {
		row, col := c.int(i/len(actual.columns)), c.int(i%len(actual.columns))
		null := libpq.PQgetisnull(r, row, col) != 0
		check(cell.is_null == null, "NULL")
		if !null {
			ptr := ([^]byte)(libpq.PQgetvalue(r, row, col))
			check(cell.text == string(ptr[:int(libpq.PQgetlength(r, row, col))]), "cell bytes")
		}
	}
}

compare_parameter :: proc(native: ^pg.Connection, pqconn: rawptr) {
	sql :: "SELECT $1::text AS value, $2::text AS missing"
	values := [2]cstring{"quote ' slash \\ λ", nil}
	r := libpq.PQexecParams(pqconn, sql, 2, nil, &values[0], nil, nil, 0)
	check(r != nil && libpq.PQresultStatus(r) == 2, "libpq parameter query")
	defer libpq.PQclear(r)
	actual, err := pg.query(native, sql, string(values[0]), pg.Param(nil))
	check(err == nil, "Odin parameter query")
	defer pg.destroy(&actual)
	check(actual.rows == 1 && len(actual.cells) == 2, "parameter shape")
	data := ([^]byte)(libpq.PQgetvalue(r, 0, 0))
	check(actual.cells[0].text == string(data[:int(libpq.PQgetlength(r, 0, 0))]), "parameter bytes")
	check(actual.cells[1].is_null == (libpq.PQgetisnull(r, 0, 1) != 0), "NULL parameter")
}

compare_bytea :: proc(native: ^pg.Connection, pqconn: rawptr) {
	sql :: "SELECT decode(string_agg(lpad(to_hex(n), 2, '0'), '' ORDER BY n), 'hex') AS data FROM generate_series(0, 255) AS n"
	for setting in ([]cstring{"SET bytea_output = 'escape'", "SET bytea_output = 'hex'"}) {
		command := libpq.PQexec(pqconn, setting)
		check(command != nil && libpq.PQresultStatus(command) == 1, "libpq bytea_output")
		defer libpq.PQclear(command)
		_, err := pg.exec(native, string(setting))
		check(err == nil, "Odin bytea_output")
		r := libpq.PQexec(pqconn, sql)
		check(r != nil && libpq.PQresultStatus(r) == 2 && libpq.PQntuples(r) == 1, "libpq bytea query")
		defer libpq.PQclear(r)
		n: c.size_t
		bytes := libpq.PQunescapeBytea(libpq.PQgetvalue(r, 0, 0), &n)
		check(bytes != nil && n == 256, "libpq bytea decode")
		defer libpq.PQfreemem(rawptr(bytes))
		actual, query_err := pg.query(native, sql)
		check(query_err == nil, "Odin bytea query")
		defer pg.destroy(&actual)
		record: struct {data: []byte}
		check(pg.scan_one(&actual, &record) == nil && string(record.data) == string(bytes[:int(n)]), "bytea contents")
		for b, i in record.data do check(b == byte(i), "bytea sequence")
	}
}

compare_error :: proc(native: ^pg.Connection, pqconn: rawptr, sql: cstring, expected_code: string) {
	r := libpq.PQexecParams(pqconn, sql, 0, nil, nil, nil, nil, 0)
	check(r != nil && libpq.PQresultStatus(r) == 7, "libpq error")
	defer libpq.PQclear(r)
	_, err := pg.query(native, string(sql))
	e, ok := err.(pg.Server_Error)
	check(ok, "Odin server error")
	check(string(e.code[:]) == expected_code, "expected SQLSTATE")
	if expected_code == "P0001" {
		check(p.field_text(&e.detail) == "more" && p.field_text(&e.hint) == "retry", "raised diagnostic fixture")
	} else if expected_code == "42703" {
		check(e.position == 8, "missing column position")
	}
	check(string(e.code[:]) == string(libpq.PQresultErrorField(r, 'C')), "SQLSTATE")
	check(string(e.message[:e.length]) == string(libpq.PQresultErrorField(r, 'M')), "error message")
	check(p.field_text(&e.severity) == string(libpq.PQresultErrorField(r, 'V')), "error severity")
	check(p.field_text(&e.detail) == string(libpq.PQresultErrorField(r, 'D')), "error detail")
	check(p.field_text(&e.hint) == string(libpq.PQresultErrorField(r, 'H')), "error hint")
	check(p.field_text(&e.file) == string(libpq.PQresultErrorField(r, 'F')), "error source")
	check(p.field_text(&e.routine) == string(libpq.PQresultErrorField(r, 'R')), "error routine")
	if position := libpq.PQresultErrorField(r, 'P'); position != nil {
		expected, valid := strconv.parse_int(string(position), 10)
		check(valid && expected == e.position, "error position")
	} else {
		check(e.position == 0, "missing error position")
	}
	compare_query(native, pqconn, "SELECT 42 AS recovered")
}

compare_quoting :: proc(pqconn: rawptr) {
	for input in ([]cstring{"", "a.b", "a\"b", "O'Brien", "a\\b'c", "你好 λ"}) {
		s := string(input)
		quoted := libpq.PQescapeIdentifier(pqconn, input, c.size_t(len(s)))
		check(quoted != nil, "libpq identifier")
		defer libpq.PQfreemem(rawptr(quoted))
		name, named := quote.identifier(s)
		defer delete(name)
		check(named && name == string(quoted), "quoted identifier")
		escaped := libpq.PQescapeLiteral(pqconn, input, c.size_t(len(s)))
		check(escaped != nil, "libpq literal")
		defer libpq.PQfreemem(rawptr(escaped))
		literal, ok := quote.literal(s)
		defer delete(literal)
		check(ok && literal == string(escaped), "quoted literal")
	}
}
