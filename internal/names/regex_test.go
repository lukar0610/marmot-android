// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
package names

import (
	"net/netip"
	"strings"
	"testing"
)

func TestManualExpressions(t *testing.T) {
	r := NewRules()
	for _, line := range []string{`suffix,example.org,proxy`, `regex,^cdn[0-9]{1,3}\.example\.org$,direct`, `domain,cdn2.example.org,block`, `ip-regex,^203\.0\.113\.[0-9]{1,3}$,direct`} {
		if !IsNameRule(strings.SplitN(line, ",", 2)[0]) {
			t.Fatal(line)
		}
		if err := r.Add(line, ""); err != nil {
			t.Fatal(err)
		}
	}
	for name, want := range map[string]Verdict{"CdN13.example.org.": Direct, "cdn2.example.org": Block, "cdn1234.example.org": Proxy, "cdn1.example.org.evil": None, "203.0.113.5": None} {
		if v, _ := r.Match(name); v != want {
			t.Errorf("%s => %v, want %v", name, v, want)
		}
	}
	if r.direct != 2 {
		t.Fatalf("direct rule count = %d, want 2", r.direct)
	}
	for range 2 {
		if rule, _ := r.Net(netip.MustParseAddr("203.0.113.5")); rule == nil || rule.Verdict != Direct {
			t.Fatal("ip match")
		}
		if rule, _ := r.Net(netip.MustParseAddr("203.0.112.5")); rule != nil {
			t.Fatal("unrelated ip")
		}
	}
	for _, bad := range []string{`regex,[,direct`, `regex,,direct`, `regex,(?=bad),direct`, `ip-regex,.*,proxy`} {
		if CheckRule(bad) == nil {
			t.Errorf("accepted %s", bad)
		}
	}
}
