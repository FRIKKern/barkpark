package agent

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

// gh-36474: a revoked health token drew a silent 401 on every beat. These
// tests pin the replacement: one loud line, no further requests with the
// refused token, a pick-up of a re-minted file, and nothing for a status that
// says nothing about the token.
//
// MUTATION TARGETS (each reds a test below):
//   - in bearer(), drop the `return "", false` of the refused branch:
//     TestRefusedTokenIsReportedOnceAndNotSentAgain reds (requests > 1).
//   - in observe(), drop h.warnLocked(r, false): the same test reds (no line).
//   - in observe(), drop the file re-read: TestRemintRaceIsNotReported reds.
//   - in observe(), key a 403 as allHealthRoutes:
//     TestForbiddenOnOneRouteKeepsTheOther reds.
//   - in bearer(), drop the hourly retry (`r.triedAt = h.now()` arm):
//     TestRefusalClearsOnTheHourlyRetry reds.

// healthInstance answers both health routes. It accepts only the token in
// *accept and counts the requests each route received.
type healthInstance struct {
	mu     sync.Mutex
	accept string
	status int // the refusal status; 0 means 401
	hits   map[string]int
}

func newHealthInstance(t *testing.T, accept string) (*healthInstance, string) {
	t.Helper()
	h := &healthInstance{accept: accept, hits: map[string]int{}}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h.mu.Lock()
		defer h.mu.Unlock()
		h.hits[r.URL.Path]++
		if r.Header.Get("Authorization") != "Bearer "+h.accept {
			st := h.status
			if st == 0 {
				st = http.StatusUnauthorized
			}
			w.WriteHeader(st)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case requestStatsPath:
			_, _ = w.Write([]byte(`{"req_per_s":2.5,"p95_ms":40,"err_5xx_per_s":0,"window_s":60}`))
		case siteDeployPath:
			_, _ = w.Write([]byte(`{"configured":true,"runner_alive":true}`))
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	t.Cleanup(srv.Close)
	return h, srv.URL
}

func (h *healthInstance) total() int {
	h.mu.Lock()
	defer h.mu.Unlock()
	n := 0
	for _, v := range h.hits {
		n += v
	}
	return n
}

func (h *healthInstance) hit(path string) int {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.hits[path]
}

// logSink collects the loud lines.
type logSink struct {
	mu    sync.Mutex
	lines []string
}

func (l *logSink) logf(format string, args ...any) {
	l.mu.Lock()
	l.lines = append(l.lines, fmt.Sprintf(format, args...))
	l.mu.Unlock()
}

func (l *logSink) all() []string {
	l.mu.Lock()
	defer l.mu.Unlock()
	return append([]string(nil), l.lines...)
}

func (l *logSink) count(sub string) int {
	n := 0
	for _, s := range l.all() {
		if strings.Contains(s, sub) {
			n++
		}
	}
	return n
}

type fakeClock struct{ t time.Time }

func (c *fakeClock) now() time.Time { return c.t }

func writeToken(t *testing.T, path, tok string) {
	t.Helper()
	if err := os.WriteFile(path, []byte(tok+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
}

// beat runs the two health probes the way gatherReport does, in its order.
func beat(base string, tok *HealthToken) Report {
	return gatherReport(ReportConfig{
		ReqStatsProbe:   NewReqStatsProbeFor(base, tok, nil),
		SiteDeployProbe: NewSiteDeployProbeFor(base, tok, nil),
	})
}

func TestRefusedTokenIsReportedOnceAndNotSentAgain(t *testing.T) {
	dir := t.TempDir()
	file := filepath.Join(dir, "agent.health.token")
	writeToken(t, file, "synthetic-revoked")
	inst, base := newHealthInstance(t, "synthetic-live")
	logs := &logSink{}
	clock := &fakeClock{t: time.Date(2026, 12, 12, 0, 0, 0, 0, time.UTC)}
	tok := NewHealthToken("synthetic-revoked", file, logs.logf)
	tok.now = clock.now

	r := beat(base, tok)
	if r.ReqPerS != -1 || r.SiteDeploy != nil {
		t.Fatalf("refused beat must stay unmeasured: req_per_s=%v site_deploy=%v", r.ReqPerS, r.SiteDeploy)
	}
	if got := inst.total(); got != 1 {
		t.Fatalf("first beat sent %d health requests, want 1 (the refusal stops the second probe)", got)
	}
	if n := logs.count("HEALTH TOKEN REFUSED"); n != 1 {
		t.Fatalf("want exactly one loud line, got %d: %q", n, logs.all())
	}
	line := logs.all()[0]
	for _, want := range []string{"401", requestStatsPath, "read from " + file, healthTokenFix} {
		if !strings.Contains(line, want) {
			t.Errorf("loud line misses %q: %s", want, line)
		}
	}

	// An hour of beats: no request, no new line.
	for i := 0; i < 59; i++ {
		clock.t = clock.t.Add(time.Minute)
		beat(base, tok)
	}
	if got := inst.total(); got != 1 {
		t.Fatalf("a refused token was sent again: %d health requests over an hour, want 1", got)
	}
	if n := len(logs.all()); n != 1 {
		t.Fatalf("want no reminder inside the hour, got %d lines: %q", n, logs.all())
	}

	// After an hour: one retry, refused again, so one reminder.
	clock.t = clock.t.Add(time.Minute)
	beat(base, tok)
	if n := logs.count("HEALTH TOKEN STILL REFUSED since 2026-12-12T00:00:00Z"); n != 1 {
		t.Fatalf("want one reminder after an hour, got lines %q", logs.all())
	}
	if got := inst.total(); got != 2 {
		t.Fatalf("the hourly retry must send exactly one request: %d in all, want 2", got)
	}

	for _, l := range logs.all() {
		if strings.Contains(l, "synthetic-revoked") || strings.Contains(l, "synthetic-live") {
			t.Fatalf("a log line carries a token value: %s", l)
		}
	}
}

func TestReMintedFileIsPickedUpOnTheNextBeat(t *testing.T) {
	dir := t.TempDir()
	file := filepath.Join(dir, "agent.health.token")
	writeToken(t, file, "synthetic-revoked")
	inst, base := newHealthInstance(t, "synthetic-live")
	logs := &logSink{}
	tok := NewHealthToken("synthetic-revoked", file, logs.logf)

	beat(base, tok)
	beat(base, tok)
	if got := inst.total(); got != 1 {
		t.Fatalf("before the re-mint: %d requests, want 1", got)
	}

	writeToken(t, file, "synthetic-live") // what start.sh agent-health-token does
	r := beat(base, tok)
	if r.ReqPerS != 2.5 || r.SiteDeploy == nil || r.SiteDeploy.Configured == nil || !*r.SiteDeploy.Configured {
		t.Fatalf("re-minted token must measure both: req_per_s=%v site_deploy=%+v", r.ReqPerS, r.SiteDeploy)
	}
	if logs.count("changed; trying the new token") != 1 || logs.count("accepted again") != 1 {
		t.Fatalf("want the change and the recovery said once each, got %q", logs.all())
	}
	beat(base, tok)
	if logs.count("accepted again") != 1 {
		t.Fatalf("recovery must be said once, got %q", logs.all())
	}
}

// A re-mint writes the file, then revokes the old row. A beat that lands in
// between gets a 401 for the old token while the file already holds the new
// one: no loud line, and the very next probe uses the new token.
func TestRemintRaceIsNotReported(t *testing.T) {
	dir := t.TempDir()
	file := filepath.Join(dir, "agent.health.token")
	writeToken(t, file, "synthetic-live")
	inst, base := newHealthInstance(t, "synthetic-live")
	logs := &logSink{}
	tok := NewHealthToken("synthetic-old", file, logs.logf)

	r := beat(base, tok)
	if n := len(logs.all()); n != 0 {
		t.Fatalf("a rewritten file is not a refusal; got %q", logs.all())
	}
	if r.SiteDeploy == nil {
		t.Fatal("site-deploy in the same beat must use the re-read token")
	}
	if got := inst.hit(siteDeployPath); got != 1 {
		t.Fatalf("site-deploy requests = %d, want 1", got)
	}
}

func TestLiteralTokenRefusalIsNotResent(t *testing.T) {
	inst, base := newHealthInstance(t, "synthetic-live")
	logs := &logSink{}
	tok := NewHealthToken("synthetic-revoked", "", logs.logf)
	for i := 0; i < 5; i++ {
		beat(base, tok)
	}
	if got := inst.total(); got != 1 {
		t.Fatalf("literal refused token sent %d times, want 1", got)
	}
	if n := logs.count("passed as --health-token"); n != 1 {
		t.Fatalf("the loud line must name the literal flag, got %q", logs.all())
	}
	if !strings.Contains(logs.all()[0], "restart") {
		t.Fatalf("the literal-flag line must say a restart is needed: %s", logs.all()[0])
	}
}

func TestForbiddenCountsAsRefusal(t *testing.T) {
	inst, base := newHealthInstance(t, "synthetic-live")
	inst.status = http.StatusForbidden
	logs := &logSink{}
	tok := NewHealthToken("synthetic-other", "", logs.logf)
	beat(base, tok)
	beat(base, tok)
	// A 403 holds for the route that answered it, so each route draws one.
	if got := inst.total(); got != 2 {
		t.Fatalf("403 must stop the token on each route that refused it: %d requests, want 2", got)
	}
	if n := logs.count("answered 403"); n != 2 {
		t.Fatalf("want one line naming 403 per route, got %q", logs.all())
	}
}

// A 403 from site-deploy alone (an admin token the operator allowlist does not
// name: request-stats takes it, site-deploy does not) must not blind
// request-stats.
func TestForbiddenOnOneRouteKeepsTheOther(t *testing.T) {
	hits := map[string]int{}
	var mu sync.Mutex
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		hits[r.URL.Path]++
		mu.Unlock()
		if r.URL.Path == siteDeployPath {
			w.WriteHeader(http.StatusForbidden)
			return
		}
		_, _ = w.Write([]byte(`{"req_per_s":2.5,"p95_ms":40,"err_5xx_per_s":0,"window_s":60}`))
	}))
	defer srv.Close()
	logs := &logSink{}
	tok := NewHealthToken("synthetic-admin", "", logs.logf)
	for i := 0; i < 3; i++ {
		if r := beat(srv.URL, tok); r.ReqPerS != 2.5 {
			t.Fatalf("beat %d: request-stats must keep measuring, req_per_s=%v", i, r.ReqPerS)
		}
	}
	mu.Lock()
	defer mu.Unlock()
	if hits[siteDeployPath] != 1 || hits[requestStatsPath] != 3 {
		t.Fatalf("hits = %v, want site-deploy 1 and request-stats 3", hits)
	}
	if n := logs.count("answered 403 to GET " + siteDeployPath); n != 1 {
		t.Fatalf("want one line naming site-deploy, got %q", logs.all())
	}
	if n := logs.count("site_deploy stays unmeasured"); n != 1 {
		t.Fatalf("the line must name only what is unmeasured, got %q", logs.all())
	}
}

