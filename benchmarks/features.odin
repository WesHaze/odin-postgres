package main

import "core:c"
import pg "postgres:client"
import libpq "postgres:tests/libpq"

COPY_DATA :: "1,a\n2,b\n3,c\n"
COPY_OUT :: "COPY (SELECT i, 'value' FROM generate_series(1,100) i) TO STDOUT WITH (FORMAT csv)"
COPY_IN :: "COPY benchmark_copy FROM STDIN WITH (FORMAT csv)"

copy_sink :: proc(chunk: []byte, data: rawptr) -> pg.Error {
	append((^[dynamic]byte)(data), ..chunk)
	return nil
}

copy_source :: proc(data: rawptr) -> ([]byte, pg.Error) {
	sent := (^bool)(data)
	if sent^ do return nil, nil
	sent^ = true
	return transmute([]byte)string(COPY_DATA), nil
}

feature :: proc(s: ^Session, d: Driver, scenario: Case) -> u64 {
	h: u64 = 14695981039346656037
	#partial switch scenario {
	case .Pipeline, .Batch:
		if d == .Native {
			commands: [8]pg.Command
			for &cmd in commands do cmd.sql = "SELECT 123::int4"
			items: []pg.Outcome
			err: pg.Error
			if scenario == .Batch {
				items, err = pg.batch(s.native, commands[:])
			} else {
				items, err = pg.pipeline(s.native, commands[:])
			}
			ensure(err == nil && len(items) == 8, "pipeline")
			defer pg.destroy_outcomes(items)
			for item in items {
				ensure(item.err == nil && len(item.result.cells) == 1, "pipeline item")
				h = consume(h, item.result.cells[0].text)
			}
		} else {
			ensure(libpq.PQenterPipelineMode(s.pq) == 1, "enter pipeline")
			for _ in 0..<8 {
				ensure(libpq.PQsendQueryParams(s.pq, "SELECT 123::int4", 0, nil, nil, nil, nil, 0) == 1, "pipeline send")
				if scenario == .Batch do ensure(libpq.PQpipelineSync(s.pq) == 1, "batch sync")
			}
			if scenario == .Pipeline do ensure(libpq.PQpipelineSync(s.pq) == 1, "pipeline sync")
			for _ in 0..<8 {
				r := libpq.PQgetResult(s.pq)
				ensure(r != nil && libpq.PQresultStatus(r) == 2 && libpq.PQntuples(r) == 1, "pipeline result")
				h = consume(h, string(([^]byte)(libpq.PQgetvalue(r, 0, 0))[:int(libpq.PQgetlength(r, 0, 0))]))
				libpq.PQclear(r)
				ensure(libpq.PQgetResult(s.pq) == nil, "pipeline boundary")
				if scenario == .Batch {
					sync := libpq.PQgetResult(s.pq)
					ensure(sync != nil && libpq.PQresultStatus(sync) == 10, "batch sync result")
					libpq.PQclear(sync)
				}
			}
			if scenario == .Pipeline {
				r := libpq.PQgetResult(s.pq)
				ensure(r != nil && libpq.PQresultStatus(r) == 10, "pipeline sync result")
				libpq.PQclear(r)
			}
			ensure(libpq.PQgetResult(s.pq) == nil && libpq.PQexitPipelineMode(s.pq) == 1, "exit pipeline")
		}
		return h
	case .Binary:
		if d == .Native {
			r, err := pg.query_binary(s.native, "SELECT 42::int4")
			ensure(err == nil && len(r.cells) == 1, "binary query")
			h = consume(h, r.cells[0].text)
			pg.destroy(&r)
		} else {
			r := libpq.PQexecParams(s.pq, "SELECT 42::int4", 0, nil, nil, nil, nil, 1)
			ensure(r != nil && libpq.PQresultStatus(r) == 2, "binary query")
			h = consume(h, string(([^]byte)(libpq.PQgetvalue(r, 0, 0))[:int(libpq.PQgetlength(r, 0, 0))]))
			libpq.PQclear(r)
		}
		return h
	case .Copy_Out:
		buf: [dynamic]byte
		defer delete(buf)
		if d == .Native {
			count, err := pg.copy_out(s.native, COPY_OUT, copy_sink, &buf)
			ensure(err == nil && count == 100, "COPY OUT")
		} else {
			r := libpq.PQexecParams(s.pq, COPY_OUT, 0, nil, nil, nil, nil, 0)
			ensure(r != nil && libpq.PQresultStatus(r) == 3, "COPY OUT start")
			libpq.PQclear(r)
			for {
				chunk: cstring
				n := libpq.PQgetCopyData(s.pq, &chunk, 0)
				if n == -1 do break
				ensure(n > 0, "COPY OUT data")
				append(&buf, ..([^]byte)(chunk)[:int(n)])
				libpq.PQfreemem(rawptr(chunk))
			}
			r = libpq.PQgetResult(s.pq)
			ensure(r != nil && libpq.PQresultStatus(r) == 1, "COPY OUT finish")
			libpq.PQclear(r)
			ensure(libpq.PQgetResult(s.pq) == nil, "COPY OUT drain")
		}
		return consume(h, string(buf[:]))
	case .Copy_In:
		_ = query(s, d, "TRUNCATE benchmark_copy", 0, 0)
		if d == .Native {
			sent := false
			count, err := pg.copy_in(s.native, COPY_IN, copy_source, &sent)
			ensure(err == nil && count == 3, "COPY IN")
		} else {
			r := libpq.PQexecParams(s.pq, COPY_IN, 0, nil, nil, nil, nil, 0)
			ensure(r != nil && libpq.PQresultStatus(r) == 4, "COPY IN start")
			libpq.PQclear(r)
			ensure(libpq.PQputCopyData(s.pq, COPY_DATA, c.int(len(COPY_DATA))) == 1 && libpq.PQputCopyEnd(s.pq, nil) == 1, "COPY IN data")
			r = libpq.PQgetResult(s.pq)
			ensure(r != nil && libpq.PQresultStatus(r) == 1, "COPY IN finish")
			libpq.PQclear(r)
			ensure(libpq.PQgetResult(s.pq) == nil, "COPY IN drain")
		}
		return query(s, d, "SELECT count(*), sum(n), string_agg(v, ',' ORDER BY n) FROM benchmark_copy", 1, 3)
	case:
		return 0
	}
}
