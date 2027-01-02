// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package yamabiko

import (
	"context"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"sync/atomic"
	"testing"
	"time"

	"github.com/AFK-in-RL/tsubasa/netstack"
	"github.com/AFK-in-RL/yamabiko/internal/approute"
	"github.com/AFK-in-RL/yamabiko/internal/names"
	"github.com/AFK-in-RL/yamabiko/internal/traffic"
)

// Both routes end on the loopback interface. The proxy's Read(nil) waits for
// data like a relay stream; no DNS or connection leaves the test machine.
type phoneExit struct{ addr string }

func (e *phoneExit) StreamsAvailable() bool { return true }
func (e *phoneExit) OpenStream(string) (net.Conn, error) {
	c, err := net.DialTimeout("tcp", e.addr, time.Second)
	if err != nil {
		return nil, err
	}
	return &ahead{Conn: c}, nil
}

type phoneDNS struct{ ip netip.Addr }

func (d phoneDNS) Exchange(_ context.Context, msg []byte) ([]byte, error) {
	a := append([]byte(nil), msg...)
	a[2], a[3], a[7] = 0x81, 0x80, 1
	a = append(a, 0xc0, 12, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4)
	return append(a, d.ip.AsSlice()...), nil
}

// Exercise real TCP stacks, TLS, ALPN and two requests on a single HTTP/2
// connection. An unexpected redial must fail rather than hide a reset.
func TestPhoneDirectHTTP2(t *testing.T) {
	for _, scenario := range []string{"cached-address", "shared-address", "shared-reversed", "shared-proxy", "direct-then-shared", "proxy-then-direct"} {
		t.Run(scenario, func(t *testing.T) {
			t.Run("domains", func(t *testing.T) { phoneDirectHTTP2(t, scenario, false) })
			t.Run("with-apps", func(t *testing.T) { phoneDirectHTTP2(t, scenario, true) })
		})
	}
}

