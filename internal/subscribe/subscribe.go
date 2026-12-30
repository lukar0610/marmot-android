// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Package subscribe handles tsubasa node share-links and subscriptions — the
// dominant way people distribute and import proxy nodes. A node is encoded as a
// tsubasa:// URI; a subscription is a (usually base64-wrapped) list of them,
// fetched from a URL. The client imports a subscription into its exit list.
//
//	tsubasa://PASSWORD@host:port?obfs=tls#Main
package subscribe

import (
	"context"
	"encoding/base64"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"

	upstream "github.com/AFK-in-RL/tsubasa/subscribe"
)

const (
	maxSubscriptionBody  = 4 << 20
	maxSubscriptionNodes = 4096
)

// Node follows upstream, including the extra paths and tunnel address.
type Node = upstream.Node

// ParsePorts uses the same limits for global settings and individual links.
func ParsePorts(list []string) ([]uint16, error) { return upstream.ParsePorts(list) }

// ParseURI preserves Marmot's obfs=quic spelling (on, prefix none). Use
// upstream validation for every other field, including look conflicts.
func ParseURI(raw string) (Node, error) {
	u, err := url.Parse(strings.TrimSpace(raw))
	if err != nil || !strings.EqualFold(u.Query().Get("obfs"), "quic") {
		return upstream.ParseURI(raw)
	}
	q := u.Query()
	q.Set("obfs", "tls") // upstream's spelling for enabled obfuscation
	u.RawQuery = q.Encode()
	n, err := upstream.ParseURI(u.String())
	if err == nil {
		n.ObfsPrefix = "none"
	}
	return n, err
}

// URI keeps enabled QUIC obfuscation distinct from obfs=none (disabled).
func URI(n Node) string {
	if n.Obfs && n.ObfsPrefix == "none" {
		n.ObfsPrefix = "quic"
	}
	return n.URI()
}

// ParseSubscription parses a subscription body: optionally base64-wrapped,
// newline-separated tsubasa:// URIs. Non-tsubasa and blank lines are skipped.
func ParseSubscription(body []byte) ([]Node, error) {
	text := strings.TrimSpace(string(body))
	if decoded, ok := tryBase64(text); ok {
		text = decoded
	}
	var nodes []Node
	for _, line := range strings.FieldsFunc(text, func(r rune) bool { return r == '\n' || r == '\r' }) {
		line = strings.TrimSpace(line)
		if !strings.HasPrefix(line, "tsubasa://") {
			continue
		}
		n, err := ParseURI(line)
		if err != nil {
			return nil, err
		}
		nodes = append(nodes, n)
		if len(nodes) > maxSubscriptionNodes {
			return nil, fmt.Errorf("subscribe: node count exceeds %d", maxSubscriptionNodes)
		}
	}
	if len(nodes) == 0 {
		return nil, fmt.Errorf("subscribe: no tsubasa:// nodes found")
	}
	return nodes, nil
}

// Fetch downloads a subscription URL and parses it.
func Fetch(ctx context.Context, subURL string) ([]Node, error) {
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, subURL, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", "yamabiko")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("subscribe: HTTP %d", resp.StatusCode)
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, maxSubscriptionBody+1))
	if err != nil {
		return nil, err
	}
	if len(body) > maxSubscriptionBody {
		return nil, fmt.Errorf("subscribe: body exceeds %d bytes", maxSubscriptionBody)
	}
	return ParseSubscription(body)
}

// tryBase64 attempts to decode text as base64 (any common variant). It only
// reports success if the decoded bytes actually look like a node list, so a
// plaintext subscription is left untouched.
func tryBase64(text string) (string, bool) {
	compact := strings.Join(strings.Fields(text), "") // base64 may be wrapped
	for _, enc := range []*base64.Encoding{
		base64.StdEncoding, base64.RawStdEncoding,
		base64.URLEncoding, base64.RawURLEncoding,
	} {
		if dec, err := enc.DecodeString(compact); err == nil && strings.Contains(string(dec), "tsubasa://") {
			return string(dec), true
		}
	}
	return "", false
}
