package provisioner

// support_test.go proves the provision_support chain (MVP-0, PDF-D83/D84/D88/
// D89) against httptest FAKES — a fake control plane (claim/step/console/
// succeed/fail), a fake parent main (mutate/mint/export/roster), and a
// recording SupportRunner. No live Hetzner, no SSH, no real cloud anywhere.
//
// The custody test is the high-flip-risk assert (PDF-D83 brief): the parent
// main's admin token must appear in NO step report, NO console line, NO
// succeed/fail body, and NO on-box script — proven by grep over EVERYTHING the
// fakes captured.

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"reflect"
	"regexp"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/FRIKKern/barkpark/internal/cli/cloud"
	"github.com/FRIKKern/barkpark/internal/cli/setup"
	"github.com/FRIKKern/barkpark/internal/firstpublish/publishtest"
)

// supportFakeRunner is the recording cloud.SupportRunner: every step script,
// feed script, and output script is captured for the custody grep.
type supportFakeRunner struct {
	mu      sync.Mutex
	steps   []cloud.CaddyStep
	feeds   []string // RunFeed scripts
	outputs []string // RunOutput scripts
	// capacityJSON is what the capacity-measure script returns.
	capacityJSON string
	// runErr, when set, fails every Run call (drives the configure-adjacent
	// failure paths from the caller's side when needed).
	runErr error
}

func (r *supportFakeRunner) Run(_ context.Context, s cloud.CaddyStep) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.steps = append(r.steps, s)
	return r.runErr
}

func (r *supportFakeRunner) RunOutput(_ context.Context, script string) (string, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.outputs = append(r.outputs, script)
	if script == supportCapacityMeasureScript {
		return r.capacityJSON, nil
	}
	return "ok", nil
}

func (r *supportFakeRunner) RunFeed(_ context.Context, _ string, script string, stdin io.Reader) (string, error) {
	io.Copy(io.Discard, stdin) // drain like the real SSH pipe
	r.mu.Lock()
	defer r.mu.Unlock()
	r.feeds = append(r.feeds, script)
	return "", nil
}

func (r *supportFakeRunner) WaitReady(context.Context, time.Duration) error { return nil }

// allScripts returns every script text the runner saw (custody grep surface).
func (r *supportFakeRunner) allScripts() []string {
	r.mu.Lock()
	defer r.mu.Unlock()
	var out []string
	for _, s := range r.steps {
		out = append(out, strings.Join(s.Argv, " "))
		out = append(out, s.Title, s.Cmd)
	}
	out = append(out, r.feeds...)
	out = append(out, r.outputs...)
	return out
}

var _ cloud.SupportRunner = (*supportFakeRunner)(nil)

// supportFakeCaddy records the secure step's Caddy invocations (name|zone|port)
// and hands back one inert step so the runner log proves the TLS leg ran.
type supportFakeCaddy struct {
	mu    sync.Mutex
	calls []string
}

func (c *supportFakeCaddy) Steps(name, zone string, appPort int) []cloud.CaddyStep {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.calls = append(c.calls, fmt.Sprintf("%s|%s|%d", name, zone, appPort))
	return []cloud.CaddyStep{{Title: "fake caddy/TLS step for " + name + "." + zone}}
}

var _ cloud.CaddyStepper = (*supportFakeCaddy)(nil)

// supportHarness stands up the fake CP + fake parent main and records
// EVERYTHING for ordering + custody asserts.
type supportHarness struct {
	mu sync.Mutex

	cp    *httptest.Server
	main  *httptest.Server
	store *publishtest.Store // the main's documents, under the publish review rule

	claims     int
	claimJSON  func() string // built lazily so it can reference main.URL
	stepBodies []string      // raw step-report bodies, in order
	steps      []string      // "step/status" in order
	console    []string      // console lines
	succeeds   []string      // succeed bodies
	fails      []string      // fail bodies
	events     []string      // cross-server ordered event log (roster/succeed/fail)

	rosterLive   bool // true → roster returns the live row
	rosterCalls  int
	mintToken    string
	mintTokenID  string // "" → the mint response carries NO token_id key
	parentToken  string
	exportedTars int

	// The public-identity seams (full-public-identity slice): the secure step's
	// DNS zone + Caddy recorder, and the configure step's public health gate.
	dns          *supportRecordingDNS
	caddy        *supportFakeCaddy
	healthProbes []string // "ip|target|token" per gate probe (ip = the pin)
	healthOK     bool     // false → the gate never passes (deadline path)

	// failEchoLeg, when set to "mutate" or "mint", makes that parent-main leg
	// answer 500 with a body that ECHOES the parent token plus echoSecret (an
	// unregistered secret-like string) — the header-echoing error page the
	// custody fixes defend against.
	failEchoLeg string
	echoSecret  string
}

