package yamabiko

import (
	"context"
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/AFK-in-RL/tsubasa/relay"
	"github.com/AFK-in-RL/tsubasa/sizing"
	"github.com/AFK-in-RL/yamabiko/internal/names"
)

// directCounts is what the tunnel's own outbound stack has dialled so far:
// tcp connections that were opened, and dials that failed.
func (r *tunnelRun) directCounts(t *testing.T) (int, int) {
	t.Helper()
	code, body := r.tunnel.Control("GET", "/status", nil)
	var st struct {
		Direct struct {
			TCP      int `json:"tcp"`
			DialFail int `json:"dial_fail"`
		} `json:"direct_engine"`
	}
	if err := json.Unmarshal(body, &st); code != 200 || err != nil {
		t.Fatalf("GET /status: %d %s (%v)", code, body, err)
	}
	return st.Direct.TCP, st.Direct.DialFail
}

// A mainland-China address in the tunnel's built-in list: with route.split =
// "client" (what the phone asks for) and china-direct = true, a connection to
// it is sent out from here, not through the exit. With china-direct = false
// (global mode) nothing is sent out from here.
func TestChinaDirectWithClientSplitSendsChinaOut(t *testing.T) {
	const password = "a test password, not used anywhere else"
	t.Setenv("TSUBASA_PASSWORD", "")
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	srvConn, err := net.ListenUDP("udp", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	defer srvConn.Close()
	sink, err := net.ListenUDP("udp", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	defer sink.Close()
	srv := relay.NewServer(srvConn, sink.LocalAddr().(*net.UDPAddr), relay.Config{
		PSK: pskFor(password), Win: sizing.Window{}, MaxWire: 1452, Policy: sizing.Auto, Streams: true,
	})
	go srv.Run(ctx)
	exit := srvConn.LocalAddr().String()

	// Rule mode: a connection to 223.5.5.5 (chnroute) goes direct.
	r := startTunnel(t, password, exit, `
[route]
china-direct = true
split = "client"

[names]
auto = false
`)
	dctx, dcancel := context.WithTimeout(ctx, 20*time.Second)
	defer dcancel()
	go func() {
		if c, err := r.phone.apps.DialContext(dctx, "tcp", "223.5.5.5:443"); err == nil {
			c.Close()
		}
	}()
	deadline := time.Now().Add(20 * time.Second)
	for {
		tcp, fail := r.directCounts(t)
		if tcp+fail > 0 {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("a mainland-China address was not sent out from here in rule mode")
		}
		time.Sleep(20 * time.Millisecond)
	}
	if err := r.stop(); err != nil {
		t.Fatalf("told to stop, the tunnel returned %v", err)
	}

	// Global mode: the same address is not sent out from here.
	r = startTunnel(t, password, exit, `
[route]
china-direct = false
split = "client"

[names]
auto = false
`)
	gctx, gcancel := context.WithTimeout(ctx, 3*time.Second)
	defer gcancel()
	go func() {
		if c, err := r.phone.apps.DialContext(gctx, "tcp", "223.5.5.5:443"); err == nil {
			c.Close()
		}
	}()
	time.Sleep(1500 * time.Millisecond)
	if tcp, fail := r.directCounts(t); tcp+fail != 0 {
		t.Fatalf("in global mode %d direct connections and %d failed dials were opened; want none", tcp, fail)
	}
	if err := r.stop(); err != nil {
		t.Fatalf("told to stop, the tunnel returned %v", err)
	}
}

func TestEmptyListDownloadKeepsPreviousRules(t *testing.T) {
	path := filepath.Join(t.TempDir(), "list.txt")
	const good = "example.org\n"
	if err := os.WriteFile(path, []byte(good), 0600); err != nil {
		t.Fatal(err)
	}
	for _, body := range []string{"", "payload:\n", "# pending\n", "IP-CIDR6,2001:db8::/32\n"} {
		server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
			_, _ = w.Write([]byte(body))
		}))
		_, fresh, err := fetchList(t.Context(), server.Client(), server.URL, path)
		server.Close()
		if err == nil || fresh {
			t.Fatalf("accepted empty response %q", body)
		}
		if got, err := os.ReadFile(path); err != nil || string(got) != good {
			t.Fatalf("cached list changed: %q, %v", got, err)
		}
	}
}

func TestPhoneBookOnlyReplacesDomesticChinaAndKeepsTunnelDNS(t *testing.T) {
	for _, tc := range []struct {
		route    string
		wantBook bool
	}{
		{"china-direct = true", true}, {`domestic = "cn"`, true},
		{"china-direct = false", false}, {`domestic = "jp"`, false},
	} {
		d := mustDoc(t, "dns = [\"192.0.2.53\"]\n[route]\n"+tc.route+"\n")
		called := false
		s, err := names.NewSet(domesticCIDRs(d, func() []string {
			called = true
			return []string{"192.0.2.0/24"}
		}))
		if err != nil || called != tc.wantBook || s.Contains(netip.MustParseAddr("192.0.2.7")) != tc.wantBook || s.Contains(netip.MustParseAddr("192.0.2.53")) {
			t.Errorf("%s: unexpected routes (book read: %v, err: %v)", tc.route, called, err)
		}
	}
}

// The Android client stores IPs as route rules. They must pass through
// splitRules, not just parse in isolation via names.Rules.Add.
func TestAndroidManualIPWithEmptyPackAndStructuredNode(t *testing.T) {
	t.Setenv("TSUBASA_PASSWORD", "")
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "greatfire.txt"), []byte("payload:\n"), 0600); err != nil {
		t.Fatal(err)
	}
	d := mustDoc(t, `
password = "pw"
nodes = ["tsubasa://pw@192.0.2.1:443?look=quic&hello=browser&sni=site.example#A%252FB"]
active = "A%2FB"
transport = "udp"
tun-addr = "10.9.0.2/24"
look = "quic"
look-name = "site.example"
[obfs]
enabled = false
[route]
china-direct = true
split = "client"
ipv6 = "block"
rules = ["cidr,198.51.100.7/32,direct", "list,greatfire.txt,proxy"]
`)
	pre, err := prepare(d, false)
	if err != nil {
		t.Fatal(err)
	}
	if !pre.haveNode || pre.activeNode.Name != "A%2FB" || !pre.activeNodeBuild.Cfg.TwoKeys {
		t.Fatal("lost active node or browser hello")
	}
	if _, err := nameRules(d, filepath.Join(dir, "yamabiko.toml")); err != nil {
		t.Fatal(err)
	}
	addrRules, _ := splitRules(d.Strs("route.rules"))
	if len(addrRules) != 1 || addrRules[0] != "cidr,198.51.100.7/32,direct" {
		t.Fatalf("manual rules: %v", addrRules)
	}
}
