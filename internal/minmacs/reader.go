package minmacs

import (
	"bytes"
	"context"
	"os"
	"path/filepath"
	"runtime"
	"sync"
	"time"
)

// Reader belongs to one enrolled execution host. Only the background poller
// touches the file, and it never holds the turn lock across I/O or decoding.
type Reader struct {
	host       string
	read       func() ([]byte, error)
	now        func() time.Time
	tick       func() time.Duration
	fleetQuota func() string

	mu              sync.Mutex
	last            sample
	raw             []byte
	live            bool
	age             time.Duration
	measured        time.Duration
	candidate       signal
	pulseSince      int64
	quotaSince      time.Time
	confirmed       bool
	sessions        map[string]signal
	order           []string
	next            int
	pressure, quota alert
}

// Start is called only for an explicit opt-in. Unsupported hosts never poll.
func Start(ctx context.Context, host, path string, quota func() string) *Reader {
	return start(ctx, host, path, runtime.GOOS, quota)
}

func start(ctx context.Context, host, path, platform string, quota func() string) *Reader {
	if platform != "darwin" || !id.MatchString(host) {
		return &Reader{}
	}
	if path == "" {
		home, err := os.UserHomeDir()
		if err != nil {
			return &Reader{}
		}
		path = filepath.Join(home, "Library", "Application Support", "MinMacs", "v2", "system.pulse.v1.json")
	}
	r := newReader(host, func() ([]byte, error) { return readLocal(path) }, time.Now)
	r.fleetQuota = quota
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
	return &Reader{host: host, read: read, now: now, tick: continuous, sessions: make(map[string]signal)}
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
		if r.fleetQuota != nil {
			switch q := r.fleetQuota(); q {
			case "ok", "warn", "critical":
				s.quota = q
			}
		}
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if err != nil || !r.accept(s, raw, now) {
		r.live = false
		r.confirmed = false
		r.candidate = signal{}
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
	tick := r.tick()
	if tick < 0 || tick < r.measured {
		r.age = 61 * time.Second
		return
	}
	elapsed := tick - r.measured
	r.age = max(r.age+elapsed, now.Sub(time.Unix(r.last.ts, 0)))
	r.measured = tick
}

func (r *Reader) startCandidate(s sample, now time.Time) {
	// Fleet quota is sampled at poll time, even on an older daemon write.
	if s.quota != r.candidate.quota {
		r.quotaSince = now
	}
	r.candidate, r.pulseSince, r.confirmed = s.signal, s.ts, false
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
			// A quota update can arrive independently of a daemon write.
			// This generation can start a candidate, never confirm it.
			if !r.live || s.quota != prev.quota {
				r.last.quota = s.quota
				r.startCandidate(s, now)
			}
			r.live = true
			return true
		}
	}
	gap := !r.live || s.epoch != prev.epoch || r.age >= 16*time.Second
	r.last = s
	r.raw = bytes.Clone(raw)
	r.live = true
	r.measured = r.tick()
	if r.measured < 0 {
		return false
	}
	r.age = now.Sub(time.Unix(s.ts, 0))
	if gap || s.signal != r.candidate || s.ts < r.pulseSince {
		r.startCandidate(s, now)
	}
	if r.age < 16*time.Second {
		// Require both a distinct measurement ten seconds later and ten
		// seconds of elapsed time since observing the current fleet quota.
		r.confirmed = s.ts-r.pulseSince >= 10 && now.Sub(r.quotaSince) >= 10*time.Second &&
			time.Unix(s.ts, 0).Sub(r.quotaSince) >= 10*time.Second
		r.pressure.observe(s.phase != "pressure" && s.phase != "unknown", gap)
		r.quota.observe(s.quota == "ok", gap)
	}
	return true
}
