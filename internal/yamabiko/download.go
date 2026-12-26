// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package yamabiko

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"regexp"
	"time"
)

var releaseAPK = regexp.MustCompile(`^https://github\.com/lukar0610/marmot-android/releases/download/v[0-9]+\.[0-9]+\.[0-9]+/yamabiko-android-(arm64-v8a|armeabi-v7a|x86_64)-[0-9]+\.[0-9]+\.[0-9]+\.apk$`)

// DownloadAPK reuses the tunnel's DNS and stream dialer, since Android
// excludes the VPN service's own UID. No local listener or arbitrary URL.
// The caller verifies the official digest before promoting the temporary file.
func (t *Tunnel) DownloadAPK(url string, dst io.Writer, size int64) error {
	if t.downloadDial == nil || !releaseAPK.MatchString(url) || size <= 0 || size > 256<<20 {
		return errors.New("invalid release or no tunnel dialer")
	}
	ctx, cancel := context.WithTimeout(t.ctx, 10*time.Minute)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, "GET", url, nil)
	if err != nil {
		return err
	}
	tr := &http.Transport{DialContext: t.downloadDial, DisableCompression: true, TLSHandshakeTimeout: 10 * time.Second, ResponseHeaderTimeout: 12 * time.Second}
	defer tr.CloseIdleConnections()
	client := http.Client{Transport: tr, CheckRedirect: func(r *http.Request, via []*http.Request) error {
		if len(via) > 5 || r.URL.Scheme != "https" || r.URL.User != nil {
			return errors.New("invalid release redirect")
		}
		switch r.URL.Host {
		case "github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com":
			return nil
		}
		return errors.New("unknown release host")
	}}
	const idle = 15 * time.Second
	timer := time.AfterFunc(idle, cancel)
	defer timer.Stop()
	res, err := client.Do(req)
	if err != nil {
		return err
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK || (res.ContentLength >= 0 && res.ContentLength != size) {
		return fmt.Errorf("invalid release response: HTTP %d, length %d", res.StatusCode, res.ContentLength)
	}
	buf := make([]byte, 64<<10)
	var got int64
	for {
		n, err := res.Body.Read(buf)
		if n > 0 {
			timer.Reset(idle)
			got += int64(n)
			if got > size {
				return errors.New("release exceeds expected size")
			}
			if _, writeErr := dst.Write(buf[:n]); writeErr != nil {
				return writeErr
			}
		}
		if err == io.EOF && got == size {
			return nil
		}
		if err != nil {
			return err
		}
	}
}