// A refusal the instance caused (it accepts the same token again, the file
// unchanged) clears on the hourly retry, with no restart.
func TestRefusalClearsOnTheHourlyRetry(t *testing.T) {
	dir := t.TempDir()
	file := filepath.Join(dir, "agent.health.token")
	writeToken(t, file, "synthetic-live")
	inst, base := newHealthInstance(t, "synthetic-other")
	logs := &logSink{}
	clock := &fakeClock{t: time.Date(2026, 12, 12, 0, 0, 0, 0, time.UTC)}
	tok := NewHealthToken("synthetic-live", file, logs.logf)
	tok.now = clock.now

	beat(base, tok)
	if logs.count("HEALTH TOKEN REFUSED") != 1 {
		t.Fatalf("want the refusal said, got %q", logs.all())
	}
	inst.mu.Lock()
	inst.accept = "synthetic-live" // the instance is fixed; the file is not touched
	inst.mu.Unlock()
	clock.t = clock.t.Add(30 * time.Minute)
	if r := beat(base, tok); r.ReqPerS != -1 {
		t.Fatal("inside the hour the refused token must not be sent")
	}
	clock.t = clock.t.Add(30 * time.Minute)
	r := beat(base, tok)
	if r.ReqPerS != 2.5 || r.SiteDeploy == nil {
		t.Fatalf("the hourly retry must clear the refusal for both routes: %+v", r)
	}
	if logs.count("accepted again") != 1 {
		t.Fatalf("want the recovery said once, got %q", logs.all())
	}
	if got := inst.total(); got != 3 {
		t.Fatalf("requests = %d, want 3 (refusal, retry, site-deploy)", got)
	}
}

