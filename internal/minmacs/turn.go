package minmacs

import (
	"fmt"
	"strings"
	"time"
)

// Budget is shared by the prompt, system_pulse() and inspect for one turn.
type Budget struct{ used int }

func (b *Budget) take(line string) string {
	if len(line) > 120 || b.used+len(line) > 256 {
		return ""
	}
	for i := 0; i < len(line); i++ {
		if line[i] < 32 || line[i] > 126 {
			return ""
		}
	}
	b.used += len(line)
	return line
}

type alert struct {
	until   time.Time
	blocked bool
	normal  int
}

func (a *alert) observe(normal, gap bool) {
	if gap || !normal {
		a.normal = 0
	}
	if normal {
		a.normal++
		if a.normal >= 2 {
			a.blocked = false
		}
	}
}

func (a *alert) allow(now time.Time) bool {
	if a.blocked || now.Before(a.until) {
		return false
	}
	a.blocked = true
	a.until = now.Add(24 * time.Hour)
	return true
}

// Decline records a user's explicit refusal for the indicated advice type.
func (r *Reader) Decline(kind string) {
	if r.now == nil {
		return
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	var a *alert
	switch kind {
	case "pressure":
		a = &r.pressure
	case "quota":
		a = &r.quota
	default:
		return
	}
	*a = alert{blocked: true, until: r.now().Add(7 * 24 * time.Hour)}
}

func (r *Reader) status(now time.Time) (string, int64) {
	if !r.live {
		return "unavailable", 0
	}
	r.advance(now)
	age := int64(r.age / time.Second)
	switch {
	case age > 60:
		return "unavailable", age
	case age > 15:
		return "stale", age
	default:
		return "fresh", age
	}
}

func (s sample) line() string {
	line := fmt.Sprintf("MinMacs phase=%s pressure=%s quota=%s cpu=%s free=%s", s.phase, s.pressure, s.quota, s.cpu, s.free)
	if s.retentionWarn {
		line += " retention=warn"
	}
	return line
}

// Prompt emits only the first fresh reading for a session or a confirmed
// transition. A repeated turn cannot confirm a transition.
func (r *Reader) Prompt(session string, b *Budget) string {
	return r.prompt(session, b, true)
}

const sessionLimit = 1024

// The ring bounds both the lookup table and eviction work per turn.
func (r *Reader) remember(session string, current signal) {
	if _, seen := r.sessions[session]; !seen {
		if len(r.order) < sessionLimit {
			r.order = append(r.order, session)
		} else {
			delete(r.sessions, r.order[r.next])
			r.order[r.next] = session
			r.next = (r.next + 1) % sessionLimit
		}
	}
	r.sessions[session] = current
}

func (r *Reader) prompt(session string, b *Budget, relevant bool) string {
	if r.now == nil || session == "" {
		return ""
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	now := r.now()
	state, age := r.status(now)
	if state != "fresh" {
		return ""
	}
	s := r.last
	if !relevant && s.phase != "pressure" && s.quota != "warn" && s.quota != "critical" {
		return ""
	}
	prev, seen := r.sessions[session]
	if seen && (prev == s.signal || !r.confirmed) {
		return ""
	}
	line := s.line()
	// Only a recent, clean estimate may support advice. Never offer an action.
	if r.confirmed && s.reclaim >= 5*1024 && s.reclaimAge <= uint64(300-age) {
		var a *alert
		kind := ""
		switch {
		case s.phase == "pressure":
			a = &r.pressure
			kind = "pressure"
		case s.quota == "warn" || s.quota == "critical":
			a = &r.quota
			kind = "quota"
		}
		if a != nil {
			advice := line + " review " + kind + " in MinMacs"
			if len(advice) <= 120 && b.used+len(advice) <= 256 && a.allow(now) {
				line = advice
			}
		}
	}
	line = b.take(line)
	if line != "" {
		r.remember(session, s.signal)
	}
	return line
}

// SystemPulse is the explicit read-only system_pulse() response.
func (r *Reader) SystemPulse(b *Budget) string { return r.response(b, false) }

// Inspect exposes only aggregate numbers, never process or file details.
func (r *Reader) Inspect(b *Budget) string { return r.response(b, true) }
func (r *Reader) response(b *Budget, inspect bool) string {
	if r.now == nil {
		return b.take("unsupported")
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	state, age := r.status(r.now())
	switch state {
	case "unavailable":
		return b.take("Sensor utilgjengelig")
	case "stale":
		return b.take(fmt.Sprintf("stale age=%ds", age))
	}
	if inspect {
		return b.take(fmt.Sprintf("cpu=%s free=%s age=%ds", r.last.cpu, r.last.free, age))
	}
	line := fmt.Sprintf("%s age=%ds", r.last.line(), age)
	if len(line) > 120 {
		line = fmt.Sprintf("MinMacs phase=%s pressure=%s quota=%s age=%ds", r.last.phase, r.last.pressure, r.last.quota, age)
	}
	return b.take(line)
}

// ForTurn handles only exact, read-only requests and opt-outs. A chat
// message can never choose the file or supply the enrolled host identity.
func (r *Reader) ForTurn(session, request string) string {
	var budget Budget
	switch request {
	case "system_pulse()":
		return r.SystemPulse(&budget)
	case "system_pulse(inspect)":
		return r.Inspect(&budget)
	case "system_pulse(decline pressure)":
		r.Decline("pressure")
		return ""
	case "system_pulse(decline quota)":
		r.Decline("quota")
		return ""
	}
	text := strings.ToLower(request)
	for _, term := range []string{"minmacs", "cpu", "memory", "disk", "storage", "build", "compile", "performance", "quota", "pressure", "agent", "slow", "minne", "lagring", "bygg", "treg", "kvote"} {
		if strings.Contains(text, term) {
			return r.prompt(session, &budget, true)
		}
	}
	return r.prompt(session, &budget, false)
}
