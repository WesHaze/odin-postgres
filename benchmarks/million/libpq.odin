package main

import "core:net"
import "core:time"
import pq "postgres:tests/libpq"
import wire "postgres:transport"

send_pq :: proc(l: ^Lane, i: int) {
	l.started = time.tick_now()
	key(l, i)
	arg := cstring(raw_data(l.arg))
	assert(pq.PQsendQueryParams(l.lib, SQL, 1, nil, &arg, nil, nil, 0) == 1)
}

// Same single-thread refill policy as drive. Consume the final null result
// before reusing a libpq connection, even if a row arrived in an earlier read.
drive_pq :: proc(lanes: []Lane, count: int) {
	completed: [WIDTH]int
	received: [WIDTH]bool
	waiting: [WIDTH]wire.Poll_FD
	for &l in lanes do send_pq(&l, 0)
	for {
		n := 0
		again := false
		for &l, i in lanes {
			if completed[i] == count do continue
			flush := pq.PQflush(l.lib)
			assert(flush >= 0)
			assert(pq.PQconsumeInput(l.lib) == 1)
			for pq.PQisBusy(l.lib) == 0 {
				res := pq.PQgetResult(l.lib)
				if res != nil {
					assert(!received[i])
					verify_pq(&l, res)
					received[i] = true
					continue
				}
				assert(received[i])
				received[i] = false
				l.times[completed[i]] = i64(time.tick_since(l.started))
				completed[i] += 1
				if completed[i] < count {
					send_pq(&l, completed[i])
					again = true
				}
				break
			}
			if completed[i] == count do continue
			waiting[n] = wire.poll_fd(net.TCP_Socket(pq.PQsocket(l.lib)), flush == 1)
			n += 1
		}
		if n == 0 do return
		if !again do assert(wire.poll_many(waiting[:n], 10000) > 0)
	}
}
