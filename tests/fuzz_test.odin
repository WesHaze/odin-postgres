package tests

import "core:testing"
import p "postgres:protocol"

// Deterministic generated inputs for the actual wire readers. A seed and
// iteration number identify every failure without storing a large corpus.
SEED :: #config(PG_FUZZ_SEED, u32(0x513ca5ed))
CASES :: #config(PG_FUZZ_CASES, 25000)

next :: proc(state: ^u32) -> u32 {
	x := state^
	x ~= x << 13
	x ~= x >> 17
	x ~= x << 5
	state^ = x
	return x
}

@(test)
generated_headers :: proc(t: ^testing.T) {
	state := SEED
	edges := [?]int{int(min(i32)), -1, 0, 1, 3, 4, 5, p.MAX_PAYLOAD+4, p.MAX_PAYLOAD+5, int(max(i32))}
	buf: p.Buffer
	defer delete(buf)
	for i in 0..<CASES {
		n := int(i32(next(&state)))
		if i < len(edges) do n = edges[i]
		clear(&buf)
		append(&buf, 'D')
		p.put32(&buf, n)
		count := 5 if i%2 == 0 || i < len(edges) else int(next(&state)%6)
		size, ok := p.payload_size(buf[:count])
		valid := count == 5 && n >= 4 && n <= p.MAX_PAYLOAD+4
		if !testing.expectf(t, ok == valid && (!ok || size == n-4), "seed %d case %d", SEED, i) do return
	}
}

@(test)
generated_fields :: proc(t: ^testing.T) {
	state := SEED
	buf: p.Buffer
	defer delete(buf)
	payload: [128]byte
	for i in 0..<CASES {
		clear(&buf)
		n := int(next(&state)%129)
		for &v in payload[:n] do v = byte(next(&state))
		size := n
		switch i%5 {
		case 0: size = -1
		case 1: size = -2
		case 2: size = n+1
		case 3: size = int(i32(next(&state)))
		}
		p.put32(&buf, size)
		append(&buf, ..payload[:n])
		cut := len(buf)
		if i%3 == 0 do cut = int(next(&state)%u32(len(buf)+1))
		r := p.Reader{data = buf[:cut]}
		data, is_null := p.read_field(&r)
		valid := cut >= 4 && size >= -1 && size <= cut-4
		if !testing.expectf(t, r.bad == !valid, "seed %d case %d", SEED, i) do return
		if valid {
			length := max(size, 0)
			if !testing.expectf(t, is_null == (size == -1) && string(data) == string(payload[:length]) &&
			   len(r.data) == cut-4-length, "seed %d case %d", SEED, i) {
				return
			}
		} else {
			before := len(r.data)
			if !testing.expect(t, p.take(&r, 1) == nil && r.bad && len(r.data) == before) do return
		}
	}
}

@(test)
generated_columns :: proc(t: ^testing.T) {
	state := SEED
	data: [100]byte
	for i in 0..<CASES {
		length := int(next(&state)%u32(len(data)-19))
		for &v in data[:] do v = byte(1+next(&state)%255)
		data[length] = 0
		format := i%7 == 0
		data[length+17] = 0
		data[length+18] = 1 if format else 0
		cut := length+19
		if i%3 == 0 do cut = int(next(&state)%u32(cut))
		if i%5 == 0 do data[length] = 'x'
		r := p.Reader{data = data[:cut]}
		name, oid := p.read_column(&r)
		expected := !format && i%5 != 0 && cut == length+19
		if !testing.expectf(t, p.done(r) == expected, "seed %d case %d", SEED, i) do return
		if expected {
			n: u32
			for b in data[length+7:length+11] do n = n*256 + u32(b)
			if !testing.expect(t, oid == n && name == string(data[:length])) do return
		}
	}
}