func newSupportHarness(t *testing.T) *supportHarness {
	t.Helper()
	h := &supportHarness{
		store:       publishtest.New(),
		rosterLive:  true,
		mintToken:   "sup-ledger-tok-abc123",
		mintTokenID: "tid-1",
		parentToken: "parent-admin-tok-hunter2-XYZ",
		echoSecret:  "would-be-minted-tok-9f8e7d",
		dns:         &supportRecordingDNS{FakeDNS: cloud.NewFakeDNS()},
		caddy:       &supportFakeCaddy{},
		healthOK:    true,
	}

	// echoFail writes the header-echoing 500 body for the failEchoLeg leg.
	echoFail := func(w http.ResponseWriter) {
		w.WriteHeader(http.StatusInternalServerError)
		fmt.Fprintf(w, `{"error":"internal","request_headers":"Authorization: Bearer %s","token":%q}`, h.parentToken, h.echoSecret)
	}

	h.main = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if got := r.Header.Get("Authorization"); got != "Bearer "+h.parentToken {
			t.Errorf("parent main called without the claim's admin bearer: %q on %s", got, r.URL.Path)
			w.WriteHeader(http.StatusUnauthorized)
			return
		}
		switch {
		case r.Method == http.MethodGet && strings.HasPrefix(r.URL.Path, "/v1/data/doc/"):
			h.store.ServeHTTP(w, r)
		case r.Method == http.MethodPost && strings.HasPrefix(r.URL.Path, "/v1/data/mutate/"):
			body, _ := io.ReadAll(r.Body)
			r.Body = io.NopCloser(bytes.NewReader(body))
			if bytes.Contains(body, []byte(`"dryRun":true`)) {
				h.store.ServeHTTP(w, r)
				return
			}
			h.add("mutate")
			if h.failEchoLeg == "mutate" {
				echoFail(w)
				return
			}
			h.store.ServeHTTP(w, r)
		case r.Method == http.MethodPost && r.URL.Path == "/v1/fleet/support-tokens":
			h.add("mint")
			if h.failEchoLeg == "mint" {
				echoFail(w)
				return
			}
			if h.mintTokenID != "" {
				fmt.Fprintf(w, `{"token":%q,"token_id":%q}`, h.mintToken, h.mintTokenID)
			} else {
				fmt.Fprintf(w, `{"token":%q}`, h.mintToken)
			}
		case r.Method == http.MethodGet && strings.HasPrefix(r.URL.Path, "/api/workspaces/"):
			h.add("export")
			h.mu.Lock()
			h.exportedTars++
			h.mu.Unlock()
			w.Header().Set("Content-Type", "application/x-tar")
			fmt.Fprint(w, "FAKE-TAR-BYTES")
		case r.Method == http.MethodGet && r.URL.Path == "/v1/fleet/roster":
			h.add("roster")
			h.mu.Lock()
			h.rosterCalls++
			live := h.rosterLive
			h.mu.Unlock()
			if live {
				fmt.Fprint(w, `{"documents":[{"worker":"helper","status":"idle","capacity":{"size_class":"standard","slots_total":1,"slots_free":1}}]}`)
			} else {
				fmt.Fprint(w, `{"documents":[{"worker":"helper","status":"provisioning"}]}`)
			}
		default:
			t.Errorf("unexpected parent-main call: %s %s", r.Method, r.URL.Path)
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	t.Cleanup(h.main.Close)

	h.claimJSON = func() string {
		return fmt.Sprintf(`{"job":{"id":"job-sup-1","claim_token":"ct-1"},"barkpark":{"id":"bp-1","name":"helper","slug":"helper","region":"nbg1","server_type":"cx23"},"support":{"parent_url":%q,"parent_admin_token":%q,"dataset":"production","workspace":"default","name":"helper"}}`,
			h.main.URL, h.parentToken)
	}

	h.cp = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		switch {
		case r.URL.Path == "/v1/internal/support-jobs/claim":
			h.mu.Lock()
			h.claims++
			first := h.claims == 1
			h.mu.Unlock()
			if first {
				fmt.Fprint(w, h.claimJSON())
			} else {
				w.WriteHeader(http.StatusNoContent)
			}
		case strings.HasSuffix(r.URL.Path, "/step"):
			var m struct{ Step, Status, Detail string }
			json.Unmarshal(body, &m)
			h.mu.Lock()
			h.stepBodies = append(h.stepBodies, string(body))
			h.steps = append(h.steps, m.Step+"/"+m.Status)
			h.mu.Unlock()
			fmt.Fprint(w, `{"ok":true}`)
		case strings.HasSuffix(r.URL.Path, "/console"):
			var m struct{ Line string }
			json.Unmarshal(body, &m)
			h.mu.Lock()
			h.console = append(h.console, m.Line)
			h.mu.Unlock()
			fmt.Fprint(w, `{"ok":true}`)
		case strings.HasSuffix(r.URL.Path, "/succeed"):
			h.add("succeed")
			h.mu.Lock()
			h.succeeds = append(h.succeeds, string(body))
			h.mu.Unlock()
			fmt.Fprint(w, `{"ok":true}`)
		case strings.HasSuffix(r.URL.Path, "/fail"):
			h.add("fail")
			h.mu.Lock()
			h.fails = append(h.fails, string(body))
			h.mu.Unlock()
			fmt.Fprint(w, `{"ok":true}`)
		default:
			t.Errorf("unexpected control-plane call: %s %s", r.Method, r.URL.Path)
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	t.Cleanup(h.cp.Close)
	return h
}

func (h *supportHarness) add(event string) {
	h.mu.Lock()
	h.events = append(h.events, event)
	h.mu.Unlock()
}

// worker builds a Worker + recording seams bound to the harness.
func (h *supportHarness) worker(runner *supportFakeRunner, deleted *[]string) *Worker {
	seams := SupportSeams{
		CreateServer: func(_ context.Context, name string) (cloud.Server, error) {
			return cloud.Server{Name: "support-box-" + name, IP: "203.0.113.9"}, nil
		},
		DeleteServer: func(_ context.Context, serverName string) error {
			h.mu.Lock()
			*deleted = append(*deleted, serverName)
			h.mu.Unlock()
			return nil
		},
		RunnerFor: func(string) cloud.SupportRunner { return runner },
		ConfigureHost: func(_ context.Context, _ cloud.SupportRunner, _ cloud.SupportConfigureOpts) (cloud.Secrets, error) {
			return cloud.Secrets{AdminToken: "bp_admin_boxtoken123"}, nil
		},
		DNS:   h.dns,
		Caddy: h.caddy,
		// HealthFor (not Health): the harness records WHICH IP the gate was
		// pinned to, proving the chain builds the gate from the created box's
		// IP instead of trusting the CP resolver (the 2026-07-26 live failure).
		HealthFor: func(ip string) cloud.HealthChecker {
			return func(_ context.Context, base, token string) (setup.HealthReport, error) {
				h.mu.Lock()
				h.healthProbes = append(h.healthProbes, ip+"|"+base+"|"+token)
				ok := h.healthOK
				h.mu.Unlock()
				return setup.HealthReport{OK: ok}, nil
			}
		},
		HealthPollInterval: 2 * time.Millisecond,
		HealthPollDeadline: 20 * time.Millisecond,
		StepReporter:       (&HTTPStepReporter{ControlURL: h.cp.URL, Token: "wtok"}).Report,
		ConsoleReporter:    (&HTTPConsoleReporter{ControlURL: h.cp.URL, Token: "wtok"}).Report,
		RosterPollInterval: 2 * time.Millisecond,
		RosterPollBudget:   250 * time.Millisecond,
	}
	return &Worker{
		ControlURL:         h.cp.URL,
		Token:              "wtok",
		Interval:           2 * time.Millisecond,
		ReportRetryBackoff: time.Millisecond,
		ProvisionTimeout:   10 * time.Second,
		SupportProvision:   DefaultSupportProvision(seams),
	}
}

// TestRunSupportWith_ClaimsAndDispatchesHappyPath proves the 5th drain loop
// claims from /v1/internal/support-jobs/claim, dispatches the full support
// chain, reports the steps STRICTLY as create→secure→configure→content→
// verify→ready (full public identity: secure stands up DNS + Caddy/TLS off
// the claim's slug label, configure gates on the PUBLIC health poll), and
// succeeds ONLY AFTER the fake roster returned a live row with capacity —
// with the box's minted admin token riding the succeed body (mains' key).
func TestRunSupportWith_ClaimsAndDispatchesHappyPath(t *testing.T) {
	h := newSupportHarness(t)
	runner := &supportFakeRunner{capacityJSON: `{"size_class":"standard"}`}
	var deleted []string
	w := h.worker(runner, &deleted)

	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	done := make(chan struct{})
	go func() {
		defer close(done)
		_ = w.RunSupportWith(ctx, func(claimed bool, err error) {
			if err != nil {
				t.Errorf("support cycle error: %v", err)
			}
			if claimed {
				cancel() // one job drained through the LOOP — stop.
			}
		})
	}()
	<-done

	h.mu.Lock()
	defer h.mu.Unlock()

	if h.claims == 0 {
		t.Fatal("the loop never hit /v1/internal/support-jobs/claim")
	}
	if len(h.succeeds) != 1 {
		t.Fatalf("want exactly one succeed report, got %d (fails: %v)", len(h.succeeds), h.fails)
	}
	if len(h.fails) != 0 {
		t.Fatalf("no fail report expected on the happy path, got: %v", h.fails)
	}

	// The succeed body carries the box IP + echoes the claim fence.
	var sb map[string]any
	if err := json.Unmarshal([]byte(h.succeeds[0]), &sb); err != nil {
		t.Fatalf("succeed body not JSON: %v", err)
	}
	if ip, _ := sb["ip"].(string); ip != "203.0.113.9" {
		t.Fatalf("succeed reported ip %q, want 203.0.113.9", ip)
	}
	if ct, _ := sb["claim_token"].(string); ct != "ct-1" {
		t.Fatalf("succeed did not echo the claim token, got %q", ct)
	}
	// task-5866ec745efcd7f7: the minted ledger token's OPAQUE id rides the
	// succeed body so the CP row's fleet_token_id is set and `bp cloud support
	// remove` can revoke the token. The token VALUE itself must never ride.
	if tid, _ := sb["token_id"].(string); tid != "tid-1" {
		t.Fatalf("succeed must carry the minted token_id, got %q in %s", tid, h.succeeds[0])
	}
	if strings.Contains(h.succeeds[0], h.mintToken) {
		t.Fatal("CUSTODY VIOLATION: the succeed body carried the ledger token VALUE")
	}
	// Full public identity: the box's minted ADMIN token rides the succeed body
	// under mains' `admin_token` key so the CP stores it encrypted and
	// mint_studio_link works on the support.
	if at, _ := sb["admin_token"].(string); at != "bp_admin_boxtoken123" {
		t.Fatalf("succeed must carry the box admin token as admin_token, got %q in %s", at, h.succeeds[0])
	}

	// Steps are reported ONLY as create/secure/configure/content/verify/ready
	// (all CP-legal; `freshen` stays main-only).
	seen := map[string]bool{}
	for _, s := range h.steps {
		name := strings.SplitN(s, "/", 2)[0]
		seen[name] = true
		switch name {
		case "create", "secure", "configure", "content", "verify", "ready":
		default:
			t.Fatalf("off-vocabulary step reported: %q (the CP validate_step would 422)", s)
		}
	}
	for _, want := range []string{"create", "secure", "configure", "content", "verify", "ready"} {
		if !seen[want] {
			t.Fatalf("step %q never reported; got %v", want, h.steps)
		}
	}
	// Strict boundary order: each step's done precedes the next step's started.
	boundary := []string{"create/started", "create/done", "secure/started", "secure/done",
		"configure/started", "configure/done",
		"content/started", "content/done", "verify/started", "verify/done", "ready/started", "ready/done"}
	idx := 0
	for _, s := range h.steps {
		if idx < len(boundary) && s == boundary[idx] {
			idx++
		}
	}
	if idx != len(boundary) {
		t.Fatalf("step boundaries out of order: matched %d of %v in %v", idx, boundary, h.steps)
	}

	// The secure step stood the PUBLIC identity up off the claim's slug label:
	// A record helper.barkpark.cloud → the box IP…
	if vals, _ := h.dns.Resolve(context.Background(), "helper.barkpark.cloud"); len(vals) != 1 || vals[0] != "203.0.113.9" {
		t.Fatalf("secure must upsert helper.barkpark.cloud → 203.0.113.9, resolved %v", vals)
	}
	// …carrying TTL 60 (the zone default — 300s positive / SOA-minimum 3600s
	// negative — let a failed chain poison a retry's name for up to an hour and
	// a repointed name serve the old box for 5 min; 60 bounds both)…
	if ups := h.dns.upserted(); len(ups) != 1 || ups[0].TTL != 60 {
		t.Fatalf("the support A record must be upserted with TTL 60, got upserts %+v", ups)
	}
	// …the Caddy/TLS steps invoked with (label, zone, app port)…
	h.caddy.mu.Lock()
	caddyCalls := append([]string{}, h.caddy.calls...)
	h.caddy.mu.Unlock()
	if len(caddyCalls) != 1 || caddyCalls[0] != "helper|barkpark.cloud|4000" {
		t.Fatalf("caddy steps must be built for helper|barkpark.cloud|4000, got %v", caddyCalls)
	}
	// …and configure gated on the PUBLIC health poll over the fqdn with the
	// box's own minted admin token (never the parent's), PINNED to the created
	// box's IP — the gate must never depend on the CP resolver's view of the
	// fresh/negative-cached name.
	if len(h.healthProbes) == 0 || h.healthProbes[0] != "203.0.113.9|https://helper.barkpark.cloud|bp_admin_boxtoken123" {
		t.Fatalf("the public health gate must be pinned to 203.0.113.9 and probe https://helper.barkpark.cloud with the box admin token, got %v", h.healthProbes)
	}

	// PDF-D89: succeed is reported only AFTER a live roster read.
	lastRoster, succeedAt := -1, -1
	for i, e := range h.events {
		if e == "roster" {
			lastRoster = i
		}
		if e == "succeed" {
			succeedAt = i
		}
	}
	if lastRoster == -1 || succeedAt == -1 || lastRoster > succeedAt {
		t.Fatalf("succeed must follow a roster read: events %v", h.events)
	}
	if h.rosterCalls == 0 {
		t.Fatal("the verify step never polled the roster")
	}
	// The content legs all ran against the parent main.
	for _, want := range []string{"mutate", "mint", "export"} {
		found := false
		for _, e := range h.events {
			if e == want {
				found = true
			}
		}
		if !found {
			t.Fatalf("parent-main leg %q never ran: events %v", want, h.events)
		}
	}
	if len(deleted) != 0 {
		t.Fatalf("no teardown expected on the happy path, deleted: %v", deleted)
	}
}

// TestRunOnceSupport_NoMintTokenID_FailsLoudly proves PDF-D102: a mint that
// SUCCEEDS but returns no token id is a NAMED, FATAL failure of the content
// step — never a green provision. Before this, an empty id flowed silently
// into r.tokenID, succeedSupport omitted the key, the CP's blank-tolerant
// fleet_token_id_opts(nil) stored nothing, and the provision reported GREEN
// over a LIVE, unrevocable ledger token on the parent main — the orphan-token
// window PDF-D68 exists to close (task-b9c0f988cd0019d4, round 5).
//
// This test SUPERSEDES the old tolerance assert (a no-id mint used to yield an
// ip-only succeed body). The CP-side tolerance is still correct for back-compat;
// it was the WORKER's silence that was the defect.
func TestRunOnceSupport_NoMintTokenID_FailsLoudly(t *testing.T) {
	h := newSupportHarness(t)
	h.mintTokenID = "" // the mint envelope has no id to report
	runner := &supportFakeRunner{capacityJSON: `{"size_class":"standard"}`}
	var deleted []string
	w := h.worker(runner, &deleted)

	if _, err := w.RunOnceSupport(context.Background()); err != nil {
		t.Fatalf("RunOnceSupport: %v", err)
	}

	h.mu.Lock()
	defer h.mu.Unlock()
	if len(h.succeeds) != 0 {
		t.Fatalf("a mint with no token id must NEVER succeed, got: %v", h.succeeds)
	}
	if len(h.fails) != 1 {
		t.Fatalf("want exactly one fail report, got %d: %v", len(h.fails), h.fails)
	}
	var fb map[string]any
	if err := json.Unmarshal([]byte(h.fails[0]), &fb); err != nil {
		t.Fatalf("fail body not JSON: %v", err)
	}
	msg, _ := fb["error"].(string)

	// The text must be usable by an operator who has never read the charter:
	// what exists (a live token), why it is dangerous (nothing can revoke it),
	// and WHERE to clean it by hand (the parent main + the mint moment).
	for _, want := range []string{
		"live support token WAS minted",
		"parent main " + h.main.URL,
		"no token id",
		"nothing can revoke it automatically",
		"revoke it BY HAND",
		`worker "helper"`,
	} {
		if !strings.Contains(msg, want) {
			t.Fatalf("fail text missing %q — an operator cannot act on it.\ngot: %s", want, msg)
		}
	}
	// The mint moment must be a real RFC3339 stamp, not a placeholder.
	if !supportRFC3339InTextRe.MatchString(msg) {
		t.Fatalf("fail text carries no RFC3339 mint moment: %s", msg)
	}
	// Custody holds even on this path: the minted token VALUE never rides the
	// fail body or any console line.
	if strings.Contains(msg, h.mintToken) {
		t.Fatal("CUSTODY VIOLATION: the fail body carried the ledger token VALUE")
	}
	for _, line := range h.console {
		if strings.Contains(line, h.mintToken) {
			t.Fatalf("CUSTODY VIOLATION: console line carried the ledger token VALUE: %s", line)
		}
	}
	// failStep tore the billed box down — it cannot revoke the token (it never
	// received the id), but it must not leave a paid box running either.
	if len(deleted) != 1 {
		t.Fatalf("want the half-built box torn down exactly once, deleted: %v", deleted)
	}
	// The failure is attributed to the CONTENT step, where the mint lives.
	var sawContentFailed bool
	for _, s := range h.steps {
		if s == "content/failed" {
			sawContentFailed = true
		}
		if strings.HasPrefix(s, "verify/") || strings.HasPrefix(s, "ready/") {
			t.Fatalf("the chain continued past the lost token id: step %s (all: %v)", s, h.steps)
		}
	}
	if !sawContentFailed {
		t.Fatalf("want a content/failed step report, got: %v", h.steps)
	}
}

// supportRFC3339InTextRe finds an RFC3339 UTC stamp embedded in prose.
var supportRFC3339InTextRe = regexp.MustCompile(`\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z`)

// TestSupportMintToken_BlankTokenIDIsFatal drives contentMintToken directly over
// the mint envelopes that matter, so the guard is pinned at the SEAM and not
// only end to end. A whitespace-only id is the same lost-custody state as an
// absent key: supportParseMint already skips blank strings, so both land here.
func TestSupportMintToken_BlankTokenIDIsFatal(t *testing.T) {
	for _, tc := range []struct {
		name    string
		body    string
		wantErr bool
	}{
		{"top-level token_id (the live shape)", `{"token":"sup-ledger-tok-abc123","token_id":"tid-1"}`, false},
		{"nested wrapper id", `{"support_token":{"token":"sup-ledger-tok-abc123","id":"tid-2"}}`, false},
		{"no id key at all", `{"token":"sup-ledger-tok-abc123"}`, true},
		{"empty id", `{"token":"sup-ledger-tok-abc123","token_id":""}`, true},
		{"whitespace-only id", `{"token":"sup-ledger-tok-abc123","token_id":"   "}`, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			main := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
				fmt.Fprint(w, tc.body)
			}))
			defer main.Close()

			r := &supportRun{
				seams:     SupportSeams{}.withSupportDefaults(),
				name:      "helper",
				parentURL: main.URL,
				console:   newConsoleEmitter(context.Background(), "job-mint", nil),
			}
			err := r.contentMintToken(context.Background())
			if tc.wantErr {
				if err == nil {
					t.Fatalf("want a fatal error for %s, got nil (tokenID=%q)", tc.name, r.tokenID)
				}
				if r.tokenID != "" || r.ledgerToken != "" {
					t.Fatalf("a fatal mint must leave the run's custody fields unset, got id=%q token set=%v", r.tokenID, r.ledgerToken != "")
				}
				return
			}
			if err != nil {
				t.Fatalf("the green mint shape must still succeed, got: %v", err)
			}
			if strings.TrimSpace(r.tokenID) == "" {
				t.Fatalf("green mint left tokenID empty for %s", tc.name)
			}
			if r.ledgerToken != "sup-ledger-tok-abc123" {
				t.Fatalf("green mint did not carry the token value, got %q", r.ledgerToken)
			}
		})
	}
}

