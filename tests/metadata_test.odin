package tests

import "core:strings"
import "core:testing"
import pg "postgres:client"
import p "postgres:protocol"

@(test)
diagnostic_bounds :: proc(t: ^testing.T) {
	b: p.Buffer
	defer delete(b)
	long := strings.repeat("d", 600)
	defer delete(long)
	p.put_string(&b, "C22012")
	p.put_string(&b, "Mfailed")
	append(&b, 'D')
	p.put_string(&b, long)
	p.put_string(&b, "Htry again")
	p.put_string(&b, "P42")
	p.put_string(&b, "Xfuture")
	append(&b, 0)
	r := p.Reader{data = b[:]}
	d := p.diagnostic(&r)
	testing.expect(t, p.done(r) && d.truncated && d.position == 42 && len(pg.error_field(&d.detail)) == 512)
	testing.expect(t, pg.error_field(&d.hint) == "try again")
	for i in 0..<len(b) {
		short := p.Reader{data = b[:i]}
		_ = p.diagnostic(&short)
		if !testing.expect(t, short.bad) do return
	}
}

@(test)
copy_formats :: proc(t: ^testing.T) {
	for payload, i in ([]string{"\x01\x00\x02\x00\x01\x00\x01", "", "\x02\x00\x00", "\x01\x00\x01", "\x01\x00\x01\x00\x00", "\x00\x00\x00x"}) {
		r := p.Reader{data = transmute([]byte)payload}
		format, count := p.copy_response(&r)
		testing.expect(t, p.done(r) == (i == 0))
		if i == 0 do testing.expect(t, format == .Binary && count == 2)
	}
}
