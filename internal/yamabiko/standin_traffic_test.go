// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package yamabiko

import (
	"bytes"
	"context"
	"encoding/binary"
	"net"
	"net/netip"
	"testing"
	"time"

	"github.com/AFK-in-RL/yamabiko/internal/names"
	"github.com/AFK-in-RL/yamabiko/internal/traffic"
)

// Android looks up an owner by the socket the app sees. Exercise both the
// packet held until DNS answers and the next one translated immediately.
func TestPhoneStandInPacketLedger(t *testing.T) {
	const host = "test.example.org"
	app := netip.MustParseAddrPort("10.9.0.2:40000")
	dns := netip.MustParseAddrPort("192.0.2.53:53")
	site := netip.MustParseAddrPort("203.0.113.5:9000")
	udp := func(src, dst netip.AddrPort, payload []byte) []byte {
		p := make([]byte, 28+len(payload))
		p[0], p[8], p[9] = 0x45, 64, 17
		binary.BigEndian.PutUint16(p[2:], uint16(len(p)))
		copy(p[12:], src.Addr().AsSlice())
		copy(p[16:], dst.Addr().AsSlice())
		binary.BigEndian.PutUint16(p[20:], src.Port())
		binary.BigEndian.PutUint16(p[22:], dst.Port())
		binary.BigEndian.PutUint16(p[24:], uint16(len(p)-20))
		copy(p[28:], payload)
		return p
	}
	rules := names.NewRules()
	if err := rules.Add("domain,"+host+",proxy", ""); err != nil {
		t.Fatal(err)
	}
	var stand netip.Addr
	desk := names.New(names.Options{
		Rules:  rules,
		ByName: func(netip.Addr, string, netip.Addr) bool { return true },
		ToApp: func(p []byte) error {
			stand = netip.AddrFrom4([4]byte(p[len(p)-4:]))
			return nil
		},
	})
	ph := newPhone(t, t.Context())
	sys := newSystemDevice(ph, false, false)
	sys.meter = traffic.New()
	desk.SetNameObserver(sys.meter.Learn)
	packets := desk.Packets(sys.toTunnel)
	sys.routers = append(sys.routers, packets)
	go desk.Run(t.Context())
	q := dnsQuestion(42, host)
	if !desk.RouteOutbound(udp(app, dns, q)) || !names.StandIns.Contains(stand) {
		t.Fatalf("expected a stand-in, got %v", stand)
	}
	peer := netip.AddrPortFrom(stand, site.Port())
	if packets.RouteOutbound(udp(app, peer, nil)) {
		t.Fatal("sent a packet before DNS answered")
	}
	q[2], q[3], q[7] = 0x81, 0x80, 1
	answer := append(q, 0xc0, 12, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4)
	if desk.RouteInbound(udp(dns, app, append(answer, site.Addr().AsSlice()...))) {
		t.Fatal("the app already got a stand-in")
	}
	for i := 0; i < 2; i++ {
		if i == 1 {
			go sys.pump(t.Context())
			ph.out <- udp(app, peer, nil)
		}
		select {
		case p := <-sys.fromApps:
			if dst := netip.AddrFrom4([4]byte(p[16:])); dst != site.Addr() {
				t.Fatalf("wrong wire destination: %v", dst)
			}
		case <-time.After(2 * time.Second):
			t.Fatalf("missing packet %d", i)
		}
	}
	if err := sys.WritePacket(udp(site, app, nil)); err != nil {
		t.Fatal(err)
	}
	waitUntil(t, "both outbound packets accounted for", time.Second, func() bool { return sys.meter.Snapshot().Up >= 56 })
	rows := sys.meter.Flows()
	if len(rows) != 1 || rows[0].Remote != peer.String() || rows[0].Local != app.String() || rows[0].Host != host || rows[0].Up != 56 || rows[0].Down != 28 {
		t.Fatalf("expected one app socket with all three packets, got %+v", rows)
	}
}

// A named stream may have accepted the request before the exit reports
// that it could not resolve the name. Only the selected route carries it.
type recordedRequest struct {
	net.Conn
	sent bytes.Buffer
}

func (c *recordedRequest) Write(p []byte) (int, error) { return c.sent.Write(p) }

func TestPhoneNamedStreamLedger(t *testing.T) {
	for _, fallback := range []bool{false, true} {
		want := traffic.RouteProxy
		if fallback {
			want = traffic.RouteDirect
		}
		t.Run(want, func(t *testing.T) {
			m := traffic.New()
			var first, other recordedRequest
			conn := func(c *recordedRequest, route string) *meterConn {
				return &meterConn{Conn: c, m: m, host: "198.19.0.1", route: route,
					proto: "tcp", local: "10.9.0.2:40001", remote: "198.19.0.1:443"}
			}
			b := newBegun(conn(&first, traffic.RouteProxy), func(context.Context) (net.Conn, error) {
				return conn(&other, traffic.RouteDirect), nil
			})
			write := func(text string) {
				t.Helper()
				if n, err := b.Write([]byte(text)); n != len(text) || err != nil {
					t.Fatalf("write: %d %v", n, err)
				}
			}
			write("req")
			write("uest")
			b.confirm(fallback)
			write("!")
			used := &first
			if fallback {
				used = &other
			}
			rows := m.Flows()
			if used.sent.String() != "request!" || len(rows) != 1 || rows[0].Route != want || rows[0].Up != 8 {
				t.Fatalf("first=%q fallback=%q flows=%+v", first.sent.String(), other.sent.String(), rows)
			}
			if got := m.Snapshot(); got.Up != 8 || fallback && got.DirectUp != 8 || !fallback && got.DirectUp != 0 {
				t.Fatalf("up=%d direct=%d", got.Up, got.DirectUp)
			}
		})
	}
}
