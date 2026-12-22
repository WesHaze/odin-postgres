package main

import pg "postgres:client"
import libpq "postgres:tests/libpq"

compare_pipeline :: proc(native: ^pg.Connection, pqconn: rawptr) {
	commands := [4]pg.Command{
		{sql = "SELECT 1 AS n"},
		{sql = "SELECT 1/0"},
		{sql = "SELECT 2 AS skipped", sync_after = true},
		{sql = "SELECT 3 AS recovered", sync_after = true},
	}
	outcomes, err := pg.pipeline(native, commands[:])
	check(err == nil && len(outcomes) == len(commands), "Odin pipeline")
	defer pg.destroy_outcomes(outcomes)
	check(libpq.PQenterPipelineMode(pqconn) == 1, "libpq enter pipeline")
	sqls := [4]cstring{"SELECT 1 AS n", "SELECT 1/0", "SELECT 2 AS skipped", "SELECT 3 AS recovered"}
	for sql, i in sqls {
		check(libpq.PQsendQueryParams(pqconn, sql, 0, nil, nil, nil, nil, 0) == 1, "libpq pipeline send")
		if i == 2 || i == 3 do check(libpq.PQpipelineSync(pqconn) == 1, "libpq pipeline sync")
	}
	for _, i in sqls {
		r := libpq.PQgetResult(pqconn)
		check(r != nil, "libpq pipeline result")
		status := libpq.PQresultStatus(r)
		switch i {
		case 0, 3:
			check(status == 2 && outcomes[i].err == nil, "pipeline success")
			result := &outcomes[i].result
			check(result.rows == 1 && len(result.cells) == 1 && result.cells[0].text == string(libpq.PQgetvalue(r, 0, 0)), "pipeline value")
		case 1:
			e, ok := outcomes[i].err.(pg.Server_Error)
			check(status == 7 && ok && string(e.code[:]) == string(libpq.PQresultErrorField(r, 'C')), "pipeline error")
		case 2:
			check(status == 11 && outcomes[i].err == pg.Error(pg.Failure.Pipeline_Aborted), "pipeline skipped")
		}
		libpq.PQclear(r)
		check(libpq.PQgetResult(pqconn) == nil, "pipeline command boundary")
		if i == 2 || i == 3 {
			sync := libpq.PQgetResult(pqconn)
			check(sync != nil && libpq.PQresultStatus(sync) == 10, "pipeline sync result")
			libpq.PQclear(sync)
		}
	}
	check(libpq.PQgetResult(pqconn) == nil, "pipeline final boundary")
	check(libpq.PQexitPipelineMode(pqconn) == 1, "libpq exit pipeline")
	compare_query(native, pqconn, "SELECT 44 AS recovered_after_pipeline")
}

// Compare the PQgetResult sequence, including the first SQL error and the
// absence of a result for the statement following it.
compare_script :: proc(native: ^pg.Connection, pqconn: rawptr) {
	sql :: "SELECT 12; SET application_name = 'comparison'; SELECT 1/0; SELECT 99"
	check(libpq.PQsendQuery(pqconn, sql) == 1, "libpq simple query")
	results, err := pg.simple(native, sql)
	check(err == nil && len(results) == 3, "Odin simple sequence")
	defer pg.destroy_outcomes(results)
	for item, i in results {
		r := libpq.PQgetResult(pqconn)
		check(r != nil, "libpq simple result")
		defer libpq.PQclear(r)
		if i == 2 {
			e, ok := item.err.(pg.Server_Error)
			check(libpq.PQresultStatus(r) == 7 && ok && string(e.code[:]) == string(libpq.PQresultErrorField(r, 'C')), "simple failure")
		} else {
			check(item.err == nil && item.result.tag == string(libpq.PQcmdStatus(r)), "simple command tag")
			if i == 0 do check(item.result.cells[0].text == string(libpq.PQgetvalue(r, 0, 0)), "simple row")
		}
	}
	check(libpq.PQgetResult(pqconn) == nil, "libpq end of simple results")
	compare_query(native, pqconn, "SELECT 111 AS recovered_after_script")
}

compare_prepared :: proc(native: ^pg.Connection, pqconn: rawptr) {
	name :: "differential_stmt"
	sql :: "SELECT $1::int4 + 1 AS result"
	r := libpq.PQprepare(pqconn, name, sql, 0, nil)
	check(r != nil && libpq.PQresultStatus(r) == 1, "libpq prepare")
	libpq.PQclear(r)
	check(pg.prepare(native, name, sql) == nil, "Odin prepare")
	r = libpq.PQdescribePrepared(pqconn, name)
	check(r != nil && libpq.PQresultStatus(r) == 1, "libpq describe")
	described, err := pg.describe_prepared(native, name)
	check(err == nil && len(described.param_oids) == int(libpq.PQnparams(r)), "prepared parameter count")
	check(described.param_oids[0] == libpq.PQparamtype(r, 0), "prepared parameter type")
	check(len(described.columns) == int(libpq.PQnfields(r)) && described.columns[0].oid == libpq.PQftype(r, 0), "prepared result type")
	pg.destroy(&described)
	libpq.PQclear(r)
	value: cstring = "41"
	r = libpq.PQexecPrepared(pqconn, name, 1, &value, nil, nil, 0)
	check(r != nil && libpq.PQresultStatus(r) == 2, "libpq execute prepared")
	result, run_err := pg.query_prepared(native, name, "41")
	check(run_err == nil && result.rows == 1 && len(result.cells) == 1, "Odin execute prepared")
	check(result.cells[0].text == string(libpq.PQgetvalue(r, 0, 0)), "prepared value")
	pg.destroy(&result)
	libpq.PQclear(r)
	r = libpq.PQclosePrepared(pqconn, name)
	check(r != nil && libpq.PQresultStatus(r) == 1, "libpq close prepared")
	libpq.PQclear(r)
	check(pg.close_prepared(native, name) == nil, "Odin close prepared")
}

// Compare named portal metadata and closure using SQL-created cursors,
// which are visible to PQdescribePortal and the wire-level Describe.
compare_portal :: proc(native: ^pg.Connection, pqconn: rawptr) {
	sql :: "BEGIN; DECLARE page CURSOR FOR SELECT generate_series(1,3) AS n"
	r := libpq.PQexec(pqconn, sql)
	check(r != nil && libpq.PQresultStatus(r) == 1, "libpq declare")
	libpq.PQclear(r)
	items, err := pg.simple(native, sql)
	check(err == nil && len(items) == 2 && items[1].err == nil, "Odin declare")
	pg.destroy_outcomes(items)
	r = libpq.PQdescribePortal(pqconn, "page")
	check(r != nil && libpq.PQresultStatus(r) == 1 && libpq.PQnfields(r) == 1, "libpq portal description")
	description, info := pg.describe_portal(native, "page")
	check(info == nil && len(description.columns) == 1, "Odin portal description")
	check(description.columns[0].name == string(libpq.PQfname(r, 0)) && description.columns[0].oid == libpq.PQftype(r, 0), "portal column")
	pg.destroy(&description)
	libpq.PQclear(r)
	compare_query(native, pqconn, "FETCH 2 FROM page")
	r = libpq.PQclosePortal(pqconn, "page")
	check(r != nil && libpq.PQresultStatus(r) == 1 && pg.close_portal(native, "page") == nil, "close portal")
	libpq.PQclear(r)
	r = libpq.PQexec(pqconn, "COMMIT")
	_, committed := pg.exec(native, "COMMIT")
	check(r != nil && libpq.PQresultStatus(r) == 1 && committed == nil, "portal commit")
	libpq.PQclear(r)
}
