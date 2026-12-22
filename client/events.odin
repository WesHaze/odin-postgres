package client

import "core:mem"
import "core:strings"
import p "../protocol"

Notice_Proc :: #type proc(notice: ^Server_Error, data: rawptr)

Notification :: struct {
	pid: u32,
	channel, payload: string,
	allocator: mem.Allocator,
}

destroy_notification :: proc(n: ^Notification) {
	if n.allocator.procedure == nil do return
	delete(n.channel, n.allocator)
	delete(n.payload, n.allocator)
	n^ = {}
}

// Transfer ownership of the oldest queued notification to the caller.
next_notification :: proc(c: ^Connection) -> (Notification, bool) {
	if c == nil || len(c.notifications) == 0 do return {}, false
	n := c.notifications[0]
	ordered_remove(&c.notifications, 0)
	return n, true
}

@(private)
clear_notifications :: proc(c: ^Connection) {
	for &n in c.notifications do destroy_notification(&n)
	clear(&c.notifications)
}

@(private)
Parameter :: struct {name, value: string}

// Borrowed until the parameter changes or the session ends.
parameter :: proc(c: ^Connection, name: string) -> (string, bool) {
	for item in c.parameters {
		if item.name == name do return item.value, true
	}
	return "", false
}

@(private)
event :: proc(c: ^Connection, kind: byte, r: ^p.Reader) -> Error {
	switch kind {
	case 'S':
		name := p.read_string(r)
		value := p.read_string(r)
		if !p.done(r^) || name == "" || len(name)+len(value) > 65536 do return Failure.Protocol
		context.allocator = c.allocator
		for &item in c.parameters {
			if item.name != name do continue
			delete(item.value)
			item.value = strings.clone(value)
			return nil
		}
		if len(c.parameters) >= 256 do return Failure.Result_Limit
		append(&c.parameters, Parameter{strings.clone(name), strings.clone(value)})
	case 'N':
		d := p.diagnostic(r)
		if r.bad do return Failure.Protocol
		if c.notice != nil do c.notice(&d, c.notice_data)
	case 'A':
		pid := u32(p.read32(r))
		channel := p.read_string(r)
		payload := p.read_string(r)
		if !p.done(r^) || channel == "" do return Failure.Protocol
		if len(c.notifications) >= 1024 || len(channel)+len(payload) > 65536 do return Failure.Result_Limit
		context.allocator = c.allocator
		append(&c.notifications, Notification{pid, strings.clone(channel), strings.clone(payload), c.allocator})
	case:
		return Failure.Protocol
	}
	return nil
}
