package codec

import "core:strings"

@(private)
array_space :: proc(ch: byte) -> bool {
	return ch == ' ' || ch >= '\t' && ch <= '\r'
}

// ReadArrayToken in PostgreSQL's arrayfuncs.c distinguishes unquoted NULL
// from escaped or quoted text. Whitespace after an escape is significant.
@(private)
array_element :: proc(s: string, buf: []byte, index: ^int) -> (cell: Cell, ok: bool) {
	i := index^
	quoted := s[i] == '"'
	if quoted do i += 1
	start, pos, significant := i, i, i
	escaped := false
	for i < len(s) {
		ch := s[i]
		if quoted && ch == '"' || !quoted && ch == ',' do break
		if ch == '\\' {
			i += 1
			if i == len(s) do return
			escaped = true
			significant = pos+1
		} else if !quoted && (ch == '{' || ch == '}' || ch == '"') {
			return
		} else if quoted || !array_space(ch) {
			significant = pos+1
		}
		buf[pos] = s[i]
		pos += 1
		i += 1
	}
	if quoted {
		if i == len(s) do return
		i += 1
		for i < len(s) && array_space(s[i]) do i += 1
	} else if significant == start {
		return
	}
	index^ = i
	text := string(buf[start:significant])
	is_null := !quoted && !escaped && len(text) == 4 && strings.equal_fold(text, "NULL")
	return Cell{text, is_null}, true
}

// Parse one-dimensional, default-bound arrays. Each appended cell borrows
// buf. Discard newly appended cells on failure but keep any previous cells.
parse_array :: proc(s: string, buf: []byte, values: ^[dynamic]Cell) -> (ok: bool) {
	if len(buf) < len(s) || strings.index_byte(s, 0) >= 0 do return false
	raw := strings.trim(s, " \t\r\n\v\f")
	if len(raw) < 2 || raw[0] != '{' || raw[len(raw)-1] != '}' do return false
	body := raw[1:len(raw)-1]
	previous := len(values)
	defer if !ok do resize(values, previous)
	i := 0
	for {
		for i < len(body) && array_space(body[i]) do i += 1
		if i == len(body) do return len(values) == previous
		cell := array_element(body, buf, &i) or_return
		append(values, cell)
		if i == len(body) do return true
		if body[i] != ',' do return false
		i += 1
	}
}
