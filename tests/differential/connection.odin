package main

import "core:c"
import "core:strconv"
import "core:strings"
import "core:time"
import ops "postgres:async"
import ci "postgres:conninfo"
import pg "postgres:client"
import libpq "postgres:tests/libpq"

option :: proc(options: [^]libpq.PQ_Option, key: string) -> string {
	for i := 0; options[i].keyword != nil; i += 1 {
		if string(options[i].keyword) == key && options[i].val != nil do return string(options[i].val)
	}
	return ""
}

compare_uri :: proc(input: cstring, valid: bool) {
	msg: cstring
	opts := libpq.PQconninfoParse(input, &msg)
	defer if msg != nil do libpq.PQfreemem(rawptr(msg))
	defer if opts != nil do libpq.PQconninfoFree(opts)
	actual, err := ci.parse(string(input))
	defer if actual != nil do ci.destroy(actual)
	check((opts != nil) == valid && (err == .None) == valid, string(input))
	if !valid do return
	check(actual.user == option(opts, "user"), "URI user")
	check(actual.password == option(opts, "password"), "URI password")
	check(actual.database == option(opts, "dbname"), "URI database")
	check(actual.application_name == option(opts, "application_name"), "URI application_name")
	hosts := strings.split(option(opts, "host"), ",")
	defer delete(hosts)
	ports := strings.split(option(opts, "port"), ",")
	defer delete(ports)
	check(len(hosts) == len(actual.endpoints), "URI endpoint count")
	for ep, i in actual.endpoints {
		check(ep.host == hosts[i], "URI host")
		port := ports[i%len(ports)]
		expected := 5432
		if port != "" do expected, _ = strconv.parse_int(port, 10)
		check(ep.port == expected, "URI port")
	}
}

// fe-protocol3.c handles ParameterStatus and NotificationResponse even when
// the application is reading query results. Each session notifies itself.
compare_events :: proc(native: ^pg.Connection, pqconn: rawptr) {
	setup :: "SET application_name = 'comparison'; LISTEN compare_events"
	r := libpq.PQexec(pqconn, setup)
	check(r != nil && libpq.PQresultStatus(r) == 1, "libpq listen")
	libpq.PQclear(r)
	_, err := pg.exec(native, "SET application_name = 'comparison'")
	check(err == nil && pg.listen(native, "compare_events") == nil, "Odin listen")
	for key in ([]cstring{"server_version", "application_name", "client_encoding", "standard_conforming_strings"}) {
		actual, present := pg.parameter(native, string(key))
		expected := libpq.PQparameterStatus(pqconn, key)
		check(present && expected != nil && actual == string(expected), "parameter status")
	}
	r = libpq.PQexec(pqconn, "SELECT pg_notify('compare_events', 'hello λ')")
	check(r != nil && libpq.PQresultStatus(r) == 2, "libpq notify")
	libpq.PQclear(r)
	n := libpq.PQnotifies(pqconn)
	check(n != nil && n.be_pid == libpq.PQbackendPID(pqconn), "notification PID")
	defer libpq.PQfreemem(n)
	r = libpq.PQexec(pqconn, "UNLISTEN compare_events")
	check(r != nil && libpq.PQresultStatus(r) == 1, "libpq unlisten")
	libpq.PQclear(r)
	check(pg.notify(native, "compare_events", "hello λ") == nil, "Odin notify")
	// The native session observed both sends. Preserve their arrival order.
	for i in 0..<2 {
		actual, found := pg.next_notification(native)
		defer pg.destroy_notification(&actual)
		check(found && actual.channel == string(n.relname) && actual.payload == string(n.extra), "notification contents")
		check((actual.pid == u32(n.be_pid)) == (i == 0), "notification order")
	}
	_, more := pg.next_notification(native)
	check(!more && libpq.PQnotifies(pqconn) == nil && pg.unlisten(native, "compare_events") == nil, "notification queue drained")
}

// scripts/differential.mjs gives both clients the same service file and
// environment. The service overrides PGAPPNAME, while an explicit dbname
// overrides the service. PGPASSWORD comes from the disposable cluster.
compare_service :: proc() {
	dsn :: "dbname=postgres user=postgres sslmode=disable"
	options, parsed := ci.load(dsn)
	check(parsed == .None, "load service")
	defer ci.destroy(options)
	check(options.service == "comparison" && options.application_name == "service app", "service precedence")
	pqconn := libpq.PQconnectdb(dsn)
	check(pqconn != nil && libpq.PQstatus(pqconn) == 0, "libpq service")
	defer libpq.PQfinish(pqconn)
	native, err := pg.connect(pg.config_from_options(options))
	check(err == nil, "Odin service")
	defer pg.disconnect(native)
	// PG_PROTOCOL_FULL uses major*10000 + minor instead of the wire bits.
	version := c.int(native.protocol_version)
	full := (version >> 16)*10000 + (version & 0xffff)
	check(native.protocol_version == .V3_2 && full == libpq.PQfullProtocolVersion(pqconn), "protocol negotiation")
	compare_query(native, pqconn, "SELECT current_setting('application_name'), current_setting('search_path'), current_database()")
}

