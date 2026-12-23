// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package yamabiko

import (
	"bytes"
	"testing"

	"github.com/AFK-in-RL/tsubasa/crypto"
)

// countDerivations replaces the key derivation with a cheap stand-in that counts
// its calls, and starts from an empty cache.
//
// Restored from the fork's pskcache_test.go: upstream 310.30 dropped that file,
// and tunnel_test.go (kept from the fork) still asks for this helper.
func countDerivations(t *testing.T) *int {
	t.Helper()
	calls := 0
	old, oldKeys := deriveKey, derived.keys
	deriveKey = func(pw string) []byte {
		calls++
		return bytes.Repeat([]byte{byte(len(pw))}, crypto.PSKSize)
	}
	derived.keys = make(map[string][]byte)
	t.Cleanup(func() { deriveKey, derived.keys = old, oldKeys })
	return &calls
}
