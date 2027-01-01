// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package mobile

import (
	"context"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"net"
	"runtime"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/AFK-in-RL/tsubasa/checksum"
	"github.com/AFK-in-RL/tsubasa/crypto"
	"github.com/AFK-in-RL/tsubasa/memory"
	"github.com/AFK-in-RL/tsubasa/netstack"
	"github.com/AFK-in-RL/tsubasa/relay"
	"github.com/AFK-in-RL/tsubasa/sizing"
)

// flow is the adapter a VPN service would hold: it keeps what it is given.
type flow struct {
	mu    sync.Mutex
	given [][]byte
}

func (*flow) ChangeSettings(string) {}
func (*flow) MemoryLeft() int64     { return 0 }

func (f *flow) WritePacket(p []byte) {
	f.mu.Lock()
	f.given = append(f.given, append([]byte(nil), p...))
	f.mu.Unlock()
}

func (f *flow) find(ok func([]byte) bool) []byte {
	f.mu.Lock()
	defer f.mu.Unlock()
	for _, p := range f.given {
		if ok(p) {
			return p
		}
	}
	return nil
}

// batchOf is the packets as the adapter's reader hands them over: each with
// its length in two bytes in front.
func batchOf(packets ...[]byte) []byte {
	var b []byte
	for _, p := range packets {
		b = append(b, byte(len(p)>>8), byte(len(p)))
		b = append(b, p...)
	}
	return b
}

// question is the IPv4 packet of a DNS question for name's address, from the
// adapter's address to a resolver.
func question(id uint16, name string) []byte {
	q := []byte{byte(id >> 8), byte(id), 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0}
	for _, label := range strings.Split(name, ".") {
		q = append(q, byte(len(label)))
		q = append(q, label...)
	}
	q = append(q, 0, 0, 1, 0, 1)
	p := make([]byte, 28+len(q))
	p[0], p[8], p[9] = 0x45, 64, 17
	binary.BigEndian.PutUint16(p[2:], uint16(len(p)))
	copy(p[12:16], net.IPv4(10, 9, 0, 2).To4())
	copy(p[16:20], net.IPv4(198, 51, 100, 53).To4())
	binary.BigEndian.PutUint16(p[20:], 50000)
	binary.BigEndian.PutUint16(p[22:], 53)
	binary.BigEndian.PutUint16(p[24:], uint16(8+len(q)))
	copy(p[28:], q)
	return p
}

type flowAttempt chan struct{}

func (a flowAttempt) DialContext(context.Context, string, string) (net.Conn, error) {
	a <- struct{}{}
	return nil, net.ErrClosed // no real network access
}

// Android reports no native allowance. With the extension's 34 MiB fallback,
// a busy tunnel could still answer /status but netstack would silently turn
// away both TCP and UDP before even asking the dialer.
func TestAndroidBusyTunnelAcceptsNewFlows(t *testing.T) {
	stop := watchMemory("android", func() int64 { return 0 }, func(int64) {})
	defer stop()
	if !memory.Short() {
		t.Fatal("the phone must still use compact per-connection buffers")
	}
	attempt := make(flowAttempt, 1)
	stack, err := netstack.New(1380, attempt, func([]byte) error { return nil })
	if err != nil {
		t.Fatal(err)
	}
	defer stack.Close()
	busy := make([]byte, 40<<20)
	runtime.GC()
	p := question(1, "local.test")
	checksum.Header(p)
	stack.Inject(p)
	select {
	case <-attempt:
	case <-time.After(time.Second):
		t.Fatalf("no new flow: live=%d limit=%d full=%v", memory.Live(), memory.Limit(), memory.Full())
	}
	runtime.KeepAlive(busy)
}

