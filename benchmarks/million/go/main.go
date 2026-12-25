package main

import (
	"context"
	"database/sql"
	"fmt"
	"os"
	"slices"
	"strconv"
	"sync"
	"time"

	"github.com/jackc/pgx/v5/pgconn"
	_ "github.com/lib/pq"
)

const width = 32
const dsn = "host=127.0.0.1 dbname=postgres user=postgres sslmode=disable"
const lookup = "SELECT aid, bid, abalance FROM pgbench_accounts WHERE aid = $1"

func check(err error) {
	if err != nil {
		panic(err)
	}
}

func main() {
	ctx := context.Background()
	driver := os.Args[1]
	count, err := strconv.Atoi(os.Args[2])
	check(err)
	if count%width != 0 || count < width*100 || count > 1000000 {
		panic("invalid count")
	}
	var db *sql.DB
	if driver == "go-pq" {
		db, err = sql.Open("postgres", dsn+" binary_parameters=yes")
		check(err)
		defer db.Close()
	} else if driver != "pgx" {
		panic("invalid driver")
	}
	times := make([]int64, count)
	var ready, done, closed sync.WaitGroup
	ready.Add(width)
	done.Add(width)
	closed.Add(width)
	start := make(chan struct{})
	stop := make(chan struct{})
	for lane := range width {
		go func() {
			defer closed.Done()
			var pg *pgconn.PgConn
			var conn *sql.Conn
			var e error
			if db == nil {
				pg, e = pgconn.Connect(ctx, dsn)
				check(e)
				defer pg.Close(ctx)
			} else {
				conn, e = db.Conn(ctx)
				check(e)
				defer conn.Close()
			}
			execute := func(i int) {
				id := ((i*width+lane)*7919)%1000000 + 1
				key := strconv.Itoa(id)
				branch := strconv.Itoa((id-1)/100000 + 1)
				var a, b, c string
				if pg != nil {
					r := pg.ExecParams(ctx, lookup, [][]byte{[]byte(key)}, nil, nil, nil).Read()
					check(r.Err)
					if len(r.Rows) != 1 || len(r.Rows[0]) != 3 {
						panic("unexpected shape")
					}
					row := r.Rows[0]
					a, b, c = string(row[0]), string(row[1]), string(row[2])
				} else {
					check(conn.QueryRowContext(ctx, lookup, key).Scan(&a, &b, &c))
				}
				if a != key || b != branch || c != "0" {
					panic("incorrect account")
				}
			}
			for i := range 100 {
				execute(i)
			}
			ready.Done()
			<-start
			per := count / width
			for i := range per {
				t := time.Now()
				execute(i)
				times[lane*per+i] = time.Since(t).Nanoseconds()
			}
			done.Done()
			<-stop
		}()
	}
	ready.Wait()
	t := time.Now()
	close(start)
	done.Wait()
	elapsed := time.Since(t)
	close(stop)
	closed.Wait()
	slices.Sort(times)
	if times[0] <= 0 {
		panic("incomplete sample")
	}
	fmt.Printf("%s,%d,%d,%d,%d,%d,0\n", driver, count, elapsed.Nanoseconds(), times[count/2-1], times[count*95/100-1], times[count*99/100-1])
}
