// Package minmacs reads the opt-in, local system.pulse.v1 file. Only a
// projection of the measurements can reach a chat turn.
package minmacs

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"regexp"
	"slices"
	"strings"
)

const limit = 2048

var (
	id      = regexp.MustCompile("^[a-z0-9_-]{2,32}$")
	uuid    = regexp.MustCompile("^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$")
	invalid = errors.New("invalid system pulse")
)

// HostID preserves every bit of a registered host UUID in the wire limit.
func HostID(host string) string {
	if uuid.MatchString(host) {
		return strings.ReplaceAll(host, "-", "")
	}
	return host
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
		return n.Int64()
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

func list(test rule) rule {
	return func(v any) bool {
		a, ok := v.([]any)
		if !ok {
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
func natural(v any) bool       { n, ok := v.(int64); return ok && n >= 0 }
func optionalCount(v any) bool { return v == nil || natural(v) }
func boolean(v any) bool       { _, ok := v.(bool); return ok }

var (
	service    = tuple(oneOf("ok", "stale", "down", "unknown", "offline", "stopped"), optionalCount)
	category   = oneOf("worktree", "cache", "t3db", "snapshot", "claude", "codex", "build", "other", "logs", "trash", "derivedData", "node_modules")
	changePart = tuple(category, natural)
	snapshot   = tuple(oneOf("snapshot"), func(v any) bool { return v == nil }, oneOf("apfs.MSUPrepareUpdate"))
	schema     = fields(map[string]rule{
		"v":    oneOf("system.pulse.v1"),
		"host": identifier, "run": identifier,
		"epoch": natural, "seq": natural, "ts": natural,
		"staleAfterSec": func(v any) bool { return v == int64(15) },
		"phase":         oneOf("idle", "quiet", "normal", "active", "sprint", "cooldown", "sleep", "busy"),
		"cpuPct":        func(v any) bool { return natural(v) && v.(int64) <= 100 },
		"indexDrops":    natural,
		"mem": fields(map[string]rule{
			"pressure": oneOf("normal", "elevated", "warn", "warning", "critical", "unknown"),
			"usedMiB":  natural, "totalMiB": natural,
		}),
		"disk": fields(map[string]rule{
			"vol": oneOf("home"), "freeMiB": natural, "totalMiB": natural,
			"reclaimMiB": optionalCount, "reclaimAgeSec": optionalCount, "reclaimDirty": boolean,
			"change": fields(map[string]rule{
				"age": natural, "span": natural, "lossMiB": natural, "restMiB": natural,
				"by": list(func(v any) bool { return changePart(v) || snapshot(v) }),
			}),
			"retention": list(tuple(category, optionalCount, oneOf("ok", "warn", "critical", "unknown", "over"))),
		}),
		"work": fields(map[string]rule{
			"age": natural, "unknown": natural,
			"builds": counts("swift", "xcode", "go", "node", "rust", "cargo", "gradle", "other"),
			"agents": counts("claude", "codex", "other"),
		}),
		"tcp": fields(map[string]rule{
			"age": natural, "more": natural,
			"listen": list(tuple(func(v any) bool { return natural(v) && v.(int64) > 0 && v.(int64) <= 65535 }, identifier)),
		}),
		"t3": service, "relay": service,
	})
)

type signal struct{ phase, pressure, quota string }
type sample struct {
	signal
	epoch, seq, ts, cpu, free, reclaim, reclaimAge int64
	run                                            string
}

func decode(raw []byte, host string, now int64) (sample, error) {
	if len(raw) > limit {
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
	if m["host"] != host || m["ts"].(int64) > now ||
		mem["usedMiB"].(int64) > mem["totalMiB"].(int64) ||
		disk["freeMiB"].(int64) > disk["totalMiB"].(int64) {
		return sample{}, invalid
	}
	s := sample{
		signal: signal{m["phase"].(string), mem["pressure"].(string), "ok"},
		epoch:  m["epoch"].(int64), seq: m["seq"].(int64), ts: m["ts"].(int64),
		run: m["run"].(string), cpu: m["cpuPct"].(int64), free: disk["freeMiB"].(int64),
	}
	for _, r := range disk["retention"].([]any) {
		switch r.([]any)[2] {
		case "critical", "over":
			s.quota = "critical"
		case "warn":
			if s.quota != "critical" {
				s.quota = "warn"
			}
		case "unknown":
			if s.quota == "ok" {
				s.quota = "unknown"
			}
		}
	}
	if disk["reclaimDirty"] == false && disk["reclaimAgeSec"] != nil {
		s.reclaim, _ = disk["reclaimMiB"].(int64)
		s.reclaimAge = disk["reclaimAgeSec"].(int64)
	}
	return s, nil
}
