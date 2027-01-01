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
	"github.com/AFK-in-RL/yamabiko/internal/traffic"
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

// A Quick Settings start immediately after an upgrade can reuse a 2.14
// snapshot: it has the lookup preference, but no separate ask-where key.
func TestExitLookupRespectsSavedTilePreference(t *testing.T) {
	previous := whereElse
	whereElse = true
	defer func() { whereElse = previous }()
	for _, tc := range []struct {
		config string
		want   bool
	}{
		{"[traffic]\nlookup = false", false},
		{"[traffic]\nlookup = true", true},
		{"ask-where = false\n[traffic]\nlookup = true", false},
		{"ask-where = true\n[traffic]\nlookup = false", true},
	} {
		var live liveClient
		if err := live.asksWhere(mustDoc(t, tc.config)); err != nil {
			t.Fatal(err)
		}
		if live.asks != tc.want {
			t.Errorf("%q: exit lookup = %v, want %v", tc.config, live.asks, tc.want)
		}
	}
}

// A mainland-China address in the tunnel's built-in list: with route.split =
// "client" (what the phone asks for) and china-direct = true, a connection to
// it is sent out from here, not through the exit. Global mode overrides
// the saved direct preference and any matching rule.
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
mode = "rules"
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
mode = "global"
china-direct = true
rules = ["cidr,223.5.5.5/32,direct"]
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
		_, fresh, err := fetchList(t.Context(), server.Client(), names.ListUse{Value: server.URL, Path: path, Remote: true})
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
// readRules, not just parse in isolation via names.Rules.Add.
func TestAndroidManualIPWithEmptyPackAndStructuredNode(t *testing.T) {
	t.Setenv("TSUBASA_PASSWORD", "")
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "greatfire.txt"), []byte("payload:\n"), 0600); err != nil {
		t.Fatal(err)
	}
	d := mustDoc(t, `
password = "pw"
nodes = ["tsubasa://pw@192.0.2.1:443?look=quic&hello=browser&sni=site.example%2Cother.example&ports=443%2C8443#A%252FB"]
active = "A%2FB"
transport = "udp"
tun-addr = "10.9.0.2/24"
look = "quic"
look-name = "site.example,other.example"
[obfs]
enabled = false
[route]
china-direct = true
split = "client"
ipv6 = "block"
rules = ["cidr,198.51.100.7/32,direct", "list,greatfire.txt,proxy"]
`)
	pre, err := prepareForSystem(d)
	if err != nil {
		t.Fatal(err)
	}
	if !pre.haveNode || pre.activeNode.Name != "A%2FB" || !pre.activeNodeBuild.Cfg.TwoKeys {
		t.Fatal("lost active node or browser hello")
	}
	if got := pre.activeNodeBuild.Cfg.LookName; got != "site.example,other.example" {
		t.Fatalf("browser names = %q", got)
	}
	rs, err := readRules(d, filepath.Join(dir, "yamabiko.toml"), true)
	if err != nil {
		t.Fatal(err)
	}
	if rule := rs.where.Net(netip.MustParseAddr("198.51.100.7")); rule == nil || rule.Verdict != names.Direct {
		t.Fatalf("manual rule: %v", rule)
	}
}

// Verify the phone's original socket survives both dialers. The owner lookup
// is asynchronous, so its answer must credit bytes that already moved.
func (r *tunnelRun) checkAndroidFlow(t *testing.T, remote, route string, size int) {
	t.Helper()
	var pending []traffic.FlowID
	code, body := r.tunnel.Control("GET", "/traffic/owners", nil)
	if code != 200 || json.Unmarshal(body, &pending) != nil {
		t.Fatalf("pending owners: %d %s", code, body)
	}
	for _, f := range pending {
		if f.Proto != "tcp" || f.Remote != remote || f.Local == "" {
			continue
		}
		const app = "test.app"
		owners, err := json.Marshal([]map[string]string{{"proto": f.Proto, "remote": f.Remote, "local": f.Local, "app": app}})
		if err != nil {
			t.Fatal(err)
		}
		if code, body := r.tunnel.Control("POST", "/traffic/owners", owners); code != 204 {
			t.Fatalf("set owner: %d %s", code, body)
		}
		// The reply may reach the phone before the writer goroutine
		// resumes after Write and credits the request to the ledger.
		waitUntil(t, route+" bytes for "+remote, time.Second, func() bool {
			var rows []traffic.Flow
			code, body := r.tunnel.Control("GET", "/traffic/flows", nil)
			if code != 200 || json.Unmarshal(body, &rows) != nil {
				t.Fatalf("ledger flows: %d %s", code, body)
			}
			for _, row := range rows {
				if row.Remote == remote && row.Local == f.Local && row.App == app && row.Route == route && row.Up > 0 && row.Down >= uint64(size) {
					return true
				}
			}
			return false
		})
		return
	}
	t.Fatalf("missing owner request for %s: %s", remote, body)
}

