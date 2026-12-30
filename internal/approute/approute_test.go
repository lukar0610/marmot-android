// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package approute

import (
	"encoding/binary"
	"net/netip"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/AFK-in-RL/tsubasa/procmatch"
	"github.com/AFK-in-RL/yamabiko/internal/names"
)

// ihl is the IPv4 header length in bytes, including options.
func ipv4(ihl, proto int, src, dst string, sport, dport uint16) []byte {
	size := 8
	if proto == 6 {
		size = 20
	}
	p := make([]byte, ihl+size)
	p[0] = 0x40 | byte(ihl/4)
	binary.BigEndian.PutUint16(p[2:], uint16(len(p)))
	p[9] = byte(proto)
	copy(p[12:16], netip.MustParseAddr(src).AsSlice())
	copy(p[16:20], netip.MustParseAddr(dst).AsSlice())
	binary.BigEndian.PutUint16(p[ihl:], sport)
	binary.BigEndian.PutUint16(p[ihl+2:], dport)
	return p
}

func TestFlowOfIPv4(t *testing.T) {
	tcp := ipv4(20, 6, "192.168.1.5", "1.1.1.1", 51000, 443)
	want := Flow{Src: netip.MustParseAddrPort("192.168.1.5:51000"), Dst: netip.MustParseAddrPort("1.1.1.1:443")}
	for flags, syn := range map[byte]bool{0x02: true, 0x12: false, 0x10: false} {
		tcp[20+13] = flags
		if got, begins, ok := FlowOf(tcp); !ok || got != want || begins != syn {
			t.Errorf("TCP flags %#x: FlowOf = (%+v, %v, %v), want (%+v, %v, true)", flags, got, begins, ok, want, syn)
		}
	}

	// UDP ports follow the IP options, not the fixed header.
	udp := ipv4(24, 17, "10.0.0.2", "8.8.8.8", 5353, 53)
	want = Flow{UDP: true, Src: netip.MustParseAddrPort("10.0.0.2:5353"), Dst: netip.MustParseAddrPort("8.8.8.8:53")}
	if got, begins, ok := FlowOf(udp); !ok || got != want || begins {
		t.Errorf("UDP with options: FlowOf = (%+v, %v, %v), want (%+v, false, true)", got, begins, ok, want)
	}
}

func TestFlowOfIPv6(t *testing.T) {
	pkt := make([]byte, 60)
	pkt[0], pkt[5], pkt[6] = 0x60, 20, 6
	copy(pkt[8:24], netip.MustParseAddr("2001:db8::1").AsSlice())
	copy(pkt[24:40], netip.MustParseAddr("2606:4700::1111").AsSlice())
	binary.BigEndian.PutUint16(pkt[40:], 51000)
	binary.BigEndian.PutUint16(pkt[42:], 443)
	pkt[40+13] = 0x02 // SYN
	want := Flow{Src: netip.MustParseAddrPort("[2001:db8::1]:51000"), Dst: netip.MustParseAddrPort("[2606:4700::1111]:443")}
	if got, begins, ok := FlowOf(pkt); !ok || got != want || !begins {
		t.Errorf("IPv6 TCP: FlowOf = (%+v, %v, %v), want (%+v, true, true)", got, begins, ok, want)
	}
	if _, _, ok := FlowOf(pkt[:30]); ok {
		t.Error("accepted truncated IPv6 header")
	}
	pkt[6] = 43 // routing extension header
	if _, _, ok := FlowOf(pkt); ok {
		t.Error("accepted unsupported IPv6 extension header")
	}
}

