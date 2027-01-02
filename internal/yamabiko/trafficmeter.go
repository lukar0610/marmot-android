// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package yamabiko

import (
	"context"
	"net"
	"net/netip"

	"github.com/AFK-in-RL/tsubasa/ferry"
	"github.com/AFK-in-RL/tsubasa/netstack"
	"github.com/AFK-in-RL/yamabiko/internal/traffic"
)

// hostOnly gives the address part of "addr:port".
func hostOnly(addr string) string {
	if h, _, err := net.SplitHostPort(addr); err == nil {
		return h
	}
	return addr
}

// flowProto says the protocol name the ledger uses for a dial network name.
// (Named flowProto since upstream's tunmux.go took flowOf for the packet form.)
func flowProto(network, local, remote string) (proto, l, r string) {
	switch network {
	case "tcp", "tcp4", "tcp6":
		proto = "tcp"
	case "udp", "udp4", "udp6":
		proto = "udp"
	default:
		return "", "", ""
	}
	return proto, local, remote
}

// meterConn counts one connection's bytes as they move: what is read came
// down, what is written went up. When it was dialled for a flow (the
// application's own socket is known), the bytes also count towards that flow,
// and the first bytes written are read for a TLS server name.
type meterConn struct {
	net.Conn
	m     *traffic.Meter
	host  string
	route string

	proto  string
	local  string
	remote string

	sni  bool // read the first bytes for a TLS server name
	buf  []byte
	done bool
}

// Pass through optional stream operations. In particular, closing only the
// request side must not discard an answer that is still on its way.
func (c *meterConn) WaitRead() bool { return ferry.Wait(c.Conn) }
func (c *meterConn) Cut()           { ferry.Cut(c.Conn) }
func (c *meterConn) CloseWrite() error {
	if half, ok := c.Conn.(interface{ CloseWrite() error }); ok {
		return half.CloseWrite()
	}
	return c.Close()
}

// firstBytes keeps the first bytes the application writes, up to the size a
// ClientHello takes, and reads a server name out of them when they hold one.
func (c *meterConn) firstBytes(p []byte) {
	if c.done || len(c.buf) >= 2048 {
		c.done = true
		return
	}
	if room := 2048 - len(c.buf); len(p) > room {
		c.buf = append(c.buf, p[:room]...)
	} else {
		c.buf = append(c.buf, p...)
	}
	name, ok := clientHelloSNI(c.buf)
	switch {
	case name != "":
		c.m.LearnSNI(c.host, name)
		c.done, c.buf = true, nil
	case ok:
		c.done, c.buf = true, nil
	}
}

func (c *meterConn) Read(p []byte) (int, error) {
	n, err := c.Conn.Read(p)
	if n > 0 {
		c.m.Add(c.host, c.route, 0, uint64(n))
		if c.proto != "" {
			c.m.AddFlow(c.proto, c.local, c.remote, c.route, 0, uint64(n))
		}
	}
	return n, err
}

func (c *meterConn) Write(p []byte) (int, error) {
	n, err := c.Conn.Write(p)
	c.recordWrite(p[:n])
	return n, err
}

func (c *meterConn) recordWrite(p []byte) {
	if len(p) == 0 {
		return
	}
	c.m.Add(c.host, c.route, uint64(len(p)), 0)
	if c.proto != "" {
		c.m.AddFlow(c.proto, c.local, c.remote, c.route, uint64(len(p)), 0)
	}
	if c.sni {
		c.firstBytes(p)
	}
}

// meterDialer opens the connections that go outside the tunnel (the direct
// engine's) and counts them as they move.
type meterDialer struct {
	dialer netstack.Dialer
	m      *traffic.Meter
}

func (d *meterDialer) DialContext(ctx context.Context, network, addr string) (net.Conn, error) {
	c, err := d.dialer.DialContext(ctx, network, addr)
	if err != nil {
		return nil, err
	}
	return metered(c, d.m, ctx, network, addr, traffic.RouteDirect), nil
}

func metered(c net.Conn, meter *traffic.Meter, ctx context.Context, network, addr, route string) net.Conn {
	return meteredFrom(c, meter, netstack.Source(ctx), network, addr, route)
}

// DNS and first-write retries have their own deadline, not the dial context.
// Attribute each to the socket the application opened, not the replacement.
func (r *streamRouter) meterFlow(c net.Conn, k flowKey, route string) net.Conn {
	network := "tcp"
	if k.UDP {
		network = "udp"
	}
	return meteredFrom(c, r.meter, k.Src, network, k.Dst.String(), route)
}

func meteredFrom(c net.Conn, meter *traffic.Meter, src netip.AddrPort, network, addr, route string) net.Conn {
	if meter == nil {
		return c
	}
	var local string
	if src.IsValid() {
		local = src.String()
	}
	proto, l, r := flowProto(network, local, addr)
	return &meterConn{Conn: c, m: meter, host: hostOnly(addr), route: route, proto: proto, local: l, remote: r, sni: proto == "tcp"}
}