// TestRunOnceSupport_TokenIDSurvivesEndToEnd pins the plumbing audit: the id
// parsed at the mint seam survives r.tokenID → SupportProvisionFunc's return →
// RunOnceSupport's local → succeedSupportWithRetry → the succeed BODY, with no
// intermediate reset. Paired with the guard above, that makes a nil
// fleet_token_id on a GREEN provision unreachable through this chain.
//
// The retry-path audit (recorded here because there is no code to change):
// RunOnceSupport claims a FRESH job each pass and always runs the WHOLE chain —
// there is no resume-mid-chain entry point, so no path reaches succeed having
// skipped contentMintToken. The only retry loop around succeed is
// reportWithRetry, which re-sends the SAME captured tokenID.
func TestRunOnceSupport_TokenIDSurvivesEndToEnd(t *testing.T) {
	h := newSupportHarness(t)
	h.mintTokenID = "tid-end-to-end-9f8e"
	runner := &supportFakeRunner{capacityJSON: `{"size_class":"standard"}`}
	var deleted []string
	w := h.worker(runner, &deleted)

	if _, err := w.RunOnceSupport(context.Background()); err != nil {
		t.Fatalf("RunOnceSupport: %v", err)
	}

	h.mu.Lock()
	defer h.mu.Unlock()
	if len(h.succeeds) != 1 {
		t.Fatalf("want one succeed, got %d (fails: %v)", len(h.succeeds), h.fails)
	}
	var sb map[string]any
	if err := json.Unmarshal([]byte(h.succeeds[0]), &sb); err != nil {
		t.Fatalf("succeed body not JSON: %v", err)
	}
	if tid, _ := sb["token_id"].(string); tid != "tid-end-to-end-9f8e" {
		t.Fatalf("the minted token id did not survive to succeed: got %q in %s", tid, h.succeeds[0])
	}
}

