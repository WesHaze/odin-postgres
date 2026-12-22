package client

import "core:crypto/cert_store"
import "core:net"
import "core:sync"
import "core:time"
import p "../protocol"
import "../transport"
import "../transport/openssl"

// Keep the original peer so a new DNS answer cannot redirect cancellation.
Cancel_Info :: struct {
	external: openssl.Config,
	direct_tls: bool,
	path: string,
	port: int,
	peer:      net.Endpoint,
	key:       p.Backend_Key,
	name:      string,
	roots:     ^cert_store.Store,
}

Activity :: struct {
	mutex:     sync.Mutex,
	active:    bool,
	requested: bool,
	confirmed: bool,
	last_status: Transaction_Status,
}

@(private)
mark_active :: proc(c: ^Connection) {
	sync.mutex_lock(&c.activity.mutex)
	c.activity.active = true
	c.activity.requested = false
	c.activity.confirmed = false
	sync.mutex_unlock(&c.activity.mutex)
}

// Record evidence while consuming the command that failed. In a pipeline or
// script the outer exchange can return success despite an individual 57014.
@(private)
exchange_error :: proc(c: ^Connection, r: ^p.Reader) -> Error {
	err := server_error(r)
	if e, ok := err.(Server_Error); ok && string(e.code[:]) == "57014" {
		sync.mutex_lock(&c.activity.mutex)
		c.activity.confirmed = c.activity.requested
		sync.mutex_unlock(&c.activity.mutex)
	}
	return err
}

// A cancel request can race successful completion. Never lend a connection
// to the next query when delivery is ambiguous.
@(private)
finish_activity :: proc(c: ^Connection) {
	sync.mutex_lock(&c.activity.mutex)
	defer sync.mutex_unlock(&c.activity.mutex)
	c.activity.active = false
	if c.activity.requested && !c.activity.confirmed do c.broken = true
	c.activity.last_status = completed_status(c)
}

// May run concurrently with a query. Keep the connection exclusively
// leased until both calls return. Only the query's result confirms cancellation.
cancel :: proc(c: ^Connection, timeout := 5*time.Second) -> Error {
	if c == nil || timeout <= 0 do return Failure.Invalid_Config
	sync.mutex_lock(&c.activity.mutex)
	defer sync.mutex_unlock(&c.activity.mutex)
	if !c.activity.active || c.activity.requested do return Failure.State
	info := &c.cancel_info
	if info.key.length == 0 || info.peer.address == nil && info.path == "" do return Failure.Unsupported
	s := new(transport.Socket)
	defer free(s)
	start := time.tick_now()
	ok, expired := transport.open(s, info.path, info.port, timeout, info.peer)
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
send_cancel :: proc(s: ^transport.Socket, info: ^Cancel_Info) -> Error {
	if info.name != "" && !transport.upgrade(s, info.name, info.roots, info.external, info.direct_tls) do return Failure.TLS
	data: p.Buffer
	defer delete(data)
	if !p.cancel_request(&data, &info.key) do return Failure.Protocol
	if !transport.write_all(s, data[:]) do return Failure.IO
	// The backend closes the secondary connection without a reply.
	if transport.read_all(s, data[:1]) do return Failure.Protocol
	return nil
}
