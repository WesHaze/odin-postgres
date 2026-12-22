package tests

import "core:testing"
import p "postgres:protocol"
import pg "postgres:client"

@(test)
wire_format :: proc(t: ^testing.T) {
	b: p.Buffer
	defer delete(b)
	pos := p.begin(&b, 'Q')
	p.put_string(&b, "SELECT 1")
	p.finish(&b, pos)
	testing.expect(t, string(b[:]) == "Q\x00\x00\x00\x0dSELECT 1\x00")
	clear(&b)
	p.put32(&b, -1)
	p.put32(&b, 0)
	p.put16(&b, 65535)
	r := p.Reader{data = b[:]}
	testing.expect(t, p.read32(&r) == -1)
	testing.expect(t, p.read32(&r) == 0)
	testing.expect(t, p.read16(&r) == 65535 && p.done(r))
}

@(test)
truncated_messages :: proc(t: ^testing.T) {
	for n in 0..<4 {
		data := [4]byte{1, 2, 3, 4}
		r := p.Reader{data = data[:n]}
		_ = p.read32(&r)
		testing.expect(t, r.bad && !p.done(r))
		r = {data = data[:n]}
		testing.expect(t, p.read_string(&r) == "" && r.bad)
	}
	r := p.Reader{}
	testing.expect(t, p.take(&r, -2) == nil && r.bad)
}

@(test)
strict_mapping :: proc(t: ^testing.T) {
	Record :: struct {id: i16, name: string}
	cols := []pg.Column{{name = "name"}, {name = "id"}}
	res := pg.Result{columns = cols, rows = 1}
	defer delete(res.cells)
	append(&res.cells, pg.Cell{text = "Ada"}, pg.Cell{text = "42"})
	out: Record
	testing.expect(t, pg.scan_one(&res, &out) == nil && out.id == 42 && out.name == "Ada")
	res.cells[1].text = "32768"
	testing.expect(t, pg.scan_one(&res, &out) != nil && out.id == 42)
	res.cells[1] = {is_null = true}
	testing.expect(t, pg.scan_one(&res, &out) != nil)
	res.rows = 0
	testing.expect(t, pg.scan_one(&res, &out) != nil)
}

@(test)
invalid_config :: proc(t: ^testing.T) {
	_, err := pg.pool_create({min_connections = 3, max_connections = 2})
	testing.expect(t, err != nil)
	_, bad := pg.connect({host = "host\x00suffix", user = "postgres"})
	testing.expect(t, bad != nil)
}

@(test)
integer_boundaries :: proc(t: ^testing.T) {
	b: p.Buffer
	defer delete(b)
	for n in ([]int{-2147483648, -32769, -1, 0, 1, 32768, 65535, 2147483647}) {
		clear(&b)
		p.put32(&b, n)
		r := p.Reader{data = b[:]}
		testing.expect(t, p.read32(&r) == n && p.done(r))
	}
}

@(test)
ambiguous_columns :: proc(t: ^testing.T) {
	Record :: struct {id, count: int}
	cols := []pg.Column{{name = "id"}, {name = "id"}}
	res := pg.Result{columns = cols, rows = 1}
	defer delete(res.cells)
	append(&res.cells, pg.Cell{text = "1"}, pg.Cell{text = "2"})
	out := Record{7, 8}
	testing.expect(t, pg.scan(&res, 0, &out) != nil && out == Record{7, 8})
	cols[1].name = "missing"
	testing.expect(t, pg.scan(&res, 0, &out) != nil && out == Record{7, 8})
}

@(test)
invalid_ports :: proc(t: ^testing.T) {
	for port in ([]int{-1, 65536}) {
		_, err := pg.connect({host = "127.0.0.1", user = "postgres", port = port})
		testing.expect(t, err == pg.Error(pg.Failure.Invalid_Config))
	}
}
