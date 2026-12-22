package client

import "core:crypto/cert_store"
import "core:net"
import "core:sync"
import "core:time"
import "../transport"

// Protocol 3.0 BackendKeyData contains a PID followed by a four-byte secret.
// Keep the original peer so a new DNS answer cannot redirect cancellation.
Cancel_Info :: struct {
	peer:      net.Endpoint,
	key:       [8]byte,
	name:      string,
	roots:     ^cert_store.Store,
	available: bool,
}

Activity :: struct {
	mutex:     sync.Mutex,
	active:    bool,
	requested: bool,
}

@(private)
mark_active :: proc(c: ^Connection) {
	sync.mutex_lock(&c.activity.mutex)
	c.activity.active = true
	c.activity.requested = false
	sync.mutex_unlock(&c.activity.mutex)
}

// A cancel request can race successful completion. Never lend a connection
// to the next query when delivery is ambiguous.
@(private)
finish_activity :: proc(c: ^Connection, err: Error) {
	sync.mutex_lock(&c.activity.mutex)
	defer sync.mutex_unlock(&c.activity.mutex)
	c.activity.active = false
	if c.activity.requested {
		e, ok := err.(Server_Error)
		if !ok || string(e.code[:]) != "57014" do c.broken = true
	}
}

// May run concurrently with a query. Keep the connection exclusively
// leased until both calls return. Only the query's result confirms cancellation.
cancel :: proc(c: ^Connection, timeout := 5*time.Second) -> Error {
	if c == nil || timeout <= 0 do return Failure.Invalid_Config
	sync.mutex_lock(&c.activity.mutex)
	defer sync.mutex_unlock(&c.activity.mutex)
	if !c.activity.active || c.activity.requested do return Failure.State
	info := c.cancel_info
	if !info.available || info.peer.address == nil do return Failure.Unsupported
	s := new(transport.Socket)
	defer free(s)
	start := time.tick_now()
	ok, expired := transport.open(s, "", 0, timeout, info.peer)
	if expired do return Failure.Timeout
	if !ok do return Failure.Connect
	defer transport.close(s)
	left := timeout - time.tick_since(start)
	if left <= 0 || !transport.arm(s, left) do return Failure.Timeout
	c.activity.requested = true
	err := send_cancel(s, info)
	if transport.disarm(s) do return Failure.Timeout
	return err
}

@(private)
send_cancel :: proc(s: ^transport.Socket, info: Cancel_Info) -> Error {
	if info.name != "" && !transport.upgrade(s, info.name, info.roots) do return Failure.TLS
	data := make([]byte, 16)
	defer delete(data)
	copy(data, transmute([]byte)string("\x00\x00\x00\x10\x04\xd2\x16\x2e"))
	for v, i in info.key do data[8+i] = v
	if !transport.write_all(s, data) do return Failure.IO
	// The backend closes the secondary connection without a reply.
	if transport.read_all(s, data[:1]) do return Failure.Protocol
	return nil
}
