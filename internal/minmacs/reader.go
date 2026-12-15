package minmacs

import (
	"bytes"
	"context"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"sync"
	"time"
)

// Reader belongs to one enrolled execution host. Only the background poller
// touches the file, and it never holds the turn lock across I/O or decoding.
type Reader struct {
	host string
	read func() ([]byte, error)
	now  func() time.Time

	mu              sync.Mutex
	last            sample
	raw             []byte
	live            bool
	age             time.Duration
	measured        time.Time
	candidate       signal
	since           time.Time
	confirmed       bool
	sessions        map[string]signal
	pressure, quota alert
}

// Start is called only for an explicit opt-in. Unsupported hosts never poll.
func Start(ctx context.Context, host, path string) *Reader {
	return start(ctx, host, path, runtime.GOOS)
}

func start(ctx context.Context, host, path, platform string) *Reader {
	if platform != "darwin" || !id.MatchString(HostID(host)) {
		return &Reader{}
	}
	if path == "" {
		home, err := os.UserHomeDir()
		if err != nil {
			return &Reader{}
		}
		path = filepath.Join(home, "Library", "Application Support", "MinMacs", "v2", "system.pulse.v1.json")
	}
	r := newReader(HostID(host), func() ([]byte, error) {
		info, err := os.Lstat(path)
		if err != nil {
			return nil, err
		}
		if !info.Mode().IsRegular() || info.Size() > limit {
			return nil, invalid
		}
		f, err := os.Open(path)
		if err != nil {
			return nil, err
		}
		defer f.Close()
		return io.ReadAll(io.LimitReader(f, limit+1))
	}, time.Now)
	go func() {
		for ctx.Err() == nil {
			delay := r.poll()
			select {
			case <-ctx.Done():
				return
			case <-time.After(delay):
			}
		}
	}()
	return r
}

func newReader(host string, read func() ([]byte, error), now func() time.Time) *Reader {
	return &Reader{host: host, read: read, now: now, sessions: make(map[string]signal)}
}

const (
	pollInterval = 5 * time.Second
	missingRetry = 300 * time.Second
	stoppedRetry = 30 * time.Second
)

func (r *Reader) poll() time.Duration {
	raw, err := r.read()
	now := r.now()
	var s sample
	if err == nil {
		s, err = decode(raw, r.host, now.Unix())
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if err != nil || !r.accept(s, raw, now) {
		r.live = false
		r.confirmed = false
		r.since = time.Time{}
		if os.IsNotExist(err) {
			return missingRetry
		}
		return stoppedRetry
	}
	if r.age >= 61*time.Second {
		return stoppedRetry
	}
	return pollInterval
}

// Use elapsed time even if the wall clock went backwards. A forward wall
// jump (including sleep) also counts, and its high-water mark never resets
// on a reread of the same sequence.
func (r *Reader) advance(now time.Time) {
	elapsed := max(time.Duration(0), now.Sub(r.measured))
	r.age = max(r.age+elapsed, now.Sub(time.Unix(r.last.ts, 0)))
	r.measured = now
}

func (r *Reader) accept(s sample, raw []byte, now time.Time) bool {
	prev := r.last
	if r.raw != nil {
		if s.epoch < prev.epoch || s.epoch == prev.epoch && (s.seq < prev.seq || s.run != prev.run) {
			return false
		}
		r.advance(now)
		if s.epoch == prev.epoch && s.seq == prev.seq {
			if !bytes.Equal(raw, r.raw) {
				return false
			}
			r.live = true
			return true
		}
	}
	gap := !r.live || s.epoch != prev.epoch || r.age >= 16*time.Second
	r.last = s
	r.raw = bytes.Clone(raw)
	r.live = true
	r.measured = now
	r.age = now.Sub(time.Unix(s.ts, 0))
	if gap || s.signal != r.candidate {
		r.candidate = s.signal
		r.since = now
		r.confirmed = false
	}
	if r.age < 16*time.Second {
		r.confirmed = now.Sub(r.since) >= 10*time.Second
		r.pressure.observe(s.pressure == "normal", gap)
		r.quota.observe(s.quota == "ok", gap)
	}
	return true
}
