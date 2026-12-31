// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package yamabiko

import (
	"context"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"testing"

	"github.com/AFK-in-RL/tsubasa/relay"
	"github.com/AFK-in-RL/tsubasa/sizing"
)

// A file server that answers ?bytes=N with N bytes, as Cloudflare's speed
// endpoint does.
func speedTestServer(t *testing.T) *httptest.Server {
	t.Helper()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		n, _ := strconv.Atoi(r.URL.Query().Get("bytes"))
		if n <= 0 {
			n = 1024
		}
		w.Header().Set("Content-Type", "application/octet-stream")
		_, _ = w.Write([]byte(strings.Repeat("x", n)))
	}))
	t.Cleanup(srv.Close)
	return srv
}

func runSpeed(t *testing.T, h http.HandlerFunc, target string) (int, map[string]any) {
	t.Helper()
	rec := httptest.NewRecorder()
	h(rec, httptest.NewRequest(http.MethodGet, target, nil))
	var out map[string]any
	_ = json.Unmarshal(rec.Body.Bytes(), &out)
	return rec.Code, out
}

// Exercise the phone's actual control wiring, including DNS beyond the exit.
// The test exit only ever dials the loopback HTTP server.
func TestSpeedThroughTunnel(t *testing.T) {
	const password = "a test password, not used anywhere else"
	t.Setenv("TSUBASA_PASSWORD", "")
	listen := func() *net.UDPConn {
		c, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { c.Close() })
		return c
	}
	exit, beyond := listen(), listen()
	asked := answerDNS(t, beyond, behind)
	site := speedTestServer(t)
	dial := func(ctx context.Context, network, addr string) (net.Conn, error) {
		if addr != behind+":8080" {
			return nil, fmt.Errorf("unexpected destination %s", addr)
		}
		return (&net.Dialer{}).DialContext(ctx, network, site.Listener.Addr().String())
	}
	go relay.NewServer(exit, beyond.LocalAddr().(*net.UDPAddr), relay.Config{
		PSK: pskFor(password), MaxWire: 1452, Policy: sizing.Auto, Streams: true, Dial: dial,
	}).Run(t.Context())
	r := startTunnel(t, password, exit.LocalAddr().String(), `
[traffic]
lookup = false
[route]
domestic = "none"
[names]
auto = false
`)
	defer func() {
		if err := r.stop(); err != nil {
			t.Error(err)
		}
	}()
	for _, host := range []string{"speed.cloudflare.com", behind} {
		code, body := r.tunnel.Control("GET", "/speed?bytes=4096&url=http://"+host+":8080/__down", nil)
		var result struct{ Bytes int }
		if code != http.StatusOK || json.Unmarshal(body, &result) != nil || result.Bytes != 4096 {
			t.Fatalf("%s: %d %s", host, code, body)
		}
	}
	if got := asked()["198.51.100.53"]; len(got) != 1 || got[0] != "speed.cloudflare.com" {
		t.Fatalf("questions beyond the exit: %v", got)
	}
}

type speedExit struct {
	streamOpener
	resolver netip.AddrPort
	addr     string
}

func (*speedExit) NamesAvailable() bool { return true }
func (e *speedExit) OpenNamed(resolver netip.AddrPort, addr string) (net.Conn, error) {
	e.resolver, e.addr = resolver, addr
	return nil, context.Canceled // stop before TLS
}

func TestSpeedDefaultWithoutNamesDesk(t *testing.T) {
	exit := new(speedExit)
	r := newStreamRouter(nil, true, false)
	r.setOpener(exit)
	resolver := netip.MustParseAddrPort("198.51.100.53:53")
	runSpeed(t, speedHandler(r.speedDial(resolver, nil)), "/speed")
	if exit.addr != "speed.cloudflare.com:443" || exit.resolver != resolver {
		t.Fatalf("exit got %q via %v", exit.addr, exit.resolver)
	}
}

func TestSpeedDialHasRequestDeadline(t *testing.T) {
	h := speedHandler(func(ctx context.Context, network, addr string) (net.Conn, error) {
		if _, ok := ctx.Deadline(); !ok {
			t.Error("speed dial lost the request deadline")
		}
		return nil, context.Canceled
	})
	runSpeed(t, h, "/speed")
}

func TestSpeedHandlerDownloadsThroughDial(t *testing.T) {
	srv := speedTestServer(t)
	var mu sync.Mutex
	var dialled []string
	dial := func(ctx context.Context, network, addr string) (net.Conn, error) {
		mu.Lock()
		dialled = append(dialled, addr)
		mu.Unlock()
		return (&net.Dialer{}).DialContext(ctx, network, addr)
	}
	h := speedHandler(dial)
	code, out := runSpeed(t, h, "/speed?bytes=200000&url="+url.QueryEscape(srv.URL))
	if code != http.StatusOK {
		t.Fatalf("status %d: %v", code, out)
	}
	if out["ok"] != true {
		t.Fatalf("not ok: %v", out)
	}
	if int(out["bytes"].(float64)) != 200000 {
		t.Fatalf("bytes = %v", out["bytes"])
	}
	if out["mbps"].(float64) <= 0 {
		t.Fatalf("mbps = %v", out["mbps"])
	}
	if _, ok := out["ttfb_ms"]; !ok {
		t.Fatalf("no ttfb_ms: %v", out)
	}
	mu.Lock()
	defer mu.Unlock()
	if len(dialled) == 0 {
		t.Fatal("the dialer was never used: the test did not go through the tunnel")
	}
	host := strings.TrimSuffix(strings.TrimPrefix(srv.URL, "http://"), "/")
	if dialled[0] != host {
		t.Fatalf("dialled %v, want %s", dialled, host)
	}
}

func TestSpeedHandlerOneAtATime(t *testing.T) {
	srv := speedTestServer(t)
	gate := make(chan struct{})
	started := make(chan struct{})
	dial := func(ctx context.Context, network, addr string) (net.Conn, error) {
		close(started)
		<-gate
		return (&net.Dialer{}).DialContext(ctx, network, addr)
	}
	h := speedHandler(dial)
	done := make(chan int)
	go func() {
		rec := httptest.NewRecorder()
		h(rec, httptest.NewRequest(http.MethodGet, "/speed?bytes=1000&url="+url.QueryEscape(srv.URL), nil))
		done <- rec.Code
	}()
	<-started
	code, out := runSpeed(t, h, "/speed?bytes=1000&url="+url.QueryEscape(srv.URL))
	close(gate)
	if code != http.StatusConflict || out["ok"] != false {
		t.Fatalf("second test: status %d, %v", code, out)
	}
	if first := <-done; first != http.StatusOK {
		t.Fatalf("first test: status %d", first)
	}
}

func TestSpeedHandlerNeedsATunnel(t *testing.T) {
	code, out := runSpeed(t, speedHandler(nil), "/speed")
	if code != http.StatusServiceUnavailable || out["ok"] != false {
		t.Fatalf("status %d, %v", code, out)
	}
	code, _ = runSpeed(t, speedHandler(nil), "/speed")
	if code != http.StatusServiceUnavailable {
		t.Fatalf("status %d", code)
	}
}

func TestSpeedHandlerRejectsBadURL(t *testing.T) {
	h := speedHandler(func(ctx context.Context, network, addr string) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(ctx, network, addr)
	})
	code, out := runSpeed(t, h, "/speed?url=file:///etc/passwd")
	if code != http.StatusBadRequest || out["ok"] != false {
		t.Fatalf("status %d, %v", code, out)
	}
}
