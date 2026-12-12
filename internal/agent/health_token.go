package agent

import (
	"fmt"
	"io"
	"net/http"
	"os"
	"strings"
	"sync"
	"time"
)

// HealthToken is the bearer the agent sends to the instance's two health
// routes (GET /v1/instance/request-stats and GET /v1/instance/site-deploy),
// shared by both probes so they agree on one answer.
//
// Why it exists (gh-36474): on guerrilla the token file held a revoked token,
// and both probes swallowed the 401 on every beat. The instance logged about
// 780 refusals a day for weeks, and the agent's own journal said nothing. So:
//
//   - A 401 or 403 re-reads the file first. A token that changed under the
//     agent (a re-mint writes the file, then revokes the old row) is picked up
//     with no restart and no warning.
//   - A refusal with the file unchanged is LOUD: one line on stderr naming the
//     status, the route, where the token came from and the command that fixes
//     it, then a reminder every remindEvery while it lasts.
//   - A 401 means the instance does not know the token, so it holds for both
//     routes. A 403 means this route will not take it (a token without the
//     admin bit, or one the operator allowlist does not name, on site-deploy),
//     so it holds for that route only and the other keeps measuring.
//   - A refused token is not sent on the beats that follow. The probes report
//     unmeasured (what a refusal produced anyway) without a request, so the
//     instance stops logging a refusal every beat. Once every remindEvery the
//     refused token is tried again, so a refusal the instance caused itself (a
//     restore, a bad config) clears on its own, and a refusal that holds gives
//     the reminder.
//   - While a token is refused, each beat re-reads the file, so a fresh token
//     is tried on the next beat after it lands.
//   - An empty token sends nothing either: both routes refuse a request with
//     no bearer. The file is re-read each beat until it holds one.
//
// A literal --health-token has no file to re-read: only the hourly retry or a
// restart with a new token ends a refusal.
//
// The token itself is never printed, only where it came from.
type HealthToken struct {
	path string // "" for a literal --health-token

	logf        func(format string, args ...any)
	now         func() time.Time
	remindEvery time.Duration

	mu         sync.Mutex
	cur        string
	refused    map[string]*healthRefusal // by route; allHealthRoutes for a 401
	recovering bool                      // a new token replaced a refused one and has not yet been accepted
}

// healthRefusal is one refusal of the current token.
type healthRefusal struct {
	status  int
	route   string // the route that answered it
	at      time.Time
	triedAt time.Time // the last request that carried the refused token
}

// allHealthRoutes keys a 401: the instance does not know the token at all.
const allHealthRoutes = "*"

// healthTokenRemindEvery is how often a still-refused token is tried again and,
// if refused again, reported again.
const healthTokenRemindEvery = time.Hour

// healthTokenMaxBytes bounds a re-read: a token is a few dozen bytes.
const healthTokenMaxBytes = 4096

// healthTokenFix is the command that mints a fresh health token on the box.
const healthTokenFix = "sudo /opt/barkpark/api/start.sh agent-health-token"

// NewHealthToken returns the agent's health bearer. token is the value
// resolved at start ("" when none). path is the file to re-read, or "" when
// the token came from a literal --health-token. logf receives the loud lines;
// nil writes them to stderr.
func NewHealthToken(token, path string, logf func(format string, args ...any)) *HealthToken {
	if logf == nil {
		logf = func(format string, args ...any) { fmt.Fprintf(os.Stderr, format+"\n", args...) }
	}
	return &HealthToken{
		path:        strings.TrimSpace(path),
		cur:         strings.TrimSpace(token),
		logf:        logf,
		now:         time.Now,
		remindEvery: healthTokenRemindEvery,
		refused:     map[string]*healthRefusal{},
	}
}

// refusalLocked is the refusal that holds the current token off route, or nil.
func (h *HealthToken) refusalLocked(route string) *healthRefusal {
	if r := h.refused[allHealthRoutes]; r != nil {
		return r
	}
	return h.refused[route]
}

