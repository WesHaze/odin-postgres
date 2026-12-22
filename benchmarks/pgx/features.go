package main

import (
	"bytes"
	"fmt"
	"github.com/jackc/pgx/v5/pgconn"
)

const copyData = "1,a\n2,b\n3,c\n"
const copyOut = "COPY (SELECT i, 'value' FROM generate_series(1,100) i) TO STDOUT WITH (FORMAT csv)"
const copyIn = "COPY benchmark_copy FROM STDIN WITH (FORMAT csv)"

func consume(h uint64, b []byte) uint64 {
	h ^= uint64(len(b))
	for _, c := range b {
		h = (h ^ uint64(c)) * 1099511628211
	}
	return h
}
func feature(c *pgconn.PgConn, scenario string) uint64 {
	h := uint64(14695981039346656037)
	switch scenario {
	case "Pipeline 8", "Batch 8":
		p := c.StartPipeline(ctx)
		for i := 0; i < 8; i++ {
			p.SendQueryParams("SELECT 123::int4", nil, nil, nil, nil)
			if scenario == "Batch 8" {
				p.SendPipelineSync()
			}
		}
		var flushErr error
		if scenario == "Batch 8" {
			flushErr = p.Flush()
		} else {
			flushErr = p.Sync()
		}
		if err := flushErr; err != nil {
			panic(err)
		}
		for i := 0; i < 8; i++ {
			v, err := p.GetResults()
			if err != nil {
				panic(err)
			}
			r, ok := v.(*pgconn.ResultReader)
			if !ok {
				panic("pipeline result")
			}
			result := r.Read()
			if result.Err != nil || len(result.Rows) != 1 || len(result.Rows[0]) != 1 {
				panic("pipeline shape")
			}
			h = consume(h, result.Rows[0][0])
			if scenario == "Batch 8" {
				v, err := p.GetResults()
				if err != nil {
					panic(err)
				}
				if _, ok := v.(*pgconn.PipelineSync); !ok {
					panic("batch sync")
				}
			}
		}
		if scenario == "Pipeline 8" {
			v, err := p.GetResults()
			if err != nil {
				panic(err)
			}
			if _, ok := v.(*pgconn.PipelineSync); !ok {
				panic("pipeline sync")
			}
		}
		if err := p.Close(); err != nil {
			panic(err)
		}
		return h
	case "Binary int4":
		r := c.ExecParams(ctx, "SELECT 42::int4", nil, nil, nil, []int16{1}).Read()
		if r.Err != nil || len(r.Rows) != 1 || len(r.Rows[0]) != 1 {
			panic("binary result")
		}
		return consume(h, r.Rows[0][0])
	case "COPY OUT 100":
		var b bytes.Buffer
		tag, err := c.CopyTo(ctx, &b, copyOut)
		if err != nil || tag.RowsAffected() != 100 {
			panic("copy out")
		}
		return consume(h, b.Bytes())
	case "COPY IN 3":
		query(c, "TRUNCATE benchmark_copy", 0, 0)
		tag, err := c.CopyFrom(ctx, bytes.NewBufferString(copyData), copyIn)
		if err != nil || tag.RowsAffected() != 3 {
			panic("copy in")
		}
		return query(c, "SELECT count(*), sum(n), string_agg(v, ',' ORDER BY n) FROM benchmark_copy", 1, 3)
	}
	panic(fmt.Sprintf("unknown feature %s", scenario))
}
