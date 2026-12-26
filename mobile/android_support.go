// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package mobile

import (
	"errors"
	"os"

	"github.com/AFK-in-RL/yamabiko/internal/names"
)

// CheckPattern validates the exact expression syntax used at tunnel startup.
func CheckPattern(pattern string) string {
	if err := names.CheckRule("regex," + pattern + ",direct"); err != nil {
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
