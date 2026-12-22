package client

import "core:sync"
import p "../protocol"

// The PID and secret arrive together, but callers only need the public PID.
backend_pid :: proc(c: ^Connection) -> u32 {
	if c == nil || c.cancel_info.key.length < 8 do return 0
	return u32(p.load_integer(c.cancel_info.key.data[:4]))
}

server_version :: proc(c: ^Connection) -> int {
	if c == nil do return 0
	version, _ := parameter(c, "server_version")
	return p.server_version_num(version)
}

Transaction_Status :: enum {Unknown, Idle, Active, In_Transaction, In_Error}

// Snapshot the published status without reading a worker's mutable buffers.
// Keep the connection alive and leased while polling an active operation.
transaction_status :: proc(c: ^Connection) -> Transaction_Status {
	if c == nil do return .Unknown
	sync.mutex_lock(&c.activity.mutex)
	defer sync.mutex_unlock(&c.activity.mutex)
	if c.activity.active do return .Active
	return c.activity.last_status
}

@(private)
publish_broken :: proc(c: ^Connection) {
	sync.mutex_lock(&c.activity.mutex)
	c.activity.last_status = .Unknown
	sync.mutex_unlock(&c.activity.mutex)
}

@(private)
completed_status :: proc(c: ^Connection) -> Transaction_Status {
	if c.broken do return .Unknown
	switch c.status {
	case 'I': return .Idle
	case 'T': return .In_Transaction
	case 'E': return .In_Error
	}
	return .Unknown
}
