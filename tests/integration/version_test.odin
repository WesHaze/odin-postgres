package tests

import "core:os"
import "core:strconv"
import "core:testing"
import pg "postgres:client"

// PostgreSQL 15-17 negotiate down to 3.0. Versions 18+ implement 3.2.
@(test)
negotiated_cancel :: proc(t: ^testing.T) {
	cfg := config(t)
	cfg.max_protocol_version = .V3_2
	major, valid := strconv.parse_int(os.get_env("PG_TEST_MAJOR", context.temp_allocator))
	if !testing.expect(t, valid) do return
	c, err := pg.connect(cfg)
	if !testing.expectf(t, err == nil, "max 3.2: %v", err) do return
	if major >= 18 {
		testing.expect(t, c.protocol_version == .V3_2 && c.cancel_info.key.length > 8)
	} else {
		testing.expect(t, c.protocol_version == .V3_0 && c.cancel_info.key.length == 8)
	}
	pg.disconnect(c)
	check_cancel(t, cfg)
	cfg.min_protocol_version = .V3_2
	c, err = pg.connect(cfg)
	defer pg.disconnect(c)
	if major >= 18 {
		testing.expect(t, err == nil && c.protocol_version == .V3_2)
	} else {
		testing.expect(t, err == pg.Error(pg.Failure.Unsupported) && c == nil)
	}
}