// TestSupport_WorkspaceEnsureStep proves the content step's on-box ordering fix
// (task-2ba0270056e7da6e): before the merge-import runs, a workspace-ensure
// step POSTs /api/workspaces {name,slug} for the CLAIM's workspace with the
// BOX's admin token (already-exists tolerated), so a template-launched parent's
// bootstrap-workspace bundle always lands on the live-proven PDS-D9 adopt
// branch instead of the fresh-box slug-absent branch that 500'd live.
func TestSupport_WorkspaceEnsureStep(t *testing.T) {
	h := newSupportHarness(t)
	// A TEMPLATE-shaped claim: the parent's bootstrap workspace slug is the
	// instance slug, which no fresh box has — the exact live-failure shape.
	h.claimJSON = func() string {
		return fmt.Sprintf(`{"job":{"id":"job-sup-tmpl","claim_token":"ct-t"},"barkpark":{"id":"bp-2","name":"helper","slug":"helper","region":"nbg1","server_type":"cx23"},"support":{"parent_url":%q,"parent_admin_token":%q,"dataset":"production","workspace":"mvp0proof-m-260724152727","name":"helper"}}`,
			h.main.URL, h.parentToken)
	}
	runner := &supportFakeRunner{capacityJSON: `{"size_class":"standard"}`}
	var deleted []string
	w := h.worker(runner, &deleted)

	if _, err := w.RunOnceSupport(context.Background()); err != nil {
		t.Fatalf("RunOnceSupport: %v", err)
	}

	h.mu.Lock()
	if len(h.succeeds) != 1 {
		t.Fatalf("want one succeed, got %d (fails: %v)", len(h.succeeds), h.fails)
	}
	h.mu.Unlock()

	runner.mu.Lock()
	defer runner.mu.Unlock()
	ensureIdx, importIdx := -1, -1
	for i, s := range runner.steps {
		joined := strings.Join(s.Argv, " ")
		switch {
		case strings.Contains(joined, "POST http://localhost:4000/api/workspaces"):
			ensureIdx = i
			// The claim's workspace slug is threaded into BOTH the JSON body keys.
			if !strings.Contains(joined, `"name":"mvp0proof-m-260724152727"`) ||
				!strings.Contains(joined, `"slug":"mvp0proof-m-260724152727"`) {
				t.Fatalf("the ensure step must carry the claim's workspace slug, got: %s", joined)
			}
			// The BOX admin token drives it (and is redacted) — never the parent's.
			if !strings.Contains(joined, "bp_admin_boxtoken123") {
				t.Fatal("the ensure step must authenticate with the box's own admin token")
			}
			if strings.Contains(joined, h.parentToken) {
				t.Fatal("CUSTODY VIOLATION: the parent admin token reached the ensure script")
			}
			if len(s.Redact) == 0 {
				t.Fatal("the workspace-ensure step must Redact the box admin token")
			}
		case strings.Contains(joined, "workspace import"):
			importIdx = i
			if !strings.Contains(joined, "workspace import 'mvp0proof-m-260724152727'") {
				t.Fatalf("the import step must target the claim's workspace, got: %s", joined)
			}
		}
	}
	if ensureIdx == -1 {
		t.Fatal("the workspace-ensure step never ran")
	}
	if importIdx == -1 {
		t.Fatal("the merge-import step never ran")
	}
	if ensureIdx > importIdx {
		t.Fatalf("the workspace-ensure step must run BEFORE the merge-import (ensure=%d import=%d)", ensureIdx, importIdx)
	}
	// The default-workspace reset bracket is GATED to ws=="default": a template
	// claim's ensure creates a fresh empty shell under a slug no box seeds, so
	// the baked default stays untouched and NO reset/re-mint may run (each
	// re-mint revokes + re-inserts the token — pure churn here).
	for _, s := range runner.steps {
		joined := strings.Join(s.Argv, " ")
		if strings.Contains(joined, "Barkpark.Tenancy.delete_workspace") {
			t.Fatalf("a template-workspace claim must NOT run the default-workspace reset, got: %s", s.Title)
		}
		if strings.Contains(joined, "Barkpark.Auth.create_token") {
			t.Fatalf("a template-workspace claim must NOT re-mint the admin token, got: %s", s.Title)
		}
	}
}

