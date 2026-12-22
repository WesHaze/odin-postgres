package client

import "../codec"
import p "../protocol"

Param :: codec.Param

@(private)
bind_value :: proc(b: ^p.Buffer, value: Param) -> Error {
	if value == nil {
		p.put32(b, -1)
		return nil
	}
	if v, binary := value.(Binary); binary {
		if v.oid == 0 || len(v.data) > p.MAX_PAYLOAD do return Failure.Invalid_Parameter
		if v.is_null {
			p.put32(b, -1)
		} else {
			p.put32(b, len(v.data))
			append(b, ..v.data)
		}
		return nil
	}
	pos := p.begin(b)
	if !codec.append_text(b, value) do return Failure.Invalid_Parameter
	p.set32(b, pos, len(b)-pos-4)
	return nil
}

@(private)
build_bind :: proc(b: ^p.Buffer, portal, name: string, args: []Param, typed, binary: bool) -> Error {
	pos := p.begin(b, 'B')
	p.put_string(b, portal)
	p.put_string(b, name)
	if typed {
		p.put16(b, len(args))
		for arg in args {
			_, ok := arg.(Binary)
			p.put16(b, 1 if ok else 0)
		}
	} else {
		p.put16(b, 0)
	}
	p.put16(b, len(args))
	for arg in args {
		bind_value(b, arg) or_return
		if len(b) > 128*1024*1024 do return Failure.Invalid_Parameter
	}
	if binary {
		p.put16(b, 1)
		p.put16(b, 1)
	} else {
		p.put16(b, 0)
	}
	p.finish(b, pos)
	return nil
}
