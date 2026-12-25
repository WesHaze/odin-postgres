package openssl

import "core:c"
import "core:net"
import "core:strings"

Config :: struct {
	lib: ^Context,
	ca, cert, key: string,
}

Session :: struct {
	lib: ^Context,
	handle: rawptr,
	digest: [64]byte,
	length: int,
}

// Never prompt for a key passphrase from a connection worker.
@(private)
no_prompt :: proc "c" (buf: rawptr, size, rwflag: c.int, user: rawptr) -> c.int {
	return 0
}

@(private)
configure :: proc(a: ^SSL, ctx: rawptr, cfg: Config) -> bool {
	SSL_CTRL_SET_MIN_PROTO_VERSION :: 123
	TLS1_2_VERSION :: 0x0303
	if a.SSL_CTX_ctrl(ctx, SSL_CTRL_SET_MIN_PROTO_VERSION, TLS1_2_VERSION, nil) != 1 do return false
	a.SSL_CTX_set_verify(ctx, 1, nil) // SSL_VERIFY_PEER
	if cfg.ca != "" {
		ca := strings.clone_to_cstring(cfg.ca)
		defer delete(ca)
		if a.SSL_CTX_load_verify_locations(ctx, ca, nil) != 1 do return false
	} else if a.SSL_CTX_set_default_verify_paths(ctx) != 1 {
		return false
	}
	if cfg.cert == "" do return cfg.key == ""
	cert := strings.clone_to_cstring(cfg.cert)
	defer delete(cert)
	key := strings.clone_to_cstring(cfg.key)
	defer delete(key)
	a.SSL_CTX_set_default_passwd_cb(ctx, no_prompt)
	return a.SSL_CTX_use_certificate_chain_file(ctx, cert) == 1 &&
	       a.SSL_CTX_use_PrivateKey_file(ctx, key, 1) == 1 && a.SSL_CTX_check_private_key(ctx) == 1
}

// Use the certificate's signature hash for tls-server-end-point, with the
// SHA-256 substitution from RFC 5929. Never use a configured CA as the leaf.
@(private)
binding :: proc(s: ^Session, cert: rawptr) {
	a := &s.lib.crypto
	nid: c.int
	if a.X509_get_signature_info(cert, &nid, nil, nil, nil) != 1 do return
	name := a.OBJ_nid2sn(nid)
	if name == nil do return
	if string(name) == "MD5" || string(name) == "SHA1" do name = "SHA256"
	algorithm := a.EVP_get_digestbyname(name)
	if algorithm == nil do return
	n: c.uint
	if a.X509_digest(cert, algorithm, &s.digest, &n) == 1 && n <= len(s.digest) do s.length = int(n)
}

Progress :: enum {Done, Read, Write, Again, Closed, Failed}

@(private)
retry :: proc(s: ^Session, rc: c.int) -> Progress {
	switch s.lib.ssl.SSL_get_error(s.handle, rc) {
	case 2: return .Read  // SSL_ERROR_WANT_READ
	case 3: return .Write // SSL_ERROR_WANT_WRITE
	case 6: return .Closed
	}
	return .Failed
}

handshake :: proc(s: ^Session, fd: net.TCP_Socket, name: string, cfg: Config, direct := false) -> bool {
	return prepare(s, fd, name, cfg) && negotiate(s, direct) == .Done
}

prepare :: proc(s: ^Session, fd: net.TCP_Socket, name: string, cfg: Config) -> bool {
	lib := cfg.lib
	if lib == nil || lib.ssl.__handle == nil || name == "" || uintptr(fd) > uintptr(max(c.int)) do return false
	for value in ([]string{name, cfg.ca, cfg.cert, cfg.key}) {
		if strings.index_byte(value, 0) >= 0 do return false
	}
	a := &lib.ssl
	lib.crypto.ERR_clear_error()
	ctx := a.SSL_CTX_new(a.TLS_client_method())
	if ctx == nil do return false
	defer a.SSL_CTX_free(ctx)
	if !configure(a, ctx, cfg) do return false
	h := a.SSL_new(ctx)
	if h == nil do return false
	defer if s.handle == nil do a.SSL_free(h)
	host := strings.clone_to_cstring(name)
	defer delete(host)
	if net.parse_address(name) != nil {
		if lib.crypto.X509_VERIFY_PARAM_set1_ip_asc(a.SSL_get0_param(h), host) != 1 do return false
	} else {
		SSL_CTRL_SET_TLSEXT_HOSTNAME :: 55
		a.SSL_set_hostflags(h, 4) // X509_CHECK_FLAG_NO_PARTIAL_WILDCARDS
		if a.SSL_set1_host(h, host) != 1 || a.SSL_ctrl(h, SSL_CTRL_SET_TLSEXT_HOSTNAME, 0, rawptr(host)) != 1 do return false
	}
	// As in fe-secure-openssl.c, advertise the length-prefixed protocol on
	// both paths. OpenSSL returns zero on success for this particular call.
	protocol := "\x0apostgresql"
	if a.SSL_set_alpn_protos(h, raw_data(protocol), c.uint(len(protocol))) != 0 do return false
	if a.SSL_set_fd(h, c.int(fd)) != 1 do return false
	s.lib, s.handle = lib, h
	return true
}

negotiate :: proc(s: ^Session, direct: bool) -> Progress {
	a, h := &s.lib.ssl, s.handle
	s.lib.crypto.ERR_clear_error()
	rc := a.SSL_connect(h)
	if rc != 1 do return retry(s, rc)
	if a.SSL_get_verify_result(h) != 0 do return .Failed
	protocol := "\x0apostgresql"
	if direct {
		selected: [^]byte
		length: c.uint
		a.SSL_get0_alpn_selected(h, &selected, &length)
		if selected == nil || int(length) != len(protocol)-1 || string(selected[:int(length)]) != protocol[1:] do return .Failed
	}
	cert := a.SSL_get0_peer_certificate(h)
	if cert == nil do return .Failed
	binding(s, cert)
	return .Done
}

close :: proc(s: ^Session) {
	if s.handle != nil do s.lib.ssl.SSL_free(s.handle)
	s^ = {}
}

read :: proc(s: ^Session, data: []byte) -> int {
	n, _ := try_read(s, data)
	return n
}

try_read :: proc(s: ^Session, data: []byte) -> (int, Progress) {
	n: c.size_t
	s.lib.crypto.ERR_clear_error()
	rc := s.lib.ssl.SSL_read_ex(s.handle, raw_data(data), c.size_t(len(data)), &n)
	if rc != 1 do return 0, retry(s, rc)
	return int(n), .Done
}

write :: proc(s: ^Session, data: []byte) -> int {
	n, _ := try_write(s, data)
	return n
}

try_write :: proc(s: ^Session, data: []byte) -> (int, Progress) {
	n: c.size_t
	s.lib.crypto.ERR_clear_error()
	rc := s.lib.ssl.SSL_write_ex(s.handle, raw_data(data), c.size_t(len(data)), &n)
	if rc != 1 do return 0, retry(s, rc)
	return int(n), .Done
}

pending :: proc(s: ^Session) -> bool {
	return s.handle != nil && s.lib.ssl.SSL_pending(s.handle) > 0
}