func TestFlowOfRejects(t *testing.T) {
	packet := func() []byte { return ipv4(20, 6, "10.0.0.1", "10.0.0.2", 1, 2) }
	short, badIHL, first, later, badLength := packet()[:23], packet(), packet(), packet(), packet()
	short[3] = byte(len(short)) // consistent length, but not enough bytes for both ports
	badIHL[0] = 0x44
	first[6] = 0x20 // more fragments
	later[7] = 1    // nonzero fragment offset
	badLength[3]--
	for name, pkt := range map[string][]byte{
		"short header": packet()[:10], "icmp": ipv4(20, 1, "10.0.0.1", "10.0.0.2", 0, 0),
		"short transport": short, "ihl<20": badIHL, "bad total length": badLength,
		"first fragment": first, "later fragment": later,
	} {
		if got, begins, ok := FlowOf(pkt); ok || begins || got != (Flow{}) {
			t.Errorf("%s: FlowOf = (%+v, %v, %v), want zero flow, false, false", name, got, begins, ok)
		}
	}
}

// Keep app and destination rules in the same line order as route.rules.
func testRules(t *testing.T, rules ...string) (*Lines, *names.Rules) {
	t.Helper()
	lines, where := new(Lines), names.NewRules("work")
	for _, rule := range rules {
		kind, value, to, ok := lines.Fields(rule)
		if !ok {
			t.Fatalf("invalid test rule %q", rule)
		}
		var err error
		if Reads(kind) {
			err = lines.Add(where.Look(rule), kind, value, to, "")
		} else {
			err = where.Add(rule, "")
		}
		if err != nil {
			t.Fatal(err)
		}
	}
	return lines, where
}

func TestLinesAppAndDestinationRules(t *testing.T) {
	lines, where := testRules(t,
		`app,C:\Games\Steam\Steam.EXE,direct`, "app,steam.exe,proxy",
		"suffix,example.com,block", "cidr,203.0.113.0/24,work", "app,Chrome.exe,proxy",
	)
	for _, tc := range []struct {
		app, host, addr, want string
	}{
		{"steam.exe", "example.com", "203.0.113.5", Direct}, // first app rule wins
		{"chrome.exe", "example.com", "192.0.2.1", Block},   // earlier destination wins
		{"chrome.exe", "maps.l.example.com", "203.0.113.5", Block},
		{"chrome.exe", "notexample.com", "192.0.2.1", Proxy},
		{"other.exe", "", "203.0.113.5", "work"},
		{"other.exe", "", "203.0.114.5", ""}, // no line, distinct from explicit proxy
	} {
		addr := netip.MustParseAddr(tc.addr)
		f := Flow{Dst: netip.AddrPortFrom(addr, 443)}
		k := Known{For: names.For{Name: tc.host, Addr: addr}, Program: &procmatch.Process{Name: tc.app}}
		w, lacks := lines.Of(f, k, where, time.Time{})
		if lacks || w.To != tc.want || w.Failed != "" || (w.By == "") != (tc.want == "") {
			t.Errorf("%s to %s (%s): way=%+v lacks=%v, want %q", tc.app, tc.host, addr, w, lacks, tc.want)
		}
	}
}

func TestLinesRejectInvalidRules(t *testing.T) {
	for _, rule := range []string{"app,,direct", "app,chrome.exe,", "port,0,direct", "tcp,65536,proxy", "udp,90-80,block", "port,53,proxy", "device,bad-ip,direct", "unknown,x,block"} {
		var lines Lines
		kind, value, to, _ := Fields(rule)
		if err := lines.Add(1, kind, value, to, ""); err == nil || !strings.Contains(err.Error(), rule) {
			t.Errorf("Add(%q) error = %v, want error identifying the rule", rule, err)
		}
		if len(lines.Text) != 0 {
			t.Errorf("rejected rule was retained: %v", lines.Text)
		}
	}
}

func atAddr(addr netip.Addr) names.For { return names.For{Addr: addr} }

// fakeMatcher records the endpoints requested by Whose and returns a snapshot.
type fakeMatcher struct {
	table *procmatch.Table
	reads [][]procmatch.End
}

func (m *fakeMatcher) Read(of ...procmatch.End) (*procmatch.Table, error) {
	m.reads = append(m.reads, of)
	return m.table, nil
}

