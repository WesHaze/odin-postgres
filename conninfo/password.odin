package conninfo

import "core:fmt"
import "core:os"
import "core:strings"

// Explicit environment/file access. Supplied fields override PG* variables.
load :: proc(input := "", allocator := context.allocator) -> (^Options, Error) {
	return parse_internal(input, true, allocator)
}

@(private)
environment :: proc(f: ^Fields) {
	a := context.allocator
	f.service = os.get_env("PGSERVICE", a)
	f.options = os.get_env("PGOPTIONS", a)
	f.client_encoding = os.get_env("PGCLIENTENCODING", a)
	f.min_protocol_version = os.get_env("PGMINPROTOCOLVERSION", a)
	f.max_protocol_version = os.get_env("PGMAXPROTOCOLVERSION", a)
	f.host = os.get_env("PGHOST", a)
	f.hostaddr = os.get_env("PGHOSTADDR", a)
	f.port = os.get_env("PGPORT", a)
	f.user = os.get_env("PGUSER", a)
	if f.user == "" do f.user = os.get_env("USERNAME" if ODIN_OS == .Windows else "USER", a)
	f.dbname = os.get_env("PGDATABASE", a)
	f.password = os.get_env("PGPASSWORD", a)
	f.passfile = os.get_env("PGPASSFILE", a)
	f.application_name = os.get_env("PGAPPNAME", a)
	f.connect_timeout = os.get_env("PGCONNECT_TIMEOUT", a)
	f.sslmode = os.get_env("PGSSLMODE", a)
	f.require_auth = os.get_env("PGREQUIREAUTH", a)
	f.sslnegotiation = os.get_env("PGSSLNEGOTIATION", a)
	f.sslcert = os.get_env("PGSSLCERT", a)
	f.sslkey = os.get_env("PGSSLKEY", a)
	f.sslrootcert = os.get_env("PGSSLROOTCERT", a)
	f.channel_binding = os.get_env("PGCHANNELBINDING", a)
	f.target_session_attrs = os.get_env("PGTARGETSESSIONATTRS", a)
}

// Return the first matching password. The caller owns the unescaped string.
match_password :: proc(contents, host: string, port: int, database, user: string, allocator := context.allocator) -> (string, bool) {
	buf: [32]byte
	parts := [4]string{host, fmt.bprintf(buf[:], "%d", port), database, user}
	lines := contents
	for line in strings.split_iterator(&lines, "\n") {
		if line == "" || line[0] == '#' || strings.index_byte(line, 0) >= 0 do continue
		i, matched := match_fields(line, parts)
		if !matched do continue
		end := len(line)
		if end > i && line[end-1] == '\r' do end -= 1
		out: strings.Builder
		strings.builder_init(&out, allocator)
		for i < end {
			if line[i] == ':' do break
			if line[i] == '\\' && i+1 < end do i += 1
			strings.write_byte(&out, line[i])
			i += 1
		}
		return strings.to_string(out), true
	}
	return "", false
}

@(private)
match_fields :: proc(line: string, parts: [4]string) -> (int, bool) {
	i := 0
	for target in parts {
		if i+1 < len(line) && line[i:i+2] == "*:" {
			i += 2
			continue
		}
		j := 0
		for i < len(line) && line[i] != ':' {
			if line[i] == '\\' do i += 1
			if i == len(line) || j == len(target) || line[i] != target[j] do return 0, false
			j += 1
			i += 1
		}
		if i == len(line) || j != len(target) do return 0, false
		i += 1
	}
	return i, true
}

@(private)
passwords :: proc(o: ^Options) -> Error {
	path := o.passfile
	if path == "" {
		when ODIN_OS == .Windows {
			base := os.get_env("APPDATA", context.allocator)
			if base == "" do return .None
			path = fmt.aprintf("%s\\postgresql\\pgpass.conf", base)
		} else {
			base, err := os.user_home_dir(context.allocator)
			if err != nil || base == "" do return .None
			path = fmt.aprintf("%s/.pgpass", base)
		}
	}
	file, err := os.open(path)
	if err != nil do return .None
	defer os.close(file)
	info, stat_err := os.fstat(file, context.allocator)
	if stat_err != nil || info.type != .Regular || info.size > 16*1024*1024 do return .None
	when ODIN_OS != .Windows {
		if transmute(u32)info.mode & 0o077 != 0 do return .None
	}
	data, read_err := os.read_entire_file(file, context.allocator)
	if read_err != nil do return .Passfile
	for &ep in o.endpoints {
		ep.password, _ = match_password(string(data), ep.host, ep.port, o.database, o.user)
	}
	return .None
}