func TestPhoneRoutesFollowCurrentRulesAndIPBook(t *testing.T) {
	book := []string{"192.0.2.0/24"}
	r := &directRouter{
		chinaBook: func() []string { return book },
		meter:     traffic.New(),
	}
	dir := t.TempDir()
	for path, body := range map[string]string{"far.txt": "192.0.2.8\n203.0.113.1\n", "deny.txt": "203.0.113.2\n"} {
		if err := os.WriteFile(filepath.Join(dir, path), []byte(body), 0600); err != nil {
			t.Fatal(err)
		}
	}
	apply := func(rules string) {
		t.Helper()
		if rules != "" {
			rules += ", "
		}
		rules += `"list,far.txt,proxy", "list,deny.txt,block"`
		d := mustDoc(t, "dns = [\"192.0.2.53\"]\n[route]\nchina-direct = true\nrules = ["+rules+"]\n")
		rs, err := readRules(d, filepath.Join(dir, "yamabiko.toml"), true)
		if err != nil {
			t.Fatal(err)
		}
		r.listed = names.New(names.Options{Rules: rs.where}).NetOut
		if err := r.goBy(d); err != nil {
			t.Fatal(err)
		}
	}
	check := func(addr string, want bool) {
		t.Helper()
		if got := r.outside(netip.MustParseAddr(addr)); got != want {
			t.Errorf("%s direct=%v, want %v", addr, got, want)
		}
	}
	apply(`"cidr,203.0.113.0/24,direct", "cidr,198.19.0.0/16,direct"`)
	check("192.0.2.7", true)
	check("192.0.2.8", false)   // the list outranks the broad domestic default
	check("192.0.2.53", false)  // the tunnel resolver is carved out
	check("203.0.113.1", true)  // the user's explicit exception wins
	check("203.0.113.2", false) // except for a block
	check("198.19.0.1", false)  // 313.43 stand-ins belong to the names desk
	// A user exception is a routing decision, not evidence of location.
	r.meter.Add("203.0.113.1", traffic.RouteDirect, 1, 0)
	if hosts := r.meter.Snapshot().Hosts; len(hosts) != 1 || hosts[0].CN {
		t.Fatalf("manual direct exception marked as domestic: %+v", hosts)
	}
	book = []string{"198.51.100.0/24"}
	apply("")
	check("192.0.2.7", false)
	check("203.0.113.1", false)
	check("198.51.100.9", true)
	if got := r.networks(); len(got) != 1 || got[0] != book[0] {
		t.Fatalf("adapter and names desk saw stale networks: %v", got)
	}
	r.meter.Add("198.51.100.9", traffic.RouteDirect, 1, 0)
	hosts := r.meter.Snapshot().Hosts
	if len(hosts) != 2 {
		t.Fatalf("ledger lost hosts: %+v", hosts)
	}
	for _, h := range hosts {
		if h.CN != (h.Host == "198.51.100.9") {
			t.Fatalf("ledger saw stale networks: %+v", hosts)
		}
	}
}

func TestDirectRulesKeepTunnelResolversInside(t *testing.T) {
	d := mustDoc(t, `[route]
china-direct = false
direct = ["8.8.8.0/24"]
rules = ["cidr,1.1.1.0/24,direct"]
`)
	r := &directRouter{hosts: map[netip.Addr]bool{}}
	if err := r.goBy(d); err != nil {
		t.Fatal(err)
	}
	outside, err := names.NewSet(r.networks())
	if err != nil {
		t.Fatal(err)
	}
	for host, direct := range map[string]bool{"1.1.1.1": false, "1.1.1.2": true, "8.8.8.8": false, "8.8.8.9": true} {
		a := netip.MustParseAddr(host)
		if r.outside(a) != direct || outside.Contains(a) != direct {
			t.Errorf("%s: router direct=%v, adapter direct=%v, want %v", host, r.outside(a), outside.Contains(a), direct)
		}
	}
	resolver := netip.MustParseAddr("1.1.1.1")
	if err := r.Set(resolver, false); err != nil || r.outside(resolver) {
		t.Errorf("single-host rule sent the tunnel resolver outside: %v", err)
	}
}
