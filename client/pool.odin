package client

import "core:mem"
import "core:sync"
import "core:time"

Pool :: struct {
	config:    Config,
	allocator: mem.Allocator,
	mutex:     sync.Mutex,
	changed:   sync.Cond,
	idle:      [dynamic]^Connection,
	stats:     Stats,
	closed:    bool,
}

Stats :: struct {
	total, idle, waiting:          int,
	acquired, discarded, timeouts: u64,
}

stats :: proc(pool: ^Pool) -> Stats {
	sync.mutex_lock(&pool.mutex)
	defer sync.mutex_unlock(&pool.mutex)
	s := pool.stats
	s.idle = len(pool.idle)
	return s
}

// Config strings and the trust store are borrowed until pool_destroy.
pool_create :: proc(config: Config, allocator := context.allocator) -> (^Pool, Error) {
	context.allocator = allocator
	cfg := config
	if cfg.max_connections == 0 do cfg.max_connections = 10
	if cfg.acquire_timeout == 0 do cfg.acquire_timeout = 5*time.Second
	if !valid_config(cfg) || cfg.min_connections < 0 || cfg.max_connections < cfg.min_connections ||
	   cfg.acquire_timeout < 0 || cfg.idle_timeout < 0 || cfg.max_lifetime < 0 {
		return nil, Failure.Invalid_Config
	}
	pool := new(Pool)
	pool.config = cfg
	pool.allocator = allocator
	pool.idle = make([dynamic]^Connection, 0, cfg.max_connections)
	for _ in 0..<cfg.min_connections {
		c, err := connect(cfg)
		if err != nil {
			pool_destroy(pool)
			return nil, err
		}
		append(&pool.idle, c)
		pool.stats.total += 1
	}
	return pool, nil
}

// Stop admission and wake waiters. Existing leases remain valid until release.
// This is safe during concurrent use. Join callers before pool_destroy.
pool_close :: proc(pool: ^Pool) {
	sync.mutex_lock(&pool.mutex)
	defer sync.mutex_unlock(&pool.mutex)
	pool.closed = true
	sync.cond_broadcast(&pool.changed)
}

// The owner must prevent new calls before freeing pool storage.
pool_destroy :: proc(pool: ^Pool) {
	if pool == nil do return
	pool_close(pool)
	sync.mutex_lock(&pool.mutex)
	for pool.stats.waiting != 0 || pool.stats.total != len(pool.idle) {
		sync.cond_wait(&pool.changed, &pool.mutex)
	}
	sync.mutex_unlock(&pool.mutex)
	for c in pool.idle do disconnect(c)
	delete(pool.idle)
	free(pool, pool.allocator)
}

@(private)
expired :: proc(c: ^Connection, cfg: Config) -> bool {
	return cfg.max_lifetime > 0 && time.tick_since(c.born) >= cfg.max_lifetime
}

// Reserve capacity under the mutex. Never hold it across network operations.
acquire :: proc(pool: ^Pool) -> (^Connection, Error) {
	start := time.tick_now()
	cfg := pool.config
	sync.mutex_lock(&pool.mutex)
	defer sync.mutex_unlock(&pool.mutex)
	for {
		if pool.closed do return nil, Failure.Closed
		left := cfg.acquire_timeout - time.tick_since(start)
		if left <= 0 {
			pool.stats.timeouts += 1
			return nil, Failure.Timeout
		}
		if len(pool.idle) > 0 {
			// Rotate through idle sessions so even a quiet pool checks old leases.
			c := pool.idle[0]
			ordered_remove(&pool.idle, 0)
			age := time.tick_since(c.idle)
			stale := expired(c, cfg) || cfg.idle_timeout > 0 && age >= cfg.idle_timeout && pool.stats.total > cfg.min_connections
			if stale || age >= time.Second {
				sync.mutex_unlock(&pool.mutex)
				if !stale {
					_, err := exec_connection(c, "SELECT 1")
					stale = err != nil
				}
				if stale do disconnect(c)
				sync.mutex_lock(&pool.mutex)
				if stale {
					pool.stats.total -= 1
					pool.stats.discarded += 1
					sync.cond_broadcast(&pool.changed)
					continue
				}
				if pool.closed {
					append(&pool.idle, c)
					sync.cond_broadcast(&pool.changed)
					return nil, Failure.Closed
				}
			}
			pool.stats.acquired += 1
			c.lease_id = pool.stats.acquired
			return c, nil
		}
		if pool.stats.total < cfg.max_connections {
			pool.stats.total += 1
			sync.mutex_unlock(&pool.mutex)
			c, err := connect(cfg, pool.allocator)
			sync.mutex_lock(&pool.mutex)
			if err != nil {
				pool.stats.total -= 1
				sync.cond_broadcast(&pool.changed)
				return nil, err
			}
			if pool.closed {
				append(&pool.idle, c)
				sync.cond_broadcast(&pool.changed)
				return nil, Failure.Closed
			}
			pool.stats.acquired += 1
			c.lease_id = pool.stats.acquired
			return c, nil
		}
		pool.stats.waiting += 1
		sync.cond_wait_with_timeout(&pool.changed, &pool.mutex, left)
		pool.stats.waiting -= 1
		if pool.closed do sync.cond_broadcast(&pool.changed)
	}
}

// A lease must be released exactly once, to its original pool.
release :: proc(pool: ^Pool, c: ^Connection) {
	reuse := !c.broken && c.status == 'I' && !expired(c, pool.config)
	if reuse {
		_, err := exec_connection(c, "DISCARD ALL")
		clear_statements(c)
		clear_notifications(c)
		reuse = err == nil && !c.broken && c.status == 'I'
	}
	if !reuse do disconnect(c)
	sync.mutex_lock(&pool.mutex)
	defer sync.mutex_unlock(&pool.mutex)
	if reuse {
		c.idle = time.tick_now()
		append(&pool.idle, c)
	} else {
		pool.stats.total -= 1
		pool.stats.discarded += 1
	}
	if pool.closed {
		sync.cond_broadcast(&pool.changed)
	} else {
		sync.cond_signal(&pool.changed)
	}
}

query_pool :: proc(pool: ^Pool, sql: string, args: ..Param) -> (result: Result, err: Error) {
	c := acquire(pool) or_return
	defer release(pool, c)
	return query_connection(c, sql, ..args)
}

exec_pool :: proc(pool: ^Pool, sql: string, args: ..Param) -> (count: i64, err: Error) {
	c := acquire(pool) or_return
	defer release(pool, c)
	return exec_connection(c, sql, ..args)
}

query :: proc{query_connection, query_pool, query_transaction}
exec :: proc{exec_connection, exec_pool, exec_transaction}
