package tests

import "core:testing"
import "core:strings"
import "core:time"
import pg "postgres:client"

Copy_Fixture :: struct {
	chunks: []string,
	index: int,
	fail: bool,
	output: [dynamic]byte,
}

provide_chunk :: proc(data: rawptr) -> ([]byte, pg.Error) {
	f := (^Copy_Fixture)(data)
	if f.index == len(f.chunks) {
		if f.fail do return nil, pg.Failure.Conversion
		return nil, nil
	}
	f.index += 1
	return transmute([]byte)f.chunks[f.index-1], nil
}

collect_chunk :: proc(chunk: []byte, data: rawptr) -> pg.Error {
	f := (^Copy_Fixture)(data)
	append(&f.output, ..chunk)
	if f.fail do return pg.Failure.Conversion
	return nil
}

@(test)
copy_stream :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.query_timeout = 5*time.Second
	c, err := pg.connect(cfg)
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(c)
	_, create := pg.exec(c, "CREATE TEMP TABLE feed (id int, value text)")
	if !testing.expect(t, create == nil) do return
	f := Copy_Fixture{chunks = []string{"1\tone\n2", "\t\\N\n3\t", "x\\ty\n"}}
	defer delete(f.output)
	n, load := pg.copy_in(c, "COPY feed FROM STDIN", provide_chunk, &f)
	if !testing.expectf(t, load == nil && n == 3, "COPY IN %v", load) do return
	m, save := pg.copy_out(c, "COPY (SELECT * FROM feed ORDER BY id) TO STDOUT", collect_chunk, &f)
	testing.expect(t, save == nil && m == 3 && string(f.output[:]) == "1\tone\n2\t\\N\n3\tx\\ty\n")
	f.fail = true
	_, stopped := pg.copy_out(c, "COPY feed TO STDOUT", collect_chunk, &f)
	testing.expect(t, stopped == pg.Error(pg.Failure.Conversion) && !c.broken)
	f.index = 0
	_, aborted := pg.copy_in(c, "COPY feed FROM STDIN", provide_chunk, &f)
	testing.expect(t, aborted == pg.Error(pg.Failure.Conversion) && !c.broken)
	f.fail = false
	f.chunks, f.index = []string{"bad\trow\n"}, 0
	_, bad := pg.copy_in(c, "COPY feed FROM STDIN", provide_chunk, &f)
	expect_state(t, bad, "22P02")
	_, missing := pg.copy_in(c, "COPY no_such_table FROM STDIN", provide_chunk, &f)
	expect_state(t, missing, "42P01")
	_, wrong := pg.copy_out(c, "COPY feed FROM STDIN", collect_chunk, &f)
	testing.expect(t, wrong == pg.Error(pg.Failure.Invalid_Parameter) && !c.broken)
	_, misuse := pg.copy_in(c, "SELECT 1", provide_chunk, &f)
	testing.expect(t, misuse == pg.Error(pg.Failure.Invalid_Parameter) && !c.broken)
	res, query_err := pg.query(c, "SELECT count(*) FROM feed")
	defer pg.destroy(&res)
	testing.expect(t, query_err == nil && res.cells[0].text == "3")
}

// CopyData boundaries do not have to line up with CSV records or fields.
@(test)
copy_large_chunks :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.query_timeout = 5*time.Second
	c, err := pg.connect(cfg)
	if !testing.expect(t, err == nil) do return
	defer pg.disconnect(c)
	_, ddl := pg.exec(c, "CREATE TEMP TABLE big_copy (v text)")
	if !testing.expect(t, ddl == nil) do return
	large := strings.repeat("abc", 100000)
	defer delete(large)
	f := Copy_Fixture{chunks = []string{large, "\n", large, "\n"}}
	defer delete(f.output)
	n, load := pg.copy_in(c, "COPY big_copy FROM STDIN (FORMAT csv)", provide_chunk, &f)
	if !testing.expect(t, load == nil && n == 2) do return
	count, save := pg.copy_out(c, "COPY big_copy TO STDOUT (FORMAT csv)", collect_chunk, &f)
	testing.expect(t, save == nil && count == 2 && len(f.output) == 2*(len(large)+1))
	if len(f.output) == 2*(len(large)+1) {
		testing.expect(t, string(f.output[:len(large)]) == large && string(f.output[len(large)+1:len(f.output)-1]) == large)
	}
	f.index, f.fail = 0, true
	_, stopped := pg.copy_in(c, "COPY big_copy FROM STDIN", provide_chunk, &f)
	testing.expect(t, stopped == pg.Error(pg.Failure.Conversion) && !c.broken)
	after, ok := pg.query(c, "SELECT count(*) FROM big_copy")
	defer pg.destroy(&after)
	testing.expect(t, ok == nil && after.cells[0].text == "2")
}
