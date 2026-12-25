package main

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:sync"
import "core:thread"
import "core:time"
import ops "postgres:async"
import pg "postgres:client"
import pq "postgres:tests/libpq"

WIDTH :: 32
WARM :: 100
SQL :: "SELECT aid, bid, abalance FROM pgbench_accounts WHERE aid = $1"

Lane :: struct {
	index: int,
	driver: string,
	cfg: pg.Config,
	c: ^pg.Connection,
	lib: rawptr,
	barrier: ^sync.Barrier,
	times: []i64,
	buffer: [16]byte,
	arg: string,
	branch: string,
	pending: ^pg.Pending,
	started: time.Tick,
}

key :: proc(l: ^Lane, i: int) {
	id := ((i*WIDTH+l.index)*7919)%1000000+1
	l.arg = strconv.write_int(l.buffer[:12], i64(id), 10)
	l.buffer[len(l.arg)] = 0
	l.branch = strconv.write_int(l.buffer[12:], i64((id-1)/100000+1), 10)
}

open :: proc(l: ^Lane) {
	if l.driver == "libpq" || l.driver == "pq-loop" {
		l.lib = pq.PQconnectdb("host=127.0.0.1 dbname=postgres user=postgres sslmode=disable gssencmode=disable")
		assert(l.lib != nil && pq.PQstatus(l.lib) == 0)
		if l.driver == "pq-loop" do assert(pq.PQsetnonblocking(l.lib, 1) == 0)
	} else {
		c, err := pg.connect(l.cfg)
		assert(err == nil)
		l.c = c
	}
}

close :: proc(l: ^Lane) {
	if l.lib != nil {
		pq.PQfinish(l.lib)
	} else {
		pg.disconnect(l.c)
	}
}

verify :: proc(l: ^Lane, r: ^pg.Result) {
	assert(r.rows == 1 && len(r.cells) == 3 && r.cells[0].text == l.arg &&
	       r.cells[1].text == l.branch && r.cells[2].text == "0")
	pg.destroy(r)
}

verify_pq :: proc(l: ^Lane, res: rawptr) {
	assert(res != nil && pq.PQresultStatus(res) == 2 && pq.PQntuples(res) == 1 && pq.PQnfields(res) == 3)
	assert(string(pq.PQgetvalue(res, 0, 0)) == l.arg && string(pq.PQgetvalue(res, 0, 1)) == l.branch &&
	       string(pq.PQgetvalue(res, 0, 2)) == "0")
	pq.PQclear(res)
}

execute :: proc(l: ^Lane) {
	if l.lib != nil {
		arg := cstring(raw_data(l.arg))
		res := pq.PQexecParams(l.lib, SQL, 1, nil, &arg, nil, nil, 0)
		verify_pq(l, res)
	} else if l.driver == "async" {
		args := [1]pg.Param{l.arg}
		op, queued := ops.start(ops.Query{conn = l.c, sql = SQL, args = args[:]})
		assert(queued == nil)
		value, err := ops.finish(op)
		assert(err == nil)
		r := value.(pg.Result)
		verify(l, &r)
	} else {
		r, err := pg.query(l.c, SQL, l.arg)
		assert(err == nil)
		verify(l, &r)
	}
}

worker :: proc(data: rawptr) {
	l := (^Lane)(data)
	open(l)
	defer close(l)
	for i in 0..<WARM {
		key(l, i)
		execute(l)
	}
	sync.barrier_wait(l.barrier)
	sync.barrier_wait(l.barrier)
	for &ns, i in l.times {
		start := time.tick_now()
		key(l, i)
		execute(l)
		ns = i64(time.tick_since(start))
	}
	sync.barrier_wait(l.barrier)
}

submit :: proc(l: ^Lane, i: int) {
	l.started = time.tick_now()
	key(l, i)
	op, err := pg.begin_query(l.c, SQL, l.arg)
	assert(err == nil)
	l.pending = op
}

// Refill each lane independently as soon as its result arrives.
drive :: proc(lanes: []Lane, count: int) {
	completed: [WIDTH]int
	waiting: [WIDTH]^pg.Pending
	for &l in lanes do submit(&l, 0)
	for {
		n := 0
		for &l, i in lanes {
			if completed[i] == count do continue
			if pg.advance(l.pending) == .Done {
				value, err := pg.finish(l.pending)
				assert(err == nil)
				r := value.(pg.Result)
				verify(&l, &r)
				l.times[completed[i]] = i64(time.tick_since(l.started))
				completed[i] += 1
				if completed[i] == count do continue
				submit(&l, completed[i])
			}
			waiting[n] = l.pending
			n += 1
		}
		if n == 0 do return
		assert(pg.wait_any(waiting[:n]) == nil)
	}
}

main :: proc() {
	assert(len(os.args) == 3)
	driver := os.args[1]
	assert(driver == "pq-loop" || driver == "loop" || driver == "async" || driver == "sync" || driver == "libpq")
	count, valid := strconv.parse_int(os.args[2])
	assert(valid && count%WIDTH == 0 && count >= WIDTH*WARM && count <= 1000000)
	ns := make([]i64, count)
	defer delete(ns)
	pass := os.get_env("PGPASSWORD", context.allocator)
	defer delete(pass)
	lanes: [WIDTH]Lane
	b: sync.Barrier
	sync.barrier_init(&b, WIDTH+1)
	for &l, i in lanes {
		l.index, l.driver, l.barrier = i, driver, &b
		l.cfg = {host = "127.0.0.1", user = "postgres", password = pass, disable_tls = true}
		l.times = ns[i*(count/WIDTH):][:count/WIDTH]
	}
	elapsed: time.Duration
	if driver == "loop" || driver == "pq-loop" {
		run := drive_pq if driver == "pq-loop" else drive
		for &l in lanes do open(&l)
		run(lanes[:], WARM)
		start := time.tick_now()
		run(lanes[:], count/WIDTH)
		elapsed = time.tick_since(start)
		for &l in lanes do close(&l)
	} else {
		workers: [WIDTH]^thread.Thread
		for &w, i in workers {
			w = thread.create_and_start_with_data(&lanes[i], worker)
			assert(w != nil)
		}
		sync.barrier_wait(&b)
		start := time.tick_now()
		sync.barrier_wait(&b)
		sync.barrier_wait(&b)
		elapsed = time.tick_since(start)
		for w in workers {
			thread.join(w)
			thread.destroy(w)
		}
	}
	slice.sort(ns)
	assert(ns[0] > 0)
	fmt.printfln("%s,%d,%d,%d,%d,%d,%d", driver, count, i64(elapsed), ns[count/2-1],
		ns[count*95/100-1], ns[count*99/100-1], pq.PQlibVersion())
}