// TestSupport_DefaultWorkspaceResetBracketsImport proves the ws=="default"
// content-step bracket (the third live provision_support failure of
// 2026-07-26: the warm image's baked Postgres carries the seed lineage's docs
// forward, so the box's own "default" workspace flunks the merge engine's
// fail-closed empty-shell proof and the import 409s workspace_slug_conflict).
// The harness's stock claim IS a default-workspace claim, so the happy path
// must run: reset (delete the seeded workspace, tolerate absent) → admin-token
// re-mint (the reset delete cascaded the box token; ensure_default_scope
// recreates the empty scope) → ensure-workspace → merge-import → admin-token
// re-mint AGAIN (the import's PDS-D9 adopt-delete cascaded it a second time —
// the credential the succeed report carries must be live for mint_studio_link).
func TestSupport_DefaultWorkspaceResetBracketsImport(t *testing.T) {
	h := newSupportHarness(t) // stock claim: workspace "default"
	runner := &supportFakeRunner{capacityJSON: `{"size_class":"standard"}`}
	var deleted []string
	w := h.worker(runner, &deleted)

	if _, err := w.RunOnceSupport(context.Background()); err != nil {
		t.Fatalf("RunOnceSupport: %v", err)
	}
	h.mu.Lock()
	if len(h.succeeds) != 1 {
		t.Fatalf("want one succeed, got %d (fails: %v)", len(h.succeeds), h.fails)
	}
	h.mu.Unlock()

	runner.mu.Lock()
	defer runner.mu.Unlock()
	resetIdx, ensureIdx, importIdx := -1, -1, -1
	var mintIdxs []int
	for i, s := range runner.steps {
		joined := strings.Join(s.Argv, " ")
		switch {
		case strings.Contains(joined, "Barkpark.Tenancy.delete_workspace"):
			resetIdx = i
			// Tolerate-absent + no token: the reset is DB-direct mix run.
			if !strings.Contains(joined, `nil -> IO.puts("default workspace already absent`) {
				t.Fatalf("the reset step must tolerate an absent workspace, got: %s", joined)
			}
			if strings.Contains(joined, "bp_admin_boxtoken123") {
				t.Fatal("the reset step must not carry the box admin token (mix run is DB-direct)")
			}
		case strings.Contains(joined, "Barkpark.Auth.create_token"):
			mintIdxs = append(mintIdxs, i)
			// The chain's already-minted secret is restored VERBATIM (and redacted).
			if !strings.Contains(joined, "bp_admin_boxtoken123") {
				t.Fatal("the re-mint must restore the chain's own admin token value")
			}
			redacted := false
			for _, r := range s.Redact {
				if r == "bp_admin_boxtoken123" {
					redacted = true
				}
			}
			if !redacted {
				t.Fatal("the re-mint step must Redact the box admin token")
			}
		case strings.Contains(joined, "POST http://localhost:4000/api/workspaces"):
			ensureIdx = i
		case strings.Contains(joined, "workspace import"):
			importIdx = i
		}
	}
	if resetIdx == -1 {
		t.Fatal("the default-workspace reset step never ran on a ws=default claim")
	}
	if len(mintIdxs) != 2 {
		t.Fatalf("want exactly 2 admin-token re-mints (post-reset + post-import), got %d at %v", len(mintIdxs), mintIdxs)
	}
	if ensureIdx == -1 || importIdx == -1 {
		t.Fatalf("ensure (%d) and import (%d) must both run", ensureIdx, importIdx)
	}
	// The full bracket, strictly ordered:
	// reset < mint#1 < ensure < import < mint#2.
	if !(resetIdx < mintIdxs[0] && mintIdxs[0] < ensureIdx && ensureIdx < importIdx && importIdx < mintIdxs[1]) {
		t.Fatalf("bracket out of order: reset=%d mint1=%d ensure=%d import=%d mint2=%d",
			resetIdx, mintIdxs[0], ensureIdx, importIdx, mintIdxs[1])
	}
}

// TestRunOnceSupport_RosterTimeout_FailsNeverSucceeds proves PDF-D89's honest
// timeout: a roster that never reads live FAILS the job (fail reported,
// succeed NEVER), and the box is torn down so a dead support never bills.
func TestRunOnceSupport_RosterTimeout_FailsNeverSucceeds(t *testing.T) {
	h := newSupportHarness(t)
	h.rosterLive = false // the row stays provisioning forever
	runner := &supportFakeRunner{capacityJSON: `{"size_class":"standard"}`}
	var deleted []string
	w := h.worker(runner, &deleted)

	claimed, err := w.RunOnceSupport(context.Background())
	if err != nil {
		t.Fatalf("RunOnceSupport should consume the job cleanly (fail reported), got: %v", err)
	}
	if !claimed {
		t.Fatal("the job should have been claimed + consumed")
	}

	h.mu.Lock()
	defer h.mu.Unlock()
	if len(h.succeeds) != 0 {
		t.Fatalf("NEVER succeed without the roster read — succeed was reported: %v", h.succeeds)
	}
	if len(h.fails) != 1 {
		t.Fatalf("want exactly one fail report, got %d", len(h.fails))
	}
	if !strings.Contains(h.fails[0], "never faking online") {
		t.Fatalf("the fail must name the honest timeout, got: %s", h.fails[0])
	}
	failedSeen := false
	for _, s := range h.steps {
		if s == "verify/failed" {
			failedSeen = true
		}
	}
	if !failedSeen {
		t.Fatalf("verify/failed never reported; steps: %v", h.steps)
	}
	if len(deleted) != 1 || deleted[0] != "support-box-helper" {
		t.Fatalf("the half-built box must be torn down on a verify timeout, deleted: %v", deleted)
	}
	// Teardown symmetry: the secure step's A record is deleted alongside the
	// box (a failed support must not leave a dangling public record).
	if vals, _ := h.dns.Resolve(context.Background(), "helper.barkpark.cloud"); len(vals) != 0 {
		t.Fatalf("the A record must be deleted on teardown, still resolves %v", vals)
	}
	if h.rosterCalls < 2 {
		t.Fatalf("the poll should have retried before the budget expired, rosterCalls=%d", h.rosterCalls)
	}
}

