// Package minmacs reads the opt-in, local system.pulse.v1 file. Only a
// projection of the measurements can reach a chat turn.
package minmacs

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"math"
	"regexp"
	"slices"
	"strconv"
	"strings"
)

const limit = 2048

var (
	id      = regexp.MustCompile("^[a-z0-9_-]{2,32}$")
	uuid    = regexp.MustCompile("^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$")
	invalid = errors.New("invalid system pulse")
)

// BoundHost accepts a different daemon ID only for an exact, locally
// configured execution_host_id=daemon_host_id pair. A bare legacy ID can
// only confirm the enrollment's own normalized ID.
func BoundHost(host, binding string) string {
	normalized := host
	if uuid.MatchString(host) {
		normalized = strings.ReplaceAll(host, "-", "")
	} else if !id.MatchString(host) {
		return ""
	}
	if enrolled, daemon, paired := strings.Cut(binding, "="); paired {
		if enrolled == host && id.MatchString(daemon) {
			return daemon
		}
		return ""
	}
	if binding == "" || binding == "@execution_host_id" || binding == normalized {
		return normalized
	}
	return ""
}

type object = map[string]any

// Read keys before building maps. Unmarshal alone accepts duplicates and
// case-insensitive struct fields. Only integer numbers occur in v1.
func value(d *json.Decoder, depth int) (any, error) {
	if depth > 6 {
		return nil, invalid
	}
	t, err := d.Token()
	if err != nil {
		return nil, err
	}
	switch t {
	case json.Delim('{'):
		m := object{}
		for d.More() {
			key, err := d.Token()
			k, ok := key.(string)
			if err != nil || !ok {
				return nil, invalid
			}
			if _, dup := m[k]; dup {
				return nil, invalid
			}
			v, err := value(d, depth+1)
			if err != nil {
				return nil, err
			}
			m[k] = v
		}
		_, err = d.Token()
		return m, err
	case json.Delim('['):
		var a []any
		for d.More() {
			v, err := value(d, depth+1)
			if err != nil {
				return nil, err
			}
			a = append(a, v)
		}
		_, err = d.Token()
		return a, err
	}
	if n, ok := t.(json.Number); ok {
		if strings.HasPrefix(n.String(), "-") {
			return n.Int64()
		}
		return strconv.ParseUint(n.String(), 10, 64)
	}
	return t, nil
}

type rule func(any) bool

func fields(schema map[string]rule) rule {
	return func(v any) bool {
		m, ok := v.(object)
		if !ok || len(m) != len(schema) {
			return false
		}
		for name, check := range schema {
			x, found := m[name]
			if !found || !check(x) {
				return false
			}
		}
		return true
	}
}

func oneOf(names ...string) rule {
	return func(v any) bool { s, ok := v.(string); return ok && slices.Contains(names, s) }
}

func tuple(checks ...rule) rule {
	return func(v any) bool {
		a, ok := v.([]any)
		if !ok || len(a) != len(checks) {
			return false
		}
		for i, test := range checks {
			if !test(a[i]) {
				return false
			}
		}
		return true
	}
}

func list(maxItems int, test rule) rule {
	return func(v any) bool {
		a, ok := v.([]any)
		if !ok || (maxItems > 0 && len(a) > maxItems) {
			return false
		}
		for _, item := range a {
			if !test(item) {
				return false
			}
		}
		return true
	}
}

func counts(names ...string) rule {
	return func(v any) bool {
		m, ok := v.(object)
		if !ok {
			return false
		}
		for k, n := range m {
			if !slices.Contains(names, k) || !natural(n) {
				return false
			}
		}
		return true
	}
}

func identifier(v any) bool    { s, ok := v.(string); return ok && id.MatchString(s) }
func natural(v any) bool       { _, ok := v.(uint64); return ok }
func positive(v any) bool      { return natural(v) && v.(uint64) > 0 }
func nullable(check rule) rule { return func(v any) bool { return v == nil || check(v) } }
func signed(v any) bool {
	if n, ok := v.(uint64); ok {
		return n <= math.MaxInt64
	}
	_, ok := v.(int64)
	return ok
}
func boolean(v any) bool { _, ok := v.(bool); return ok }