func TestRouterSettleAndCache(t *testing.T) {
	lines, where := testRules(t, "app,chrome.exe,work", "app,cs2.exe,direct", "cidr,203.0.113.0/24,block")
	src := netip.MustParseAddr("10.0.0.2")
	m := &fakeMatcher{table: procmatch.NewTable([]procmatch.Flow{
		{Proto: procmatch.TCP, LocalIP: src, LocalPort: 51000, Process: procmatch.Process{PID: 10, Name: "chrome.exe"}},
		{Proto: procmatch.UDP, LocalIP: src, LocalPort: 52000, Process: procmatch.Process{PID: 11, Name: "cs2.exe"}},
		{Proto: procmatch.TCP, LocalIP: src, LocalPort: 53000, Process: procmatch.Process{PID: 12, Name: "other.exe"}},
	})}
	r := NewRouter(lines, Finder{Where: where, At: atAddr, Match: m})
	r.now = func() time.Time { return time.Unix(1_000_000, 0) }
	for _, tc := range []struct {
		proto            procmatch.Proto
		port             uint16
		dst, app, to, by string
	}{
		{procmatch.TCP, 51000, "1.1.1.1:443", "chrome.exe", "work", "app,chrome.exe,work"},
		{procmatch.UDP, 52000, "203.0.113.5:27015", "cs2.exe", Direct, "app,cs2.exe,direct"},
		{procmatch.TCP, 53000, "203.0.113.5:443", "other.exe", Block, "cidr,203.0.113.0/24,block"},
		{procmatch.TCP, 53000, "3.3.3.3:80", "other.exe", "", ""},
		{procmatch.TCP, 9999, "4.4.4.4:80", "", "", ""},
	} {
		f := Flow{UDP: tc.proto == procmatch.UDP, Src: netip.AddrPortFrom(src, tc.port), Dst: netip.MustParseAddrPort(tc.dst)}
		before := len(m.reads)
		if w, known, other := r.Of(f, false); known || other {
			t.Fatalf("%+v before lookup: way=%+v known=%v other=%v", f, w, known, other)
		}
		w, other := r.Settle(f, r.Whose(f))
		p, _ := r.Is(f)
		if other || w != (Way{To: tc.to, By: tc.by}) || p.Name != tc.app {
			t.Errorf("%+v: way=%+v other=%v app=%q, want %q by %q for %q", f, w, other, p.Name, tc.to, tc.by, tc.app)
		}
		if got, known, changed := r.Of(f, false); !known || changed || got != w {
			t.Errorf("cached %+v: way=%+v known=%v other=%v, want %+v", f, got, known, changed, w)
		}
		want := []procmatch.End{{Proto: tc.proto, Local: f.Src, Remote: f.Dst}}
		if len(m.reads) != before+1 || !slices.Equal(m.reads[before], want) {
			t.Errorf("reads = %v, want one read for %v", m.reads[before:], want)
		}
	}
}

