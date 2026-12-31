// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package mobile

import (
	"fmt"
	"log"
	"math"
	"os"
	"path/filepath"
	"runtime/debug"
	"sync"
	"sync/atomic"

	"github.com/AFK-in-RL/tsubasa/memory"
)

// iOS can end a VPN extension that exceeds its allowance (50 MB on known
// versions). Android runs a foreground service, not such an extension.
// Each run leaves word of itself for the next.

const (
	memorySpare   = 5 << 20  // behind the runtime's limit, its almost_full: it goes over that for a moment, and the rest of the process takes some
	memoryLeast   = 16 << 20 // that a tunnel can do with
	memoryWall    = 7 << 20  // with less than this left nothing new is taken
	memoryUntold  = 34 << 20 // fallback for the extension
	memoryAndroid = 96 << 20 // three stream windows, still below memory.Short's 128 MiB cutoff
)

// watchMemory has the runtime keep within what left says is left to this process, asked again
// after each collection of garbage: what the system's own part takes comes and goes. It tells
// low the least there has been. In between the system is asked before more is taken (memory.Take).
func watchMemory(platform string, left func() int64, low func(int64)) (stop func()) {
	if platform == "android" && left() == 0 {
		// A zero reading is not a native limit. With the extension budget,
		// live objects plus stacks alone can trip memory.Full: the VPN stays
		// up but netstack stops accepting new flows. Keep compact buffers
		// and a finite budget, without asking the JVM after every GC.
		memory.Keep(memoryAndroid)
		var full bool
		return memory.EachCollection(func() {
			if now := memory.Full(); now != full {
				full = now
				log.Printf("yamabiko: tunnel memory full=%t live=%d MiB held=%d MiB limit=%d MiB", full, memory.Live()>>20, memory.Held()>>20, memory.Limit()>>20)
			}
		})
	}
	var least atomic.Int64
	least.Store(math.MaxInt64)
	ask := func() int64 {
		n := left()
		if was := least.Load(); n > 0 && n < was && least.CompareAndSwap(was, n) {
			low(n)
		}
		return n
	}
	over := memory.Follow(func() int64 {
		if n := ask(); n > 0 {
			return n
		}
		return memoryUntold + memorySpare - int64(memory.Held())
	}, memorySpare, memoryLeast)
	if ask() > 0 {
		memory.From(ask, memoryWall)
	}
	return func() { over(); memory.From(nil, 0) }
}

// word is what a run leaves in a directory until its eop: the least memory that was left to
// it, and what the Go runtime says where it is that which breaks off.
type word struct {
	low, crash string // files

	mu   sync.Mutex
	said int64 // megabytes
	over bool
}

// leaveWord begins a run's in dir, and logs what one left there that did not come to its end.
func leaveWord(dir string) *word {
	if dir == "" {
		return nil
	}
	w := &word{low: filepath.Join(dir, "run"), crash: filepath.Join(dir, "crash"), said: math.MaxInt64}
	if low, err := os.ReadFile(w.low); err == nil {
		how := "the system ended it, or the phone was turned off"
		if b, _ := os.ReadFile(w.crash); len(b) > 0 {
			how = string(b[:min(len(b), 1000)])
		}
		if len(low) > 0 {
			how = fmt.Sprintf("%s, and %s", low, how)
		}
		log.Printf("yamabiko: the last run broke off: %s", how)
	}
	_ = os.WriteFile(w.low, nil, 0o600)
	if f, err := os.Create(w.crash); err == nil {
		_ = debug.SetCrashOutput(f, debug.CrashOptions{})
		_ = f.Close()
	}
	return w
}

// tell notes the least that has been left, a megabyte at a time.
func (w *word) tell(left int64) {
	if w == nil {
		return
	}
	w.mu.Lock()
	defer w.mu.Unlock()
	if left >>= 20; !w.over && left < w.said {
		w.said = left
		_ = os.WriteFile(w.low, fmt.Appendf(nil, "%d MB of memory were left to it at the least, when it held %d by its own count", left, memory.Held()>>20), 0o600)
	}
}

// ended takes it back.
func (w *word) ended() {
	if w == nil {
		return
	}
	w.mu.Lock()
	defer w.mu.Unlock()
	w.over = true
	_ = debug.SetCrashOutput(nil, debug.CrashOptions{})
	_ = os.Remove(w.low)
	_ = os.Remove(w.crash)
}
