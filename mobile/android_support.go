// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package mobile

import (
	"encoding/json"
	"errors"
	"os"
	"strings"

	"github.com/AFK-in-RL/yamabiko/internal/names"
)

// TunnelControlJSON keeps the Flutter platform channel's string contract. The
// upstream TunnelControl returns bytes (including non-JSON and binary bodies);
// here the body is text, not the base64 encoding of a JSON []byte field.
func TunnelControlJSON(method, target, body string) string {
	// The Android client uses /flows for the ledger's per-app array, not
	// the panel's object containing a list of open streams.
	if path, _, _ := strings.Cut(target, "?"); path == "/flows" {
		target = "/traffic" + target
	}
	answer := TunnelControl(method, target, body)
	b, _ := json.Marshal(struct {
		Status int    `json:"status"`
		Body   string `json:"body"`
	}{answer.Status, string(answer.Body)})
	return string(b)
}

// CheckPattern validates the exact expression syntax used at tunnel startup.
func CheckPattern(pattern string) string {
	if err := names.NewRules().Check("regex,"+pattern+",direct", ""); err != nil {
		return err.Error()
	}
	return ""
}

// DownloadRelease writes a temporary release file using the running VPN, without
// holding the lifecycle lock across network I/O. Tunnel shutdown cancels it.
func DownloadRelease(url, path string, size int64) error {
	tunnel.Lock()
	run := tunnel.run
	tunnel.Unlock()
	if run == nil {
		return errors.New("no active tunnel")
	}
	f, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err != nil {
		return err
	}
	err = run.DownloadAPK(url, f, size)
	closeErr := f.Close()
	if err != nil {
		return err
	}
	return closeErr
}