// FRIKKern/minmacs@18c16a59 docs/2.0/contracts/system.pulse.v1.json.
// All fields are required, including measurements whose value may be null.
var (
	optionalCount  = nullable(natural)
	optionalSigned = nullable(signed)
	service        = tuple(oneOf("ok", "down", "unknown"), optionalCount)
	category       = oneOf("worktree", "cache", "t3db", "snapshot", "claude", "codex", "other")
	changePart     = tuple(category, optionalSigned)
	snapshot       = tuple(category, optionalSigned, oneOf("apfs.MSUPrepareUpdate", "apfs.TimeMachine", "apfs.other"))
	schema         = fields(map[string]rule{
		"v": oneOf("system.pulse.v1"), "host": identifier, "run": identifier,
		"epoch": positive, "seq": positive, "ts": natural,
		"staleAfterSec": func(v any) bool { return v == uint64(15) },
		"phase":         nullable(oneOf("pressure", "sprint", "idle", "normal")),
		"cpuPct":        nullable(func(v any) bool { return natural(v) && v.(uint64) <= 100 }),
		"indexDrops":    natural,
		"mem": fields(map[string]rule{
			"pressure": nullable(oneOf("normal", "warning", "critical")),
			"usedMiB":  optionalCount, "totalMiB": optionalCount,
		}),
		"disk": fields(map[string]rule{
			"vol": nullable(oneOf("home")), "freeMiB": optionalCount, "totalMiB": optionalCount,
			"reclaimMiB": optionalCount, "reclaimAgeSec": optionalCount, "reclaimDirty": boolean,
			"change": fields(map[string]rule{
				"age": optionalCount, "span": optionalCount, "lossMiB": optionalSigned, "restMiB": optionalSigned,
				"by": list(6, func(v any) bool { return changePart(v) || snapshot(v) }),
			}),
			"retention": list(0, tuple(oneOf("t3db", "claude", "codex"), optionalSigned, oneOf("ok", "warn", "unknown"))),
		}),
		"work": fields(map[string]rule{
			"age": optionalCount, "unknown": natural,
			"builds": counts("clang", "swift", "xcodebuild", "rustc", "ninja", "make"),
			"agents": counts("claude", "codex", "gemini"),
		}),
		"tcp": fields(map[string]rule{
			"age": optionalCount, "more": natural,
			"listen": list(4, tuple(func(v any) bool { return positive(v) && v.(uint64) <= 65535 }, oneOf("vite", "next", "node", "python", "ruby", "postgres", "redis", "http", "https", "other", "unknown"))),
		}),
		"t3": service, "relay": service,
	})
)

type signal struct {
	phase, pressure, quota string
	retentionWarn          bool
}
type sample struct {
	signal
	epoch, seq, reclaim, reclaimAge uint64
	ts                              int64
	run, cpu, free                  string
}

func label(v any) string {
	if v == nil {
		return "unknown"
	}
	return v.(string)
}
func measurement(v any, unit string) string {
	if v == nil {
		return "unknown"
	}
	return strconv.FormatUint(v.(uint64), 10) + unit
}

func decode(raw []byte, host string, now int64) (sample, error) {
	// M1 accepts only literal keys and values, before JSON unescaping.
	if len(raw) > limit || bytes.IndexByte(raw, '\\') >= 0 {
		return sample{}, invalid
	}
	d := json.NewDecoder(bytes.NewReader(raw))
	d.UseNumber()
	v, err := value(d, 0)
	if err != nil || !schema(v) {
		return sample{}, invalid
	}
	if _, err = d.Token(); err != io.EOF {
		return sample{}, invalid
	}
	m := v.(object)
	mem, disk := m["mem"].(object), m["disk"].(object)
	if m["host"] != host || now < 0 || m["ts"].(uint64) > uint64(now) {
		return sample{}, invalid
	}
	s := sample{
		signal: signal{phase: label(m["phase"]), pressure: label(mem["pressure"]), quota: "unknown"},
		epoch:  m["epoch"].(uint64), seq: m["seq"].(uint64), ts: int64(m["ts"].(uint64)),
		run: m["run"].(string), cpu: measurement(m["cpuPct"], "%"), free: measurement(disk["freeMiB"], "MiB"),
	}
	for _, r := range disk["retention"].([]any) {
		if r.([]any)[2] == "warn" {
			s.retentionWarn = true
		}
	}
	if disk["reclaimDirty"] == false && disk["reclaimAgeSec"] != nil {
		s.reclaim, _ = disk["reclaimMiB"].(uint64)
		s.reclaimAge = disk["reclaimAgeSec"].(uint64)
	}
	return s, nil
}