// TestRunOnceSupport_SecureDNSFailure_TearsDown proves the new secure step
// fails closed like every other post-create step: a DNS upsert error reports
// secure/failed, tears the box down, and never touches the parent main.
func TestRunOnceSupport_SecureDNSFailure_TearsDown(t *testing.T) {
	h := newSupportHarness(t)
	runner := &supportFakeRunner{capacityJSON: `{"size_class":"standard"}`}
	var deleted []string
	w := h.worker(runner, &deleted)

	// Swap the DNS seam for one whose upsert always fails (delete recorded so
	// the fail-open teardown half is still observable).
	var dnsDeletes []string
	seams := SupportSeams{
		CreateServer: func(_ context.Context, name string) (cloud.Server, error) {
			return cloud.Server{Name: "support-box-" + name, IP: "203.0.113.9"}, nil
		},
		DeleteServer: func(_ context.Context, serverName string) error {
			deleted = append(deleted, serverName)
			return nil
		},
		RunnerFor: func(string) cloud.SupportRunner { return runner },
		DNS: &supportFailingDNS{onDelete: func(zone, name, typ string) {
			dnsDeletes = append(dnsDeletes, name+"."+zone+"/"+typ)
		}},
		Caddy:        h.caddy,
		StepReporter: (&HTTPStepReporter{ControlURL: h.cp.URL, Token: "wtok"}).Report,
	}
	w.SupportProvision = DefaultSupportProvision(seams)

	claimed, err := w.RunOnceSupport(context.Background())
	if err != nil {
		t.Fatalf("RunOnceSupport should consume the job cleanly (fail reported), got: %v", err)
	}
	if !claimed {
		t.Fatal("the job should have been claimed + consumed")
	}

	h.mu.Lock()
	defer h.mu.Unlock()
	if len(h.succeeds) != 0 {
		t.Fatalf("no succeed after a failed secure step: %v", h.succeeds)
	}
	if len(h.fails) != 1 || !strings.Contains(h.fails[0], "dns: upsert helper.barkpark.cloud") {
		t.Fatalf("want one honest fail naming the DNS upsert, got: %v", h.fails)
	}
	secureFailed := false
	for _, s := range h.steps {
		if s == "secure/failed" {
			secureFailed = true
		}
	}
	if !secureFailed {
		t.Fatalf("secure/failed never reported; steps: %v", h.steps)
	}
	if len(deleted) != 1 || deleted[0] != "support-box-helper" {
		t.Fatalf("the box must be torn down on a secure failure, deleted: %v", deleted)
	}
	// The fail path still attempts the (idempotent) record delete.
	if len(dnsDeletes) != 1 || dnsDeletes[0] != "helper.barkpark.cloud/A" {
		t.Fatalf("teardown must delete the A record, got %v", dnsDeletes)
	}
	for _, e := range h.events {
		if e == "mutate" || e == "mint" || e == "export" || e == "roster" {
			t.Fatalf("a secure failure must write NOTHING to the parent main; events: %v", h.events)
		}
	}
}

// supportFailingDNS fails every upsert and records deletes — the secure-step
// failure double. A failing DeleteRecord is exercised implicitly as fail-open
// (the chain logs and proceeds), so only the delete CALL is recorded here.
type supportFailingDNS struct {
	onDelete func(zone, name, typ string)
}

func (d *supportFailingDNS) UpsertRecord(context.Context, cloud.Record) error {
	return fmt.Errorf("zone api answered 503")
}

func (d *supportFailingDNS) DeleteRecord(_ context.Context, zone, name, typ string) error {
	if d.onDelete != nil {
		d.onDelete(zone, name, typ)
	}
	return nil
}

func (d *supportFailingDNS) Resolve(context.Context, string) ([]string, error) { return nil, nil }

// TestRunOnceSupport_BadSlugLabel_FailsFence proves the DNS-label fence on the
// claim's top-level slug (the reserved url's first label): a slug that cannot
// be a DNS label fails the job BEFORE anything is created — no box, no DNS, no
// parent-main writes.
func TestRunOnceSupport_BadSlugLabel_FailsFence(t *testing.T) {
	for _, badSlug := range []string{"Bad_Slug!", ""} {
		t.Run("slug="+badSlug, func(t *testing.T) {
			h := newSupportHarness(t)
			h.claimJSON = func() string {
				return fmt.Sprintf(`{"job":{"id":"job-sup-bad","claim_token":"ct-b"},"barkpark":{"id":"bp-3","name":"helper","slug":%q},"support":{"parent_url":%q,"parent_admin_token":%q,"dataset":"production","workspace":"default","name":"helper"}}`,
					badSlug, h.main.URL, h.parentToken)
			}
			runner := &supportFakeRunner{}
			var deleted []string
			w := h.worker(runner, &deleted)
			// A create reaching the provider would mean the fence leaked.
			w.SupportProvision = func(ctx context.Context, spec SupportJobSpec) (string, string, string, Teardown, error) {
				seams := SupportSeams{
					CreateServer: func(context.Context, string) (cloud.Server, error) {
						t.Fatal("create must never run on a bad slug label")
						return cloud.Server{}, nil
					},
					DNS:   h.dns,
					Caddy: h.caddy,
				}
				return SupportProvisionWith(ctx, seams, spec)
			}

			claimed, err := w.RunOnceSupport(context.Background())
			if err != nil {
				t.Fatalf("RunOnceSupport should consume the job via the fail report, got: %v", err)
			}
			if !claimed {
				t.Fatal("the job should have been claimed + consumed")
			}

			h.mu.Lock()
			defer h.mu.Unlock()
			if len(h.fails) != 1 || !strings.Contains(h.fails[0], "invalid support slug") {
				t.Fatalf("want one honest fail naming the slug fence, got: %v", h.fails)
			}
			if len(h.succeeds) != 0 {
				t.Fatalf("no succeed on a fenced claim: %v", h.succeeds)
			}
			if len(deleted) != 0 {
				t.Fatalf("nothing to tear down on a pre-create fence, deleted: %v", deleted)
			}
		})
	}
}

// TestSupport_CredentialCustody is the HIGH-FLIP-RISK assert (PDF-D83 brief):
// the parent main's admin token appears NOWHERE in captured output — not in a
// step report, not in a console line, not in a succeed/fail body, and not in
// any on-box script. The LEDGER token may reach the box (0600 env — that IS
// its delivery) but must never appear in step/console output. Run over BOTH
// the happy path and the timeout-fail path.
func TestSupport_CredentialCustody(t *testing.T) {
	for _, tc := range []struct {
		name        string
		rosterLive  bool
		failEchoLeg string // parent-main leg that 500s with a token-echoing body
	}{
		{"happy_path", true, ""},
		{"roster_timeout_fail", false, ""},
		// Header-echoing error pages: the non-2xx body CONTAINS the parent token
		// (plus an unregistered secret-like string). The mutate leg pins the
		// step-detail + fail-body redaction; the mint leg pins the withheld body.
		{"mutate_500_echoes_token", true, "mutate"},
		{"mint_500_echoes_token", true, "mint"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h := newSupportHarness(t)
			h.rosterLive = tc.rosterLive
			h.failEchoLeg = tc.failEchoLeg
			runner := &supportFakeRunner{capacityJSON: `{"size_class":"standard"}`}
			var deleted []string
			w := h.worker(runner, &deleted)

			if _, err := w.RunOnceSupport(context.Background()); err != nil {
				t.Fatalf("RunOnceSupport: %v", err)
			}

			h.mu.Lock()
			cpOutput := strings.Join(append(append(append(append([]string{},
				h.stepBodies...), h.console...), h.succeeds...), h.fails...), "\n")
			h.mu.Unlock()
			scripts := strings.Join(runner.allScripts(), "\n")

			// The parent admin token: NEVER, anywhere.
			if strings.Contains(cpOutput, h.parentToken) {
				t.Fatal("CUSTODY VIOLATION: the parent admin token leaked into step/console/succeed/fail output")
			}
			if strings.Contains(scripts, h.parentToken) {
				t.Fatal("CUSTODY VIOLATION: the parent admin token was written into an on-box script")
			}
			// A failed leg must actually exercise the /fail sink…
			if tc.failEchoLeg != "" && len(h.fails) != 1 {
				t.Fatalf("the %s-500 scenario must report exactly one fail, got %d", tc.failEchoLeg, len(h.fails))
			}
			// …and a mint error must withhold the WHOLE body: even UNREGISTERED
			// secret-shaped content must never surface (redaction cannot scrub a
			// token the worker never learned).
			if tc.failEchoLeg == "mint" && strings.Contains(cpOutput, h.echoSecret) {
				t.Fatal("CUSTODY VIOLATION: the mint error echoed the response body")
			}
			// The minted ledger token: never in step/console output…
			if strings.Contains(cpOutput, h.mintToken) {
				t.Fatal("CUSTODY VIOLATION: the ledger token leaked into step/console output")
			}
			// …but on the happy path it IS delivered to the box (0600 env).
			if tc.rosterLive && tc.failEchoLeg == "" && !strings.Contains(scripts, h.mintToken) {
				t.Fatal("the ledger token never reached the box env — the listener could not authenticate")
			}
			// Provider keys are NEVER written (PDF-D62/D88): no provider/model key
			// assignment appears in any on-box script.
			for _, banned := range []string{"ANTHROPIC_API_KEY=", "OPENAI_API_KEY=", "HCLOUD_TOKEN"} {
				if strings.Contains(scripts, banned) {
					t.Fatalf("CUSTODY VIOLATION: %q written into an on-box script", banned)
				}
			}
			// The box's own admin token drives the on-box import and must ride with
			// Redact so a failing step's captured output is scrubbed.
			importSeen := false
			for _, s := range runner.steps {
				joined := strings.Join(s.Argv, " ")
				if strings.Contains(joined, "workspace import") {
					importSeen = true
					if len(s.Redact) == 0 {
						t.Fatal("the on-box import step must Redact the box admin token")
					}
				}
				if strings.Contains(joined, "BARKPARK_API_TOKEN") && len(s.Redact) == 0 {
					t.Fatal("the unit-install step must Redact the ledger token")
				}
			}
			if tc.failEchoLeg == "" && !importSeen {
				t.Fatal("the on-box merge-import step never ran")
			}
		})
	}
}

