// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package traffic

import (
	"encoding/binary"
	"net/netip"
)

// PacketPeer reads the IPv4 address as the app sees it: before outbound
// destination translation, or after inbound source translation.
func PacketPeer(pkt []byte, inbound bool) netip.Addr {
	if len(pkt) < 20 || pkt[0]>>4 != 4 {
		return netip.Addr{}
	}
	if inbound {
		return netip.AddrFrom4([4]byte(pkt[12:]))
	}
	return netip.AddrFrom4([4]byte(pkt[16:]))
}

// AddPacket charges a successfully forwarded packet to the app's original
// peer. Host totals include packets that have no TCP or UDP ports.
func (m *Meter) AddPacket(pkt []byte, inbound bool, peer netip.Addr) {
	if !peer.Is4() {
		return
	}
	up, down := uint64(len(pkt)), uint64(0)
	if inbound {
		up, down = down, up
	}
	m.Add(peer.String(), RouteProxy, up, down)
	if proto, local, remote, ok := packetFlow(pkt, inbound, peer); ok {
		m.AddFlow(proto, local, remote, RouteProxy, up, down)
	}
}

// Only the first fragment starts with the transport header. Other fragments
// still belong to the host but cannot identify an application socket.
func packetFlow(pkt []byte, inbound bool, peer netip.Addr) (proto, local, remote string, ok bool) {
	if !peer.Is4() || len(pkt) < 20 || binary.BigEndian.Uint16(pkt[6:])&0x1fff != 0 {
		return "", "", "", false
	}
	ihl := int(pkt[0]&0x0f) * 4
	if ihl < 20 || len(pkt) < ihl+4 {
		return "", "", "", false
	}
	switch pkt[9] {
	case 6:
		proto = "tcp"
	case 17:
		proto = "udp"
	default:
		return "", "", "", false
	}
	lport := binary.BigEndian.Uint16(pkt[ihl:])
	rport := binary.BigEndian.Uint16(pkt[ihl+2:])
	if inbound {
		lport, rport = rport, lport
	}
	app := PacketPeer(pkt, !inbound)
	return proto, netip.AddrPortFrom(app, lport).String(), netip.AddrPortFrom(peer, rport).String(), true
}
