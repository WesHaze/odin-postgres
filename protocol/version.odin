package protocol

// PostgreSQL skipped 3.1. As in libpq, request 3.0 by default for compatibility
// with older proxies. 3.2 permits a longer secret in BackendKeyData.
Version :: enum u32 {
	Default = 0,
	V3_0 = 0x30000,
	V3_2 = 0x30002,
}

parse_version :: proc(text: string) -> (Version, bool) {
	switch text {
	case "": return .Default, true
	case "3.0": return .V3_0, true
	case "3.2", "latest": return .V3_2, true
	}
	return .Default, false
}

version_range :: proc(minimum, maximum: Version) -> (lo, hi: Version, ok: bool) {
	lo = .V3_0 if minimum == .Default else minimum
	hi = lo if maximum == .Default else maximum
	ok = (lo == .V3_0 || lo == .V3_2) && (hi == .V3_0 || hi == .V3_2) && lo <= hi
	return
}

// No _pq_ options are sent. A server may only request an actual downgrade
// and may not list unsupported protocol options that the client did not send.
negotiated_version :: proc(r: ^Reader, requested: Version) -> (Version, bool) {
	version := read32(r)
	unsupported := read32(r)
	if !done(r^) || requested != .V3_2 || version != int(Version.V3_0) || unsupported != 0 do return .Default, false
	return .V3_0, true
}

// Store the PID in network byte order followed by the opaque cancellation key.
Backend_Key :: struct {
	data: [4+256]byte,
	length: int,
}

backend_key :: proc(data: []byte, version: Version) -> (key: Backend_Key, ok: bool) {
	if len(data) < 8 || len(data) > len(key.data) do return
	if version != .V3_2 && (version != .V3_0 || len(data) != 8) do return
	key.length = copy(key.data[:], data)
	return key, true
}

cancel_request :: proc(b: ^Buffer, key: ^Backend_Key) -> bool {
	if key.length < 8 || key.length > len(key.data) do return false
	pos := begin(b)
	put32(b, 80877102)
	append(b, ..key.data[:key.length])
	finish(b, pos)
	return true
}

// ParameterStatus supplies server_version as display text. Match libpq's
// pre-10 three-component layout and the two-component layout since 10.
server_version_num :: proc(s: string) -> int {
	parts: [3]int
	count, i := 0, 0
	for count < len(parts) && i < len(s) {
		start := i
		for i < len(s) && s[i] >= '0' && s[i] <= '9' {
			if parts[count] > 9999 do return 0
			parts[count] = parts[count]*10 + int(s[i]-'0')
			i += 1
		}
		if i == start do break
		count += 1
		if i == len(s) || s[i] != '.' do break
		i += 1
	}
	if count == 2 && parts[0] >= 10 do return parts[0]*10000 + parts[1]
	return parts[0]*10000 + parts[1]*100 + parts[2]
}
