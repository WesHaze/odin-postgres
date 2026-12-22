package client

import "core:fmt"
import "core:strings"

// Slots are ordered least to most recently used. A slot keeps its wire
// name when its SQL changes, bounding server-side storage even on errors.
Statement :: struct {
	name, sql: string,
	valid:     bool,
}

@(private)
select_statement :: proc(c: ^Connection, sql: string, count: int) -> ^Statement {
	if c.cache_capacity == 0 || count == 0 || len(sql) > 65536 do return nil
	context.allocator = c.allocator
	for item, i in c.statements {
		if item.sql == sql {
			ordered_remove(&c.statements, i)
			append(&c.statements, item)
			return &c.statements[len(c.statements)-1]
		}
	}
	item: Statement
	if len(c.statements) == c.cache_capacity {
		item = c.statements[0]
		ordered_remove(&c.statements, 0)
		delete(item.sql)
	} else {
		item.name = fmt.aprintf("odin_pg_%d", len(c.statements))
	}
	item.sql = strings.clone(sql)
	item.valid = false
	append(&c.statements, item)
	return &c.statements[len(c.statements)-1]
}

@(private)
clear_statements :: proc(c: ^Connection) {
	context.allocator = c.allocator
	for item in c.statements {
		delete(item.name)
		delete(item.sql)
	}
	delete(c.statements)
	c.statements = nil
}
