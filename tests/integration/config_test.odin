package tests

import "core:crypto/cert_store"
import "core:fmt"
import "core:testing"
import ci "postgres:conninfo"
import pg "postgres:client"

// Exercises hostaddr routing, TLS host identity, failover and target selection.
@(test)
connection_failover :: proc(t: ^testing.T) {
	roots: cert_store.Store
	base := config(t, &roots)
	defer cert_store.destroy(&roots)
	input := fmt.aprintf("host=unreachable.invalid,db.example.test hostaddr=127.0.0.1,127.0.0.1 port=1,%d user=postgres dbname=postgres", base.port)
	defer delete(input)
	o, parse_err := ci.parse(input)
	defer ci.destroy(o)
	if !testing.expect(t, parse_err == .None) do return
	cfg := pg.config_from_options(o)
	cfg.password, cfg.roots, cfg.target = base.password, &roots, .Primary
	c, err := pg.connect(cfg)
	if !testing.expectf(t, err == nil, "failover: %v", err) do return
	pg.disconnect(c)
	cfg.target = .Prefer_Standby
	c, err = pg.connect(cfg)
	if testing.expectf(t, err == nil, "prefer standby fallback: %v", err) do pg.disconnect(c)
	cfg.target = .Standby
	c, err = pg.connect(cfg)
	testing.expect(t, err == pg.Error(pg.Failure.Target))
	pg.disconnect(c)
	cfg.target = .Read_Write
	c, err = pg.connect(cfg)
	testing.expect(t, err == nil)
	pg.disconnect(c)
	cfg.target = .Read_Only
	c, err = pg.connect(cfg)
	testing.expect(t, err == pg.Error(pg.Failure.Target))
	pg.disconnect(c)
	// First host is reachable but rejects credentials. Do not retry on the
	// second host, even though its username and password would work.
	cfg.target = .Any
	o.endpoints[0] = o.endpoints[1]
	o.endpoints[0].password = "incorrect-test-password"
	c, err = pg.connect(cfg)
	pg.disconnect(c)
	expect_state(t, err, "28P01")
}
