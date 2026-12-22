package conninfo

import "core:fmt"
import "core:os"
import "core:strings"

// Resolve a named service from caller-provided bytes without reading the
// environment, service files or password files. Options retain their own copy.
parse_service :: proc(input, contents: string, allocator := context.allocator) -> (^Options, Error) {
	return parse_internal(input, false, allocator, contents)
}

// Like fe-connect.c parseServiceFile, stop at the next section and let the
// first occurrence in the selected section win. Explicit options always win,
// including an explicitly empty password.
@(private)
service_section :: proc(f: ^Fields, contents: string) -> (found: bool, err: Error) {
	if len(contents) > 1024*1024 || strings.index_byte(contents, 0) >= 0 do return false, .Service
	lines := contents
	for raw in strings.split_iterator(&lines, "\n") {
		if len(raw) >= 1023 do return false, .Service
		line := strings.trim_space(raw)
		if len(line) == 0 || line[0] == '#' do continue
		if line[0] == '[' {
			if found do break
			end := strings.index_byte(line, ']')
			found = end > 1 && line[1:end] == f.service
			continue
		}
		if !found do continue
		pos := strings.index_byte(line, '=')
		if pos <= 0 do return false, .Service
		key := line[:pos]
		if key == "service" do return false, .Service
		if !f.specified[key] do set(f, key, strings.clone(line[pos+1:])) or_return
	}
	return
}

@(private)
service_file :: proc(f: ^Fields, path: string) -> (bool, Error) {
	file, err := os.open(path)
	if err != nil do return false, .Service
	defer os.close(file)
	info, stat_err := os.fstat(file, context.allocator)
	if stat_err != nil || info.type != .Regular || info.size > 1024*1024 do return false, .Service
	data, read_err := os.read_entire_file(file, context.allocator)
	if read_err != nil do return false, .Service
	return service_section(f, string(data))
}

@(private)
load_service :: proc(f: ^Fields) -> Error {
	path := os.get_env("PGSERVICEFILE", context.allocator)
	explicit := path != ""
	if !explicit {
		when ODIN_OS == .Windows {
			base := os.get_env("APPDATA", context.allocator)
			if base != "" do path = fmt.aprintf("%s\\postgresql\\.pg_service.conf", base)
		} else {
			base, err := os.user_home_dir(context.allocator)
			if err == nil && base != "" do path = fmt.aprintf("%s/.pg_service.conf", base)
		}
	}
	if explicit || path != "" && os.exists(path) {
		found := service_file(f, path) or_return
		if found do return .None
	}
	// A native application has no libpq installation directory. Use the
	// system directory only if the application has specified one.
	dir := os.get_env("PGSYSCONFDIR", context.allocator)
	if dir != "" {
		found := service_file(f, fmt.aprintf("%s/pg_service.conf", dir)) or_return
		if found do return .None
	}
	return .Service
}
