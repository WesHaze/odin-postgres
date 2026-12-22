package client

import "core:strings"
import "core:time"
import "../quote"
import "../transport"

// A channel is an identifier for LISTEN, and a bound text value for pg_notify.
@(private)
channel_sql :: proc(c: ^Connection, verb, channel: string) -> Error {
	if channel == "" || len(channel) > 63 do return Failure.Invalid_Parameter
	name, ok := quote.identifier(channel)
	if !ok do return Failure.Invalid_Parameter
	defer delete(name)
	sql := strings.concatenate({verb, " ", name})
	defer delete(sql)
	_, err := exec(c, sql)
	return err
}

listen :: proc(c: ^Connection, channel: string) -> Error {
	return channel_sql(c, "LISTEN", channel)
}

unlisten :: proc(c: ^Connection, channel: string) -> Error {
	return channel_sql(c, "UNLISTEN", channel)
}

notify :: proc(c: ^Connection, channel, payload: string) -> Error {
	_, err := exec(c, "SELECT pg_catalog.pg_notify($1, $2)", channel, payload)
	return err
}

// Zero waits indefinitely. Consume queued events before touching the socket.
wait_notification :: proc(c: ^Connection, timeout: time.Duration = 0) -> (Notification, Error) {
	if c == nil || c.broken do return {}, Failure.State
	if timeout < 0 do return {}, Failure.Invalid_Parameter
	defer if c.broken do publish_broken(c)
	start := time.tick_now()
	for {
		if n, ok := next_notification(c); ok do return n, nil
		if timeout > 0 {
			left := timeout-time.tick_since(start)
			if left <= 0 do return {}, Failure.Timeout
			available, ok := transport.readable(&c.socket, left)
			if !ok {
				c.broken = true
				return {}, Failure.IO
			}
			if !available do return {}, Failure.Timeout
			left = timeout-time.tick_since(start)
			if left <= 0 do return {}, Failure.Timeout
			context.allocator = c.allocator
			if !transport.arm(&c.socket, left) {
				c.broken = true
				return {}, Failure.IO
			}
		}
		c.broken = true
		kind, r, err := receive(c)
		if timeout > 0 && transport.disarm(&c.socket) do return {}, Failure.Timeout
		if err != nil do return {}, err
		if kind == 'E' do return {}, server_error(&r)
		if failure := event(c, kind, &r); failure != nil do return {}, failure
		c.broken = false
	}
}