func TestRouterPortReuse(t *testing.T) {
	for _, tc := range []struct {
		name   string
		proto  procmatch.Proto
		idle   time.Duration
		begins bool
	}{
		{"TCP idle", procmatch.TCP, cacheIdle + time.Second, false},
		{"TCP new SYN", procmatch.TCP, 0, true},
		{"UDP idle", procmatch.UDP, ceased + time.Millisecond, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			lines, where := testRules(t, "app,first.exe,direct", "app,second.exe,proxy")
			f := Flow{UDP: tc.proto == procmatch.UDP, Src: netip.MustParseAddrPort("10.0.0.2:51000"), Dst: netip.MustParseAddrPort("1.1.1.1:443")}
			table := func(pid uint32, name string) *procmatch.Table {
				return procmatch.NewTable([]procmatch.Flow{{Proto: tc.proto, LocalIP: f.Src.Addr(), LocalPort: f.Src.Port(), Process: procmatch.Process{PID: pid, Name: name}}})
			}
			m := &fakeMatcher{table: table(10, "first.exe")}
			r := NewRouter(lines, Finder{Where: where, At: atAddr, Match: m})
			now := time.Unix(1_000_000, 0)
			r.now = func() time.Time { return now }
			if w, other := r.Settle(f, r.Whose(f)); w.To != Direct || other {
				t.Fatalf("first decision = %+v, other=%v", w, other)
			}
			m.table = table(11, "second.exe")
			now = now.Add(tc.idle / 2)
			if to, known, other := r.Packet(f, false); to != Direct || !known || other {
				t.Fatalf("active flow = %q, known=%v other=%v", to, known, other)
			}
			now = now.Add(tc.idle)
			if _, known, _ := r.Packet(f, tc.begins); known {
				t.Fatal("reused port did not trigger another lookup")
			}
			w, other := r.Settle(f, r.Whose(f))
			p, _ := r.Is(f)
			if w.To != Proxy || !other || p.Name != "second.exe" {
				t.Fatalf("reused port = %+v, other=%v process=%+v", w, other, p)
			}
		})
	}
}

func TestRouterCacheEvictsLeastRecentlyUsedWithoutFlush(t *testing.T) {
	r := NewRouter(nil, Finder{Where: names.NewRules(), At: atAddr})
	src := netip.MustParseAddr("10.0.0.2")
	flow := func(port uint16) Flow {
		return Flow{Src: netip.AddrPortFrom(src, port), Dst: netip.MustParseAddrPort("1.1.1.1:443")}
	}
	for i := 1; i <= maxCache; i++ {
		r.Of(flow(uint16(i)), false)
	}
	r.Of(flow(1), false) // make the oldest inserted flow active again
	r.Of(flow(maxCache+1), false)
	if len(r.cache) != maxCache {
		t.Fatalf("cache size = %d, want %d", len(r.cache), maxCache)
	}
	if _, ok := r.cache[flow(1)]; !ok {
		t.Fatal("recently used flow was evicted")
	}
	if _, ok := r.cache[flow(2)]; ok {
		t.Fatal("least-recently-used flow was not evicted")
	}
}

func TestRouterWithoutMatcher(t *testing.T) {
	lines, where := testRules(t, "app,chrome.exe,direct", "port,*,proxy")
	r := NewRouter(lines, Finder{Where: where, At: atAddr})
	for port, want := range map[uint16]string{443: Proxy, 53: ""} { // DNS bypasses app and port rules
		f, begins, ok := FlowOf(ipv4(20, 17, "10.0.0.2", "1.1.1.1", 51000, port))
		if !ok || r.Whose(f) != nil {
			t.Fatalf("unexpected flow or process table for port %d", port)
		}
		if to, known, other := r.Packet(f, begins); !known || other || to != want {
			t.Errorf("port %d: Packet = (%q, %v, %v), want (%q, true, false)", port, to, known, other, want)
		}
	}
}

func TestRouterFailedRuleBlocks(t *testing.T) {
	const rule = `lua,return 'missing'`
	lines, where := testRules(t, rule, "port,*,direct")
	lines.Ways = func(string) (string, bool) { return "", false }
	r := NewRouter(lines, Finder{Where: where, At: atAddr})
	f := Flow{Src: netip.MustParseAddrPort("10.0.0.2:51000"), Dst: netip.MustParseAddrPort("1.1.1.1:443")}
	w, known, other := r.Of(f, false)
	if !known || other || w.To != Block || w.By != rule || !strings.Contains(w.Failed, "missing") {
		t.Fatalf("unknown lane: way=%+v known=%v other=%v", w, known, other)
	}
	failed := r.Failed()
	if failed[rule] != w.Failed {
		t.Fatalf("Failed = %v, want %q for %q", failed, w.Failed, rule)
	}
	delete(failed, rule)
	if r.Failed()[rule] != w.Failed {
		t.Error("mutating Failed snapshot changed router state")
	}
}