// Compare cancellation on two active sessions. A third connection observes
// both PgSleep waits so the test never races query submission.
compare_cancel :: proc(observer: ^pg.Connection, pqconn: rawptr) {
	options, parsed := ci.load("user=postgres dbname=postgres sslmode=disable")
	check(parsed == .None, "cancel fixture options")
	defer ci.destroy(options)
	cfg := pg.config_from_options(options)
	cfg.query_timeout = 10*time.Second
	native, err := pg.connect(cfg)
	check(err == nil, "cancel fixture connect")
	defer pg.disconnect(native)
	check(pg.server_version(native) == int(libpq.PQserverVersion(pqconn)), "server version")
	pid := pg.backend_pid(native)
	check(pid != 0, "native backend PID")
	sql :: "SELECT pg_sleep(5)"
	check(libpq.PQsendQuery(pqconn, sql) == 1, "libpq start sleep")
	query, submitted := ops.start(ops.Query{conn = native, sql = sql})
	check(submitted == nil, "native start sleep")
	start := time.tick_now()
	for {
		n, read := pg.exec(observer, "SELECT 1 FROM pg_stat_activity WHERE pid IN ($1,$2) AND wait_event = 'PgSleep'", pid, i32(libpq.PQbackendPID(pqconn)))
		check(read == nil && time.tick_since(start) < 3*time.Second, "observe active sessions")
		if n == 2 do break
		time.sleep(5*time.Millisecond)
	}
	check(libpq.PQtransactionStatus(pqconn) == 1 && pg.transaction_status(native) == .Active, "active status")
	cancel := libpq.PQcancelCreate(pqconn)
	check(cancel != nil, "libpq create cancel")
	defer libpq.PQcancelFinish(cancel)
	check(libpq.PQcancelBlocking(cancel) == 1, "libpq cancel")
	check(pg.cancel(native) == nil, "native cancel")
	_, failed := ops.finish(query)
	e, cancelled := failed.(pg.Server_Error)
	r := libpq.PQgetResult(pqconn)
	check(r != nil && libpq.PQresultStatus(r) == 7 && cancelled, "cancelled commands")
	defer libpq.PQclear(r)
	check(string(e.code[:]) == "57014" && string(e.code[:]) == string(libpq.PQresultErrorField(r, 'C')), "cancel SQLSTATE")
	check(libpq.PQgetResult(pqconn) == nil, "libpq cancellation boundary")
	check(libpq.PQtransactionStatus(pqconn) == 0 && pg.transaction_status(native) == .Idle, "idle after cancel")
	compare_query(native, pqconn, "SELECT 123 AS recovered_after_cancel")
}

// Compare the same role over SCRAM TCP and a trust-only local socket.
// Validate the expected outcome separately so a connection setup error
// cannot make both implementations appear to reject the right method.
compare_auth :: proc() {
	Case :: struct {dsn: cstring, accepted: bool, password: bool}
	for fixture in ([]Case{
		{"host=127.0.0.1 user=postgres dbname=postgres sslmode=disable require_auth=scram-sha-256", true, true},
		{"host=127.0.0.1 user=postgres dbname=postgres sslmode=disable require_auth=!none,!md5", true, true},
		{"host=127.0.0.1 user=postgres dbname=postgres sslmode=disable require_auth=none", false, false},
		{"host=/var/run/postgresql user=postgres dbname=postgres sslmode=disable require_auth=none", true, false},
		{"host=/var/run/postgresql user=postgres dbname=postgres sslmode=disable require_auth=!none", false, false},
	}) {
		options, parsed := ci.load(string(fixture.dsn))
		check(parsed == .None, "require_auth syntax")
		defer ci.destroy(options)
		pqconn := libpq.PQconnectdb(fixture.dsn)
		check(pqconn != nil && (libpq.PQstatus(pqconn) == 0) == fixture.accepted, "libpq require_auth")
		defer libpq.PQfinish(pqconn)
		native, err := pg.connect(pg.config_from_options(options))
		defer pg.disconnect(native)
		check((err == nil) == fixture.accepted, "Odin require_auth")
		if !fixture.accepted {
			check(err == pg.Error(pg.Failure.Authentication), "authentication policy rejection")
			continue
		}
		check((libpq.PQconnectionUsedPassword(pqconn) != 0) == fixture.password, "libpq password usage")
		check((native.auth_method == .SCRAM) == fixture.password, "Odin authentication method")
	}
}

compare_unix :: proc() {
	pqconn := libpq.PQconnectdb("host=/var/run/postgresql dbname=postgres user=postgres sslmode=disable")
	check(pqconn != nil && libpq.PQstatus(pqconn) == 0, "libpq unix connect")
	defer libpq.PQfinish(pqconn)
	native, err := pg.connect(pg.Config{host = "/var/run/postgresql", user = "postgres", disable_tls = true})
	check(err == nil, "Odin unix connect")
	defer pg.disconnect(native)
	compare_query(native, pqconn, "SELECT 45 AS unix_socket")
}
