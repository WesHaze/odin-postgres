// Optional OpenSSL 3 bindings. The application explicitly supplies both
// library paths, independently of any connection string or environment options.
package openssl

import "core:c"
import "core:dynlib"
import "core:reflect"
import "core:strings"

Context :: struct {
	ssl: SSL,
	crypto: Crypto,
}

@(private)
SSL :: struct {
	__handle: dynlib.Library,
	TLS_client_method: proc "c" () -> rawptr,
	SSL_CTX_new: proc "c" (method: rawptr) -> rawptr,
	SSL_CTX_free: proc "c" (ctx: rawptr),
	SSL_CTX_ctrl: proc "c" (ctx: rawptr, cmd: c.int, arg: c.long, ptr: rawptr) -> c.long,
	SSL_CTX_set_verify: proc "c" (ctx: rawptr, mode: c.int, callback: rawptr),
	SSL_CTX_set_default_verify_paths: proc "c" (ctx: rawptr) -> c.int,
	SSL_CTX_load_verify_locations: proc "c" (ctx: rawptr, file, path: cstring) -> c.int,
	SSL_CTX_use_certificate_chain_file: proc "c" (ctx: rawptr, path: cstring) -> c.int,
	SSL_CTX_set_default_passwd_cb: proc "c" (ctx: rawptr, callback: Password_Callback),
	SSL_CTX_use_PrivateKey_file: proc "c" (ctx: rawptr, path: cstring, format: c.int) -> c.int,
	SSL_CTX_check_private_key: proc "c" (ctx: rawptr) -> c.int,
	SSL_new: proc "c" (ctx: rawptr) -> rawptr,
	SSL_free: proc "c" (ssl: rawptr),
	SSL_ctrl: proc "c" (ssl: rawptr, cmd: c.int, arg: c.long, ptr: rawptr) -> c.long,
	SSL_set_fd: proc "c" (ssl: rawptr, fd: c.int) -> c.int,
	SSL_set_alpn_protos: proc "c" (ssl, protos: rawptr, length: c.uint) -> c.int,
	SSL_get0_alpn_selected: proc "c" (ssl: rawptr, data: ^[^]byte, length: ^c.uint),
	SSL_set1_host: proc "c" (ssl: rawptr, name: cstring) -> c.int,
	SSL_set_hostflags: proc "c" (ssl: rawptr, flags: c.uint),
	SSL_get0_param: proc "c" (ssl: rawptr) -> rawptr,
	SSL_get_error: proc "c" (ssl: rawptr, result: c.int) -> c.int,
	SSL_connect: proc "c" (ssl: rawptr) -> c.int,
	SSL_get_verify_result: proc "c" (ssl: rawptr) -> c.long,
	SSL_get0_peer_certificate: proc "c" (ssl: rawptr) -> rawptr,
	SSL_read_ex: proc "c" (ssl, buf: rawptr, size: c.size_t, n: ^c.size_t) -> c.int,
	SSL_write_ex: proc "c" (ssl, buf: rawptr, size: c.size_t, n: ^c.size_t) -> c.int,
	SSL_pending: proc "c" (ssl: rawptr) -> c.int,
}

@(private)
Crypto :: struct {
	__handle: dynlib.Library,
	X509_VERIFY_PARAM_set1_ip_asc: proc "c" (param: rawptr, ip: cstring) -> c.int,
	X509_get_signature_info: proc "c" (cert: rawptr, digest, key, bits: ^c.int, flags: ^u32) -> c.int,
	X509_digest: proc "c" (cert, algorithm, buf: rawptr, n: ^c.uint) -> c.int,
	OBJ_nid2sn: proc "c" (nid: c.int) -> cstring,
	EVP_get_digestbyname: proc "c" (name: cstring) -> rawptr,
	ERR_clear_error: proc "c" (),
}

@(private)
Password_Callback :: #type proc "c" (buf: rawptr, size, rwflag: c.int, user: rawptr) -> c.int

@(private)
load :: proc(table: ^$T, path: string) -> bool {
	if path == "" || strings.index_byte(path, 0) >= 0 do return false
	count, ok := dynlib.initialize_symbols(table, path)
	return ok && count == len(reflect.struct_fields_zipped(T))-1
}

// Initialize once before starting workers. Do not copy or reload a live context.
init :: proc(ctx: ^Context, crypto_path, ssl_path: string) -> bool {
	if ctx.crypto.__handle != nil || ctx.ssl.__handle != nil do return false
	if !load(&ctx.crypto, crypto_path) || !load(&ctx.ssl, ssl_path) {
		destroy(ctx)
		return false
	}
	return true
}

destroy :: proc(ctx: ^Context) {
	if ctx.ssl.__handle != nil do dynlib.unload_library(ctx.ssl.__handle)
	if ctx.crypto.__handle != nil do dynlib.unload_library(ctx.crypto.__handle)
	ctx^ = {}
}