// TestRunOnceSupport_CreateFailure_WritesNothing proves PDF-D58 re-hosted: a
// placement failure fails the job honestly with NOTHING written — no box
// teardown (none exists), no roster row, no token mint on the parent main.
func TestRunOnceSupport_CreateFailure_WritesNothing(t *testing.T) {
	h := newSupportHarness(t)
	runner := &supportFakeRunner{capacityJSON: `{"size_class":"standard"}`}
	var deleted []string
	w := h.worker(runner, &deleted)
	// Override the seams with a failing create.
	seams := SupportSeams{
		CreateServer: func(context.Context, string) (cloud.Server, error) {
			return cloud.Server{}, fmt.Errorf("resource_unavailable: no cx23 in nbg1")
		},
		DeleteServer: func(_ context.Context, name string) error {
			deleted = append(deleted, name)
			return nil
		},
		RunnerFor: func(string) cloud.SupportRunner { return runner },
		DNS:       h.dns,
		Caddy:     h.caddy,
		ConfigureHost: func(context.Context, cloud.SupportRunner, cloud.SupportConfigureOpts) (cloud.Secrets, error) {
			t.Fatal("configure must not run after a failed create")
			return cloud.Secrets{}, nil
		},
		StepReporter: (&HTTPStepReporter{ControlURL: h.cp.URL, Token: "wtok"}).Report,
	}
	w.SupportProvision = DefaultSupportProvision(seams)

	claimed, err := w.RunOnceSupport(context.Background())
	if err != nil {
		t.Fatalf("RunOnceSupport: %v", err)
	}
	if !claimed {
		t.Fatal("the job should have been claimed + consumed via the fail report")
	}

	h.mu.Lock()
	defer h.mu.Unlock()
	if len(h.fails) != 1 || !strings.Contains(h.fails[0], "resource_unavailable") {
		t.Fatalf("want one honest fail naming the provider error, got: %v", h.fails)
	}
	if len(h.succeeds) != 0 {
		t.Fatalf("no succeed after a failed create: %v", h.succeeds)
	}
	if len(deleted) != 0 {
		t.Fatalf("nothing to tear down after a create failure, deleted: %v", deleted)
	}
	for _, e := range h.events {
		if e == "mutate" || e == "mint" || e == "export" || e == "roster" {
			t.Fatalf("a create failure must write NOTHING to the parent main; events: %v", h.events)
		}
	}
	if len(runner.allScripts()) != 0 {
		t.Fatalf("no on-box script may run after a failed create: %v", runner.allScripts())
	}
}

// TestRunOnceSupport_FlatClaimDialect proves the claim decode tolerates the
// CP's ACTUAL envelope: support_provision_claim_json reuses the flat claim_json
// shape (job_id/claim_token at the TOP level, no job/barkpark nesting) while
// the PDF-D83 pin nests them. The support map is identical in both dialects —
// the whole chain must drain to a succeed either way.
func TestRunOnceSupport_FlatClaimDialect(t *testing.T) {
	h := newSupportHarness(t)
	h.claimJSON = func() string {
		return fmt.Sprintf(`{"job_id":"job-sup-flat","claim_token":"ct-flat","name":"helper","slug":"helper","region":"nbg1","server_type":"cx23","env":{},"template":null,"support":{"parent_url":%q,"parent_admin_token":%q,"dataset":"production","workspace":"default","name":"helper"}}`,
			h.main.URL, h.parentToken)
	}
	runner := &supportFakeRunner{capacityJSON: `{"size_class":"standard"}`}
	var deleted []string
	w := h.worker(runner, &deleted)

	claimed, err := w.RunOnceSupport(context.Background())
	if err != nil {
		t.Fatalf("flat-dialect claim must drain cleanly, got: %v", err)
	}
	if !claimed {
		t.Fatal("the flat-dialect job should have been claimed")
	}

	h.mu.Lock()
	defer h.mu.Unlock()
	if len(h.succeeds) != 1 {
		t.Fatalf("want one succeed on the flat dialect, got %d (fails: %v)", len(h.succeeds), h.fails)
	}
	var sb map[string]any
	if err := json.Unmarshal([]byte(h.succeeds[0]), &sb); err != nil {
		t.Fatalf("succeed body not JSON: %v", err)
	}
	if ct, _ := sb["claim_token"].(string); ct != "ct-flat" {
		t.Fatalf("the flat dialect's claim token must be echoed on succeed, got %q", ct)
	}
	if len(deleted) != 0 {
		t.Fatalf("no teardown on the flat-dialect happy path, deleted: %v", deleted)
	}
}

// TestRunOnceSupport_NoJob_NoWiring covers the quiet paths: a 204 claim is not
// an error, and a worker without the support seam skips the queue entirely.
func TestRunOnceSupport_NoJob_NoWiring(t *testing.T) {
	h := newSupportHarness(t)
	runner := &supportFakeRunner{}
	var deleted []string
	w := h.worker(runner, &deleted)

	// Drain the single fake job so the queue is empty, then re-claim → 204.
	if _, err := w.RunOnceSupport(context.Background()); err != nil {
		t.Fatalf("first cycle: %v", err)
	}
	claimed, err := w.RunOnceSupport(context.Background())
	if err != nil {
		t.Fatalf("204 must not be an error: %v", err)
	}
	if claimed {
		t.Fatal("an empty queue must report claimed=false")
	}

	// No SupportProvision wired → the drain is a silent no-op.
	w2 := &Worker{ControlURL: h.cp.URL, Token: "wtok"}
	claimed, err = w2.RunOnceSupport(context.Background())
	if err != nil || claimed {
		t.Fatalf("unwired support drain must no-op, got claimed=%v err=%v", claimed, err)
	}
}