// A 404 (an instance without the route) or a 5xx says nothing about the
// token: keep sending, say nothing.
func TestOtherStatusesAreNotRefusals(t *testing.T) {
	for _, st := range []int{http.StatusNotFound, http.StatusInternalServerError} {
		n := 0
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			n++
			w.WriteHeader(st)
		}))
		logs := &logSink{}
		tok := NewHealthToken("synthetic-live", "", logs.logf)
		for i := 0; i < 3; i++ {
			beat(srv.URL, tok)
		}
		srv.Close()
		if n != 6 {
			t.Errorf("status %d: %d requests over 3 beats, want 6", st, n)
		}
		if len(logs.all()) != 0 {
			t.Errorf("status %d is not a refusal; got %q", st, logs.all())
		}
	}
}

// No token: both routes refuse a request without a bearer, so none is sent.
// The file is re-read each beat, and a token that appears is used.
func TestAbsentTokenSendsNothingUntilTheFileAppears(t *testing.T) {
	dir := t.TempDir()
	file := filepath.Join(dir, "agent.health.token")
	inst, base := newHealthInstance(t, "synthetic-live")
	logs := &logSink{}
	tok := NewHealthToken("", file, logs.logf)

	for i := 0; i < 3; i++ {
		if r := beat(base, tok); r.ReqPerS != -1 || r.SiteDeploy != nil {
			t.Fatalf("no token must stay unmeasured: %+v", r)
		}
	}
	if got := inst.total(); got != 0 {
		t.Fatalf("no token: %d requests, want 0", got)
	}

	writeToken(t, file, "synthetic-live")
	if r := beat(base, tok); r.SiteDeploy == nil || r.ReqPerS != 2.5 {
		t.Fatalf("a token that appears must be used: %+v", r)
	}
	if got := inst.total(); got != 2 {
		t.Fatalf("after the file appears: %d requests, want 2", got)
	}
	if len(logs.all()) != 0 {
		t.Fatalf("no refusal happened; got %q", logs.all())
	}
}

// The exported fixed-token constructors keep their old behaviour: a 401 is
// fail-soft and the next call sends again.
func TestFixedTokenProbesKeepSending(t *testing.T) {
	inst, base := newHealthInstance(t, "synthetic-live")
	sd := NewSiteDeployProbe(base, "synthetic-revoked", nil)
	for i := 0; i < 3; i++ {
		if _, err := sd(); err == nil {
			t.Fatal("401 must be an error")
		}
	}
	if got := inst.total(); got != 3 {
		t.Fatalf("fixed-token probe: %d requests, want 3", got)
	}
}
