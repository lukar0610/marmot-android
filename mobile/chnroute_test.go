// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package mobile

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/AFK-in-RL/yamabiko/internal/chnroute"
)

func TestChnrouteInfoEmbedded(t *testing.T) {
	parts := strings.Split(ChnrouteInfo(), "|")
	if len(parts) != 2 {
		t.Fatalf("info = %q, want date|count", ChnrouteInfo())
	}
	if parts[0] == "" {
		t.Errorf("embedded rule book carries no date")
	}
	if _, err := time.Parse("2006-01-02", parts[0]); err != nil {
		t.Errorf("date %q: %v", parts[0], err)
	}
	if n := len(book.cidrs); n < 4000 {
		t.Errorf("only %d CIDRs", n)
	}
}

func TestSetDataDirUsesRefreshedBook(t *testing.T) {
	book.Lock()
	oldDate, oldCidrs, oldPath := book.date, book.cidrs, book.path
	book.Unlock()
	t.Cleanup(func() {
		book.Lock()
		book.date, book.cidrs, book.path = oldDate, oldCidrs, oldPath
		book.Unlock()
		chnroute.SetCIDRs(oldCidrs)
		resetChina()
	})

	dir := t.TempDir()
	// A book too small to be a real list is ignored.
	small := filepath.Join(dir, bookFile)
	if err := os.WriteFile(small, []byte("# date: 2026-01-01\n1.2.3.0/24\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	SetDataDir(dir)
	if got := len(book.cidrs); got < 4000 {
		t.Fatalf("tiny book was accepted (%d cidrs)", got)
	}

	var b strings.Builder
	b.WriteString("# date: 2026-01-02\n")
	for i := 0; i < 1200; i++ {
		fmt.Fprintf(&b, "10.%d.%d.0/24\n", i/256, i%256)
	}
	if err := os.WriteFile(small, []byte(b.String()), 0o600); err != nil {
		t.Fatal(err)
	}
	SetDataDir(dir)
	if got, want := ChnrouteInfo(), "2026-01-02|1200"; got != want {
		t.Errorf("info = %q, want %q", got, want)
	}
}

func TestRejectIncompleteOrInvalidChinaBook(t *testing.T) {
	for _, body := range []string{"1.2.3.0/24\n", "0.0.0.0/0\n"} {
		s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
			_, _ = w.Write([]byte(body))
		}))
		_, err := fetchCNURL(s.Client(), s.URL)
		s.Close()
		if err == nil {
			t.Errorf("accepted %q", body)
		}
	}
	path := filepath.Join(t.TempDir(), bookFile)
	if err := os.WriteFile(path, []byte(strings.Repeat("192.0.2.0/24\n", minBookEntries)), 0600); err != nil {
		t.Fatal(err)
	}
	if _, _, ok := readBook(path); ok {
		t.Fatal("duplicate prefixes counted toward minimum")
	}
	valid := strings.Join(chnroute.CIDRs()[:minBookEntries], "\n") + "\n"
	for _, line := range []string{"broken", "2001:db8::/32", "0.0.0.0/0"} {
		if err := os.WriteFile(path, []byte(valid+line), 0600); err != nil {
			t.Fatal(err)
		}
		if _, _, ok := readBook(path); ok {
			t.Errorf("accepted corrupt entry %q", line)
		}
	}
}
