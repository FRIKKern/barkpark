package agent

import (
	"fmt"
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
//   - A refused token is NOT sent again. The probes report unmeasured (what a
//     refusal produced anyway) without a request, so the instance stops
//     logging a refusal every beat. Each beat re-reads the file, so a fresh
//     token is tried on the next beat after it lands.
//   - An empty token sends nothing either: both routes refuse a request with
//     no bearer. The file is re-read each beat until it holds one.
//
// A literal --health-token has no file to re-read: a refusal holds until the
// agent restarts with a new token.
//
// The token itself is never printed, only where it came from.
type HealthToken struct {
	path string // "" for a literal --health-token

	logf        func(format string, args ...any)
	now         func() time.Time
	remindEvery time.Duration

	mu         sync.Mutex
	cur        string
	refused    string // the token the instance refused; "" when none is refused
	refStatus  int
	refRoute   string
	refusedAt  time.Time
	warnedAt   time.Time
	recovering bool // a new token replaced a refused one and has not yet been accepted
}

// healthTokenRemindEvery is how often a still-refused token is reported again.
const healthTokenRemindEvery = time.Hour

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
	}
}

// bearer answers the token to send now and whether to send a request at all.
// false means: do not call the route this beat, report unmeasured.
func (h *HealthToken) bearer() (string, bool) {
	if h == nil {
		return "", true
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.path != "" && (h.cur == "" || h.refused != "") {
		if t := readHealthTokenFile(h.path); t != "" && t != h.cur {
			h.cur = t
			if h.refused != "" {
				h.logf("barkpark-agent: health token: %s changed; trying the new token", h.path)
				h.refused = ""
				h.recovering = true
			}
		}
	}
	if h.cur == "" {
		return "", false
	}
	if h.refused != "" && h.refused == h.cur {
		if h.now().Sub(h.warnedAt) >= h.remindEvery {
			h.warnLocked(true)
		}
		return "", false
	}
	return h.cur, true
}

// observe records the status the instance answered to a request that carried
// sent. Only 401 and 403 count as a refusal; any other status (a 404 from an
// instance without the route, a 5xx) says nothing about the token.
func (h *HealthToken) observe(sent string, status int, route string) {
	if h == nil || sent == "" {
		return
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	switch {
	case status == http.StatusOK:
		if h.recovering && sent == h.cur {
			h.recovering = false
			h.logf("barkpark-agent: health token accepted again (%s answered 200)", route)
		}
	case status == http.StatusUnauthorized || status == http.StatusForbidden:
		if sent != h.cur || h.refused == sent {
			return // a token already replaced, or a refusal already reported
		}
		if h.path != "" {
			if t := readHealthTokenFile(h.path); t != "" && t != sent {
				// Rewritten under us (a re-mint writes the file before it
				// revokes the old row): use the new one, nothing to report.
				h.cur = t
				return
			}
		}
		h.refused, h.refStatus, h.refRoute = sent, status, route
		h.refusedAt = h.now()
		h.recovering = false
		h.warnLocked(false)
	}
}

func (h *HealthToken) warnLocked(reminder bool) {
	h.warnedAt = h.now()
	source, until, fix := "passed as --health-token", "the agent restarts with a new token",
		healthTokenFix+", then point the agent at the file (drop --health-token) or restart it"
	if h.path != "" {
		source, until, fix = "read from "+h.path, h.path+" changes", healthTokenFix
	}
	head := "HEALTH TOKEN REFUSED"
	if reminder {
		head = "HEALTH TOKEN STILL REFUSED since " + h.refusedAt.UTC().Format(time.RFC3339)
	}
	h.logf("barkpark-agent: %s: the instance answered %d to GET %s with the token %s. "+
		"site_deploy, req/s, p95 and 5xx stay unmeasured, and the agent sends no health request until %s. Fix on the box: %s",
		head, h.refStatus, h.refRoute, source, until, fix)
}

// readHealthTokenFile returns the trimmed file contents, or "" when the file is
// absent, unreadable or empty: a half-written file never blanks a good token.
func readHealthTokenFile(path string) string {
	b, err := os.ReadFile(path)
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(b))
}