// The calls a VPN service makes, in the order it makes them: the keys from
// the application, start with a configuration and the adapter, packets in and
// out, a question to the tunnel about itself, stop; and what each says when
// made out of turn or with what is wrong.
func TestTunnelStartUseStop(t *testing.T) {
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
	go relay.NewServer(srvConn, sink.LocalAddr().(*net.UDPAddr), relay.Config{
		PSK: crypto.DerivePSK(password), Win: sizing.Window{}, MaxWire: 1452, Policy: sizing.Auto, Streams: true,
	}).Run(ctx)
	config := fmt.Sprintf(`
exits = ["test=%s"]
password = %q
tun-addr = "10.9.0.2/24"
dns = ["198.51.100.53"]
ask-where = false
window = "none"
calibrate = false

[route]
china-direct = false
rules = ["domain,blocked.example,block"]

[names]
auto = false
`, srvConn.LocalAddr(), password)

	// The application derives the keys; the service takes them.
	keys, err := DeriveKeys(config)
	if err != nil {
		t.Fatalf("DeriveKeys: %v", err)
	}
	var byPassword map[string]string
	if err := json.Unmarshal([]byte(keys), &byPassword); err != nil || len(byPassword) != 1 {
		t.Fatalf("the keys: %d of them (%v), want the one of the configuration's password", len(byPassword), err)
	}
	if key, _ := base64.StdEncoding.DecodeString(byPassword[password]); string(key) != string(crypto.DerivePSK(password)) {
		t.Fatal("the key DeriveKeys gave is not the password's")
	}
	if err := PrimeKeys(keys); err != nil {
		t.Fatalf("PrimeKeys: %v", err)
	}
	if err := PrimeKeys("not json"); err == nil {
		t.Fatal("keys that are no JSON were taken")
	}

	f := &flow{}
	if TunnelRunning() {
		t.Fatal("a tunnel runs before any was started")
	}
	if _, err := StartTunnel(config, "", nil); err == nil || TunnelRunning() {
		t.Fatalf("no adapter: StartTunnel returned %v, running %v", err, TunnelRunning())
	}
	if _, err := StartTunnel("exits = [", "", f); err == nil || TunnelRunning() {
		t.Fatalf("a configuration that is not one: StartTunnel returned %v, running %v", err, TunnelRunning())
	}
	settings, err := StartPacketTunnel(config, "", f)
	if err != nil {
		t.Fatalf("StartPacketTunnel: %v", err)
	}
	defer StopTunnel()
	var s struct {
		Address string
		Prefix  int
		MTU     int
		DNS     []string
		Outside []string
		IPv6    bool
	}
	wantMTU := 1380
	if runtime.GOOS == "linux" || runtime.GOOS == "android" {
		wantMTU = 65535
	}
	if err := json.Unmarshal([]byte(settings), &s); err != nil || s.Address != "10.9.0.2" || s.Prefix != 24 || s.MTU != wantMTU ||
		len(s.DNS) != 1 || s.DNS[0] != "198.51.100.53" || len(s.Outside) != 1 || s.Outside[0] != "127.0.0.1/32" || !s.IPv6 {
		t.Fatalf("what the adapter is to be given: %s (%v)", settings, err)
	}
	if !TunnelRunning() {
		t.Fatal("started, and not running")
	}
	if _, err := StartTunnel(config, "", f); err == nil {
		t.Fatal("a second StartTunnel while one runs returned no error")
	}

	// A packet in, and the packet that answers it out: the names desk says
	// at once that a blocked name does not exist.
	InputPacket(question(41, "blocked.example"))
	var answer []byte
	for end := time.Now().Add(5 * time.Second); answer == nil && time.Now().Before(end); time.Sleep(10 * time.Millisecond) {
		answer = f.find(func(p []byte) bool { return len(p) >= 40 && p[9] == 17 && binary.BigEndian.Uint16(p[20:]) == 53 })
	}
	if answer == nil || binary.BigEndian.Uint16(answer[28:]) != 41 || answer[31]&0x0f != 3 ||
		!net.IP(answer[16:20]).Equal(net.IPv4(10, 9, 0, 2)) || binary.BigEndian.Uint16(answer[22:]) != 50000 {
		t.Fatalf("the answer about a blocked name: % x, want NXDOMAIN to question 41, to the socket that asked", answer)
	}

	// A reader that has more than one packet waiting hands them over as a
	// batch, and every packet of it is answered.
	InputPackets(batchOf(question(43, "blocked.example"), question(44, "blocked.example")))
	for _, id := range []uint16{43, 44} {
		var reply []byte
		for end := time.Now().Add(5 * time.Second); reply == nil && time.Now().Before(end); time.Sleep(10 * time.Millisecond) {
			reply = f.find(func(p []byte) bool {
				return len(p) >= 40 && p[9] == 17 && binary.BigEndian.Uint16(p[20:]) == 53 && binary.BigEndian.Uint16(p[28:]) == id
			})
		}
		if reply == nil || reply[31]&0x0f != 3 {
			t.Fatalf("the answer about the name of question %d in a batch: % x", id, reply)
		}
	}

	var got struct {
		Status int
		Body   string
	}
	if err := json.Unmarshal([]byte(TunnelControlJSON("GET", "/status", "")), &got); err != nil || got.Status != 200 || !strings.Contains(got.Body, `"active": "test"`) {
		t.Fatalf("GET /status of the tunnel: %+v (%v)", got, err)
	}

	// The mobile panel gets upstream's structured response. Android's JSON
	// channel keeps the ledger array and a text body, even for empty replies.
	var panel struct {
		Flows json.RawMessage `json:"flows"`
	}
	resp := TunnelControl("GET", "/flows", "")
	if resp.Status != 200 || json.Unmarshal(resp.Body, &panel) != nil || panel.Flows == nil {
		t.Fatalf("panel /flows: %d %s", resp.Status, resp.Body)
	}
	for _, tc := range []struct {
		method, target, body string
		status               int
		prefix               string
	}{
		{"GET", "/flows", "", 200, "["},
		{"GET", "/flows?verbose=1", "", 200, "["},
		{"GET", "/traffic?days=7", "", 200, "{"},
		{"GET", "/traffic/owners", "", 200, "["},
		{"POST", "/traffic/owners", "[]", 204, ""},
		{"POST", "/traffic/owners", "{", 400, "bad json:"},
	} {
		raw := TunnelControlJSON(tc.method, tc.target, tc.body)
		var fields map[string]any
		if err := json.Unmarshal([]byte(raw), &fields); err != nil || fields["status"] != float64(tc.status) {
			t.Fatalf("%s %s: %s (%v)", tc.method, tc.target, raw, err)
		}
		body, ok := fields["body"].(string)
		if !ok || !strings.HasPrefix(body, tc.prefix) || tc.status == 204 && body != "" || tc.status == 200 && !json.Valid([]byte(body)) {
			t.Fatalf("%s %s: unexpected response body: %s", tc.method, tc.target, raw)
		}
	}

	StopTunnel()
	if TunnelRunning() {
		t.Fatal("stopped, and running")
	}
	if err := json.Unmarshal([]byte(TunnelControlJSON("GET", "/status", "")), &got); err != nil || got.Status != 503 || got.Body != "no tunnel is running" {
		t.Fatalf("GET /status with no tunnel: %+v (%v)", got, err)
	}
	InputPacket(question(42, "blocked.example")) // with no tunnel: dropped, and no harm
	InputPackets(batchOf(question(43, "blocked.example")))
	StopTunnel() // and a second stop does nothing
}