func phoneDirectHTTP2(t *testing.T, scenario string, withApps bool) {
	ctx, cancel := context.WithTimeout(t.Context(), 8*time.Second)
	defer cancel()
	server := func(route string) *httptest.Server {
		s := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			fmt.Fprint(w, route)
		}))
		s.EnableHTTP2 = true
		s.StartTLS()
		t.Cleanup(s.Close)
		return s
	}
	direct, proxy := server("direct"), server("proxy")
	site := netip.MustParseAddrPort("203.0.113.9:443")
	dns := netip.MustParseAddrPort("192.0.2.53:53")
	resolve := phoneDNS{site.Addr()}
	outside := dialFunc(func(ctx context.Context, network, addr string) (net.Conn, error) {
		if addr != site.String() {
			return nil, fmt.Errorf("unexpected peer: %s", addr)
		}
		return (&net.Dialer{}).DialContext(ctx, network, direct.Listener.Addr().String())
	})
	ph := newPhone(t, ctx)
	sys := newSystemDevice(ph, false, false)
	stack := func(d netstack.Dialer) *netstack.Engine {
		s, err := netstack.New(65535, d, sys.toApps)
		if err != nil {
			t.Fatal(err)
		}
		go s.Run(ctx)
		t.Cleanup(s.Close)
		return s
	}
	meter := traffic.New()
	apps := &appsRouter{run: ctx}
	directDial := strangers{&meterDialer{dialer: outside, m: meter}, apps}
	directStack := stack(directDial)
	apps.direct.Store(directStack)
	dr := &directRouter{engine: directStack, hosts: map[netip.Addr]bool{}}
	// The test certificate covers example.com. Swap the rules so we
	// also exercise the proxy name sharing a direct site's address.
	directName, proxyName := "example.com", "other.example"
	if scenario == "shared-proxy" {
		directName, proxyName = proxyName, directName
	}
	rules := names.NewRules()
	for _, line := range []string{"domain," + directName + ",direct", "domain," + proxyName + ",proxy"} {
		if err := rules.Add(line, ""); err != nil {
			t.Fatal(err)
		}
	}
	var desk *names.Desk
	desk = names.New(names.Options{Rules: rules, Domestic: resolve, Routes: dr, ToApp: sys.toApps,
		Ask: func(pkt []byte) {
			k, udp, ok := flowIn(pkt)
			if !ok || !k.UDP || k.Dst != dns || len(udp) < 8 {
				t.Error("unexpected DNS packet")
				return
			}
			ans, _ := resolve.Exchange(ctx, udp[8:])
			reply, _ := names.Packet(k.Dst, k.Src, ans)
			desk.RouteInbound(reply)
		}})
	go desk.Run(ctx)
	streams := newStreamRouter(nil, true, false)
	streams.engine = stack(streams)
	dr.streams = streams
	streams.meter = meter
	streams.setOpener(&phoneExit{proxy.Listener.Addr().String()})
	streams.heard = newHearsay(ctx, desk, apps, outside)
	streams.heard.asks.Store(&dns)
	streams.elsewhere = func(k flowKey) netstack.Dialer {
		if w, _ := apps.way(k); w.To == approute.Direct || dr.outside(k.Dst.Addr()) || desk.Outside(k.Dst.Addr()) {
			return outside
		}
		return nil
	}
	apps.desk = desk
	if withApps {
		apps.router.Store(approute.NewRouter(&approute.Lines{}, approute.Finder{Where: desk, At: desk.At}))
	}
	sys.routers = append(sys.routers, desk, dr, apps, streams)
	lookup := func(name string, direct bool) {
		t.Helper()
		if got := desk.Lookup(ctx, name, dns); len(got) != 1 || got[0] != site.Addr() {
			t.Fatalf("DNS for %s: %v", name, got)
		}
		if dr.outside(site.Addr()) != direct {
			t.Fatalf("after looking up %s, want direct IP route: %v", name, direct)
		}
	}
	want := "direct"
	switch scenario {
	case "shared-address", "shared-proxy":
		lookup(proxyName, false)
		lookup(directName, false)
		if scenario == "shared-proxy" {
			want = "proxy"
		}
	case "shared-reversed":
		lookup(directName, true)
		lookup(proxyName, false)
	case "direct-then-shared":
		lookup(directName, true)
	case "proxy-then-direct":
		want = "proxy"
		streams.heard = nil // start a proxy flow before the desk learns of the direct name
	}
	apps.streams.Store(streams)
	go sys.pump(ctx)
	client := direct.Client()
	tr := client.Transport.(*http.Transport)
	var dials atomic.Int32
	tr.DialContext = func(ctx context.Context, network, addr string) (net.Conn, error) {
		if dials.Add(1) != 1 {
			return nil, fmt.Errorf("unexpected redial")
		}
		return ph.apps.DialContext(ctx, "tcp", site.String())
	}
	defer tr.CloseIdleConnections()
	for i := 0; i < 2; i++ {
		req, _ := http.NewRequestWithContext(ctx, "GET", "https://example.com/", nil)
		resp, err := client.Do(req)
		if err != nil {
			t.Fatalf("request %d: %v", i+1, err)
		}
		body, err := io.ReadAll(resp.Body)
		resp.Body.Close()
		if err != nil || resp.ProtoMajor != 2 || resp.TLS.NegotiatedProtocol != "h2" || string(body) != want {
			t.Fatalf("request %d: %s via %q, want h2 via %q: %v", i+1, resp.Proto, body, want, err)
		}
		if i == 0 {
			switch scenario {
			case "direct-then-shared":
				lookup(proxyName, false)
			case "proxy-then-direct":
				lookup(directName, true)
			}
		}
	}
	rows := meter.Flows()
	if len(rows) != 1 || rows[0].Remote != site.String() || rows[0].Route != want || rows[0].Up == 0 || rows[0].Down == 0 {
		t.Fatalf("want one metered %s connection to %s, got %+v", want, site, rows)
	}
}