// setCurLocked takes a token read from the file. Refusals belong to the token
// they refused, so they go with it.
func (h *HealthToken) setCurLocked(t string) {
	h.cur = t
	if len(h.refused) > 0 {
		h.refused = map[string]*healthRefusal{}
		h.recovering = true
		h.logf("barkpark-agent: health token: %s changed; trying the new token", h.path)
	}
}

// bearer answers the token to send to route now and whether to send a request
// at all. false means: do not call the route this beat, report unmeasured.
func (h *HealthToken) bearer(route string) (string, bool) {
	if h == nil {
		return "", true
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.path != "" && (h.cur == "" || len(h.refused) > 0) {
		if t := readHealthTokenFile(h.path); t != "" && t != h.cur {
			h.setCurLocked(t)
		}
	}
	if h.cur == "" {
		return "", false
	}
	if r := h.refusalLocked(route); r != nil {
		if h.now().Sub(r.triedAt) < h.remindEvery {
			return "", false
		}
		r.triedAt = h.now() // the hourly retry
	}
	return h.cur, true
}

// observe records the status the instance answered on route to a request that
// carried sent. Only 401 and 403 count as a refusal; any other status (a 404
// from an instance without the route, a 5xx) says nothing about the token.
func (h *HealthToken) observe(sent string, status int, route string) {
	if h == nil || sent == "" {
		return
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	if sent != h.cur {
		return // a token already replaced
	}
	switch status {
	case http.StatusOK:
		said := false
		for _, k := range []string{allHealthRoutes, route} {
			if h.refused[k] != nil {
				delete(h.refused, k)
				said = true
			}
		}
		if said || h.recovering {
			h.recovering = false
			h.logf("barkpark-agent: health token accepted again (%s answered 200)", route)
		}
	case http.StatusUnauthorized, http.StatusForbidden:
		if r := h.refusalLocked(route); r != nil {
			// The hourly retry, refused again.
			r.status, r.route = status, route
			h.warnLocked(r, true)
			return
		}
		if h.path != "" {
			if t := readHealthTokenFile(h.path); t != "" && t != sent {
				// Rewritten under us (a re-mint writes the file before it
				// revokes the old row): use the new one, nothing to report.
				h.setCurLocked(t)
				return
			}
		}
		key := route
		if status == http.StatusUnauthorized {
			key = allHealthRoutes
		}
		now := h.now()
		r := &healthRefusal{status: status, route: route, at: now, triedAt: now}
		h.refused[key] = r
		h.recovering = false
		h.warnLocked(r, false)
	}
}

func (h *HealthToken) warnLocked(r *healthRefusal, reminder bool) {
	source, until, fix := "passed as --health-token", "the agent restarts with a new token",
		healthTokenFix+", then point the agent at the file (drop --health-token) or restart it"
	if h.path != "" {
		source, until, fix = "read from "+h.path, h.path+" changes", healthTokenFix
	}
	head := "HEALTH TOKEN REFUSED"
	if reminder {
		head = "HEALTH TOKEN STILL REFUSED since " + r.at.UTC().Format(time.RFC3339)
	}
	unmeasured, where := "site_deploy, req/s, p95 and 5xx stay", "either health route"
	if h.refused[allHealthRoutes] != r {
		where = "GET " + r.route
		switch r.route {
		case requestStatsPath:
			unmeasured = "req/s, p95 and 5xx stay"
		case siteDeployPath:
			unmeasured = "site_deploy stays"
		}
	}
	h.logf("barkpark-agent: %s: the instance answered %d to GET %s with the token %s. "+
		"%s unmeasured. The agent sends that token to %s once an hour, until %s. Fix on the box: %s",
		head, r.status, r.route, source, unmeasured, where, until, fix)
}

// readHealthTokenFile returns the trimmed file contents, or "" when the file is
// absent, unreadable or empty: a half-written file never blanks a good token.
func readHealthTokenFile(path string) string {
	f, err := os.Open(path)
	if err != nil {
		return ""
	}
	defer f.Close()
	b, err := io.ReadAll(io.LimitReader(f, healthTokenMaxBytes))
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(b))
}
