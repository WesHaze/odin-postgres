// Benchmark-only pgx adapter. The basic query cases match PQexecParams text results.
package main

import (
	"bufio"
	"context"
	"fmt"
	"os"
	"strconv"
	"time"

	"github.com/jackc/pgx/v5/pgconn"
)

var ctx = context.Background()

const lookup = "SELECT aid, bid, abalance FROM pgbench_accounts WHERE aid = $1"

func connect() *pgconn.PgConn {
	c, err := pgconn.Connect(ctx, "host=127.0.0.1 dbname=postgres user=postgres sslmode=disable")
	if err != nil {
		panic(err)
	}
	return c
}

func query(c *pgconn.PgConn, sql string, rows, cols int, args ...[]byte) uint64 {
	r := c.ExecParams(ctx, sql, args, nil, nil, nil).Read()
	if r.Err != nil {
		panic(r.Err)
	}
	if len(r.Rows) != rows || len(r.FieldDescriptions) != cols {
		panic("unexpected result shape")
	}
	h := uint64(14695981039346656037)
	for _, row := range r.Rows {
		for _, v := range row {
			if v == nil {
				panic("unexpected NULL")
			}
			h ^= uint64(len(v))
			for _, b := range v {
				h = (h ^ uint64(b)) * 1099511628211
			}
		}
	}
	return h
}

func measure(c *pgconn.PgConn, scenario string, arg []byte) (int64, uint64) {
	var hash uint64
	start := time.Now()
	switch scenario {
	case "Pipeline 8", "Batch 8", "Binary int4", "COPY OUT 100", "COPY IN 3":
		hash = feature(c, scenario)
	case "Connect + close":
		if err := connect().Close(ctx); err != nil {
			panic(err)
		}
	case "SELECT 1":
		hash = query(c, "SELECT 1", 1, 1)
	case "Indexed lookup":
		hash = query(c, lookup, 1, 3, arg)
	case "Lookup + reset":
		hash = query(c, lookup, 1, 3, arg)
		query(c, "DISCARD ALL", 0, 0)
	case "100 rows":
		hash = query(c, "SELECT aid, bid, abalance FROM pgbench_accounts WHERE aid >= $1 ORDER BY aid LIMIT 100", 100, 3, arg)
	case "1000 rows":
		hash = query(c, "SELECT aid, bid, abalance FROM pgbench_accounts WHERE aid >= $1 ORDER BY aid LIMIT 1000", 1000, 3, arg)
	case "64 KiB text":
		hash = query(c, "SELECT repeat('abcdefgh',8192)", 1, 1)
	case "Update + rollback":
		query(c, "BEGIN", 0, 0)
		hash = query(c, "UPDATE pgbench_accounts SET abalance = abalance + 1 WHERE aid = $1 RETURNING aid, abalance", 1, 2, arg)
		query(c, "ROLLBACK", 0, 0)
	}
	return time.Since(start).Nanoseconds(), hash
}

func main() {
	c := connect()
	defer c.Close(ctx)
	out := bufio.NewWriter(os.Stdout)
	defer out.Flush()
	for _, label := range []string{"Connect + close", "SELECT 1", "Indexed lookup", "Lookup + reset", "100 rows", "1000 rows", "64 KiB text", "Update + rollback", "Pipeline 8", "Batch 8", "Binary int4", "COPY OUT 100", "COPY IN 3"} {
		if label == "COPY IN 3" {
			query(c, "CREATE TEMP TABLE benchmark_copy (n int, v text)", 0, 0)
		}
		n := 200
		if label == "Connect + close" {
			n = 20
		}
		if label == "Pipeline 8" || label == "Batch 8" || label == "Binary int4" || label == "COPY OUT 100" || label == "COPY IN 3" {
			n = 30
		}
		if label == "1000 rows" {
			n = 50
		}
		for round := -1; round < 6; round++ {
			for i := 0; i < n; i++ {
				arg := []byte(strconv.Itoa(1 + ((round+2)*7919+i*3571)%99000))
				ns, h := measure(c, label, arg)
				if round >= 0 {
					fmt.Fprintf(out, "%s,%d,pgx,%d,%d\n", label, round, ns, h)
				}
			}
		}
	}
}
