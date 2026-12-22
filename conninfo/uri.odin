package conninfo

import "core:strings"

@(private)
hex_digit :: proc(ch: byte) -> (byte, Error) {
	if ch >= '0' && ch <= '9' do return ch-'0', .None
	if ch >= 'a' && ch <= 'f' do return ch-'a'+10, .None
	if ch >= 'A' && ch <= 'F' do return ch-'A'+10, .None
	return 0, .Encoding
}

@(private)
decode :: proc(raw: string) -> (value: string, err: Error) {
	// fe-connect.c strips surrounding spaces before percent decoding.
	// Embedded spaces must be encoded, including in the database name.
	s := strings.trim(raw, " ")
	if strings.index_byte(s, ' ') >= 0 do return "", .Encoding
	if strings.index_byte(s, '%') < 0 do return s, .None
	buf := make([]byte, len(s))
	n := 0
	for i := 0; i < len(s); i += 1 {
		ch := s[i]
		if ch == '%' {
			if i+2 >= len(s) do return "", .Encoding
			hi := hex_digit(s[i+1]) or_return
			lo := hex_digit(s[i+2]) or_return
			ch = hi*16+lo
			if ch == 0 do return "", .Encoding
			i += 2
		}
		buf[n] = ch
		n += 1
	}
	return string(buf[:n]), .None
}

// Split delimiters before decoding. Port placeholders maintain host alignment.
@(private)
uri :: proc(f: ^Fields, s: string) -> Error {
	authority, query := s, ""
	if i := strings.index_byte(s, '?'); i >= 0 {
		authority, query = s[:i], s[i+1:]
	}
	if i := strings.index_byte(authority, '/'); i >= 0 {
		if i+1 < len(authority) do set(f, "dbname", decode(authority[i+1:]) or_return) or_return
		authority = authority[:i]
	}
	if i := strings.index_byte(authority, '@'); i >= 0 {
		user := authority[:i]
		if j := strings.index_byte(user, ':'); j >= 0 {
			if j+1 < len(user) do set(f, "password", decode(user[j+1:]) or_return) or_return
			user = user[:j]
		}
		if user != "" do set(f, "user", decode(user) or_return) or_return
		authority = authority[i+1:]
	}
	if authority != "" {
		hosts, ports: strings.Builder
		for part, i in strings.split(authority, ",") {
			host, port := part, ""
			if strings.has_prefix(part, "[") {
				end := strings.index_byte(part, ']')
				if end < 2 do return .Syntax
				host = part[1:end]
				if end+1 < len(part) {
					if part[end+1] != ':' do return .Syntax
					port = part[end+2:]
				}
			} else if colon := strings.index_byte(part, ':'); colon >= 0 {
				host, port = part[:colon], part[colon+1:]
			}
			if i > 0 {
				strings.write_byte(&hosts, ',')
				strings.write_byte(&ports, ',')
			}
			strings.write_string(&hosts, decode(host) or_return)
			strings.write_string(&ports, decode(port) or_return)
		}
		if len(strings.to_string(hosts)) > 0 do set(f, "host", strings.to_string(hosts)) or_return
		if len(strings.to_string(ports)) > 0 do set(f, "port", strings.to_string(ports)) or_return
	}
	for pair in strings.split_iterator(&query, "&") {
		i := strings.index_byte(pair, '=')
		if i < 1 || strings.index_byte(pair[i+1:], '=') >= 0 do return .Syntax
		key := decode(pair[:i]) or_return
		value := decode(pair[i+1:]) or_return
		if key == "ssl" && value == "true" {
			key, value = "sslmode", "require"
		}
		set(f, key, value) or_return
	}
	return .None
}