// TestReportDetailLines pins the multi-line console contract for a failed
// on-box step (task-63a199c0a0ce2a06): the sshrunner embeds the remote
// command's full captured output in the error (bp's error body + the barkpark
// journal tail), and the CP caps a single console line at 2000 chars — so the
// worker must ship the detail one console line per physical line, never as one
// truncatable blob. Pure-function test; the report closure consumes this.
func TestReportDetailLines(t *testing.T) {
	got := reportDetailLines("exit status 8: Warning: known hosts\r\nbp: server error (Fabc123)\n\n--- barkpark journal tail ---\n[error] ** (Postgrex.Error) unique_violation\n")
	want := []string{
		"exit status 8: Warning: known hosts",
		"bp: server error (Fabc123)",
		"--- barkpark journal tail ---",
		"[error] ** (Postgrex.Error) unique_violation",
	}
	if len(got) != len(want) {
		t.Fatalf("got %d lines %q, want %d", len(got), got, len(want))
	}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("line %d: got %q want %q", i, got[i], want[i])
		}
	}

	// Single-line details stay single-line; an empty detail still yields the
	// one (blank) header slot so the caller's `lines[0]` render is total.
	if got := reportDetailLines("plain"); len(got) != 1 || got[0] != "plain" {
		t.Fatalf("single-line detail mangled: %q", got)
	}
	if got := reportDetailLines(""); len(got) != 1 {
		t.Fatalf("empty detail must keep one slot, got %q", got)
	}
}

// TestSupportImportStep_SharedBuilderEvidence proves the worker chain's import
// step IS the shared evidence-carrying builder (cloud.SupportMergeImportStep):
// bp output echoed, journal tail on failure, exit status preserved, token
// redacted. The CLI chain asserts the same via its own supportImportStep.
func TestSupportImportStep_SharedBuilderEvidence(t *testing.T) {
	s := supportImportStep("wsx", "bp_admin_tok987")
	joined := strings.Join(s.Argv, " ")
	for _, want := range []string{
		"cloud workspace import 'wsx'",
		`printf '%s\n' "$out"`,
		"journalctl -u barkpark -n 120 --no-pager",
		"exit $rc",
	} {
		if !strings.Contains(joined, want) {
			t.Fatalf("worker import step must carry %q\nargv: %s", want, joined)
		}
	}
	if len(s.Redact) == 0 || s.Redact[0] != "bp_admin_tok987" {
		t.Fatalf("worker import step must Redact the box admin token, got %v", s.Redact)
	}
}

// supportRecordingDNS wraps FakeDNS and captures every upserted Record, so a
// test can assert fields Resolve never surfaces (the TTL the secure step pins).
type supportRecordingDNS struct {
	*cloud.FakeDNS
	mu      sync.Mutex
	upserts []cloud.Record
}

func (d *supportRecordingDNS) UpsertRecord(ctx context.Context, rec cloud.Record) error {
	d.mu.Lock()
	d.upserts = append(d.upserts, rec)
	d.mu.Unlock()
	return d.FakeDNS.UpsertRecord(ctx, rec)
}

func (d *supportRecordingDNS) upserted() []cloud.Record {
	d.mu.Lock()
	defer d.mu.Unlock()
	return append([]cloud.Record{}, d.upserts...)
}

// TestSupportSeams_HealthDefaults pins the seam-resolution contract for the
// configure step's public gate (the 2026-07-26 DNS-cache fix):
//   - neither seam set → HealthFor IS cloud.PinnedHealthGate (production pins
//     by default — the CP resolver's negative/stale cache is never trusted);
//   - only Health set (legacy tests/callers) → HealthFor wraps it verbatim,
//     ignoring the IP, so the simple seam keeps working.
func TestSupportSeams_HealthDefaults(t *testing.T) {
	t.Run("production default is the PINNED gate", func(t *testing.T) {
		s := SupportSeams{}.withSupportDefaults()
		if s.HealthFor == nil {
			t.Fatal("withSupportDefaults must fill HealthFor")
		}
		// Function identity, not behavior: probing the real pinned gate would
		// hit the network. The default MUST be the pinned constructor itself.
		if reflect.ValueOf(s.HealthFor).Pointer() != reflect.ValueOf(cloud.PinnedHealthGate).Pointer() {
			t.Fatal("the default HealthFor must be cloud.PinnedHealthGate — production must pin the gate's dialing to the box IP")
		}
	})

	t.Run("an injected plain Health seam is honored as-is", func(t *testing.T) {
		probes := 0
		s := SupportSeams{Health: func(context.Context, string, string) (setup.HealthReport, error) {
			probes++
			return setup.HealthReport{OK: true}, nil
		}}.withSupportDefaults()
		rep, err := s.HealthFor("198.51.100.7")(context.Background(), "https://x.barkpark.cloud", "tok")
		if err != nil || !rep.OK {
			t.Fatalf("the wrapped Health seam must answer: rep=%+v err=%v", rep, err)
		}
		if probes != 1 {
			t.Fatalf("the injected Health func must be the one probing, got %d calls", probes)
		}
	})
}

// A main that would refuse the roster row says so before a box is ordered.
func TestRunOnceSupport_RefusalComesBeforeTheOrder(t *testing.T) {
	type refusal struct {
		status     int
		code       string
		rowIsThere bool
	}
	var cases []refusal
	for status, code := range map[int]string{402: "quota_exceeded", 403: "forbidden", 404: "not_found", 422: "workspace_scope_required"} {
		cases = append(cases, refusal{status, code, false}, refusal{status, code, true})
	}
	for _, c := range cases {
		status := c.status
		t.Run(fmt.Sprintf("%s, row there: %v", c.code, c.rowIsThere), func(t *testing.T) {
			h := newSupportHarness(t)
			h.store.Refuse, h.store.RefuseCode = c.status, c.code
			if c.rowIsThere {
				h.store.Live["listener/listener-helper"] = map[string]any{"worker": "helper", "status": "idle"}
			}
			ordered := false
			w := h.worker(&supportFakeRunner{}, &[]string{})
			w.SupportProvision = DefaultSupportProvision(SupportSeams{
				CreateServer: func(context.Context, string) (cloud.Server, error) {
					ordered = true
					return cloud.Server{}, errors.New("must not be called")
				},
				DNS:          h.dns,
				Caddy:        h.caddy,
				StepReporter: (&HTTPStepReporter{ControlURL: h.cp.URL, Token: "wtok"}).Report,
			})
			if _, err := w.RunOnceSupport(context.Background()); err != nil {
				t.Fatal(err)
			}
			h.mu.Lock()
			defer h.mu.Unlock()
			if ordered || len(h.fails) != 1 || !strings.Contains(h.fails[0], fmt.Sprintf("main answered %d", status)) {
				t.Errorf("ordered=%v fails=%v, want one refusal and no box", ordered, h.fails)
			}
			for _, e := range h.events {
				if e == "mutate" || e == "mint" {
					t.Errorf("the run went on after the refusal: %v", h.events)
				}
			}
		})
	}
}

// A draft row is not on the roster, so the report does not say it is there.
func TestRunOnceSupport_NamesADraftRosterRow(t *testing.T) {
	h := newSupportHarness(t)
	h.store.Drafts["listener/listener-helper"] = map[string]any{"worker": "helper", "status": "idle"}
	w := h.worker(&supportFakeRunner{capacityJSON: `{"size_class":"standard"}`}, &[]string{})
	if _, err := w.RunOnceSupport(context.Background()); err != nil {
		t.Fatal(err)
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	said := strings.Join(h.stepBodies, "\n")
	if !strings.Contains(said, "only as a draft") || !strings.Contains(said, "bp doc publish listener listener-helper") || strings.Contains(said, "already on the main") {
		t.Errorf("the draft row is not named:\n%s", said)
	}
	if len(h.store.Writes) != 0 {
		t.Errorf("written over an existing row: %v", h.store.Writes)
	}
}
