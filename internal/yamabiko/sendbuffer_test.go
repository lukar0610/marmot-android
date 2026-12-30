// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package yamabiko

import (
	"math"
	"testing"
)

// 313.91 budgets all streams together instead of a fixed buffer per upload.
func TestConnectionWindowFollowsTheMemoryLimit(t *testing.T) {
	for _, c := range []struct {
		limit int64
		want  uint64
	}{{math.MaxInt64, 0}, {96 << 20, 0}, {36 << 20, 12 << 20}, {128 << 10, 256 << 10}} {
		if got := connWindowFor(c.limit); got != c.want {
			t.Errorf("a limit of %d bytes: window %d, want %d", c.limit, got, c.want)
		}
	}
}
