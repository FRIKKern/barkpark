package cli

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// A bytes.Buffer stdout is never a TTY, so `bp chat` must refuse to launch the
// full-screen program rather than scribble escape codes into a pipe.
func TestChatRequiresTTY(t *testing.T) {
	var stdout, stderr bytes.Buffer
	w := newWriter(&stdout, &stderr)

	code := runChat(w, globals{}, manifest.Context{Server: "http://localhost:4000"}, nil)
	if code != exitGeneric {
		t.Fatalf("exit code = %d, want %d (non-TTY)", code, exitGeneric)
	}
	if !strings.Contains(stderr.String(), "needs a terminal") {
		t.Fatalf("stderr missing the terminal-gate message: %q", stderr.String())
	}
	if stdout.Len() != 0 {
		t.Fatalf("non-TTY run wrote to stdout: %q", stdout.String())
	}
}

// -h prints the help block before any TTY check.
func TestChatHelp(t *testing.T) {
	var stdout, stderr bytes.Buffer
	w := newWriter(&stdout, &stderr)

	code := runChat(w, globals{help: true}, manifest.Context{}, nil)
	if code != exitOK {
		t.Fatalf("help exit code = %d, want %d", code, exitOK)
	}
	out := stdout.String()
	if !strings.Contains(out, "usage: bp chat") {
		t.Fatalf("help missing usage line: %q", out)
	}
	for _, want := range []string{"esc", "interrupt", "new session", "quit"} {
		if !strings.Contains(out, want) {
			t.Fatalf("help missing %q: %q", want, out)
		}
	}
}

// `ls` is the one accepted verb (herd charter D55h) — peeled BEFORE the
// stray-args reject and the TTY gate; any other positional is rejected, not
// silently ignored.
func TestChatRejectsArgs(t *testing.T) {
	var stdout, stderr bytes.Buffer
	w := newWriter(&stdout, &stderr)

	code := runChat(w, globals{}, manifest.Context{}, []string{"resume"})
	if code != exitUsage {
		t.Fatalf("stray-arg exit code = %d, want %d", code, exitUsage)
	}
	if !strings.Contains(stderr.String(), "takes no arguments") {
		t.Fatalf("stray-arg error should explain: %q", stderr.String())
	}

	// `ls` is ACCEPTED and non-TTY-safe: against a live server it exits 0 (the
	// roster prints), proving it routes AROUND both the reject and the TTY gate.
	srv := chatLsTestServer(t)
	defer srv.Close()
	stdout.Reset()
	stderr.Reset()
	w = newWriter(&stdout, &stderr)
	code = runChat(w, globals{}, manifest.Context{Server: srv.URL, Token: "tok"}, []string{"ls"})
	if code != exitOK {
		t.Fatalf("bp chat ls exit code = %d, want %d (stderr %q)", code, exitOK, stderr.String())
	}
	if !strings.Contains(stdout.String(), "blocked") || !strings.Contains(stdout.String(), "fix the auth bug") {
		t.Fatalf("ls must print the roster with states, got %q", stdout.String())
	}

	// an unknown ls flag still fails loudly
	stderr.Reset()
	code = runChat(w, globals{}, manifest.Context{Server: srv.URL}, []string{"ls", "--bogus"})
	if code != exitUsage {
		t.Fatalf("unknown ls flag exit code = %d, want %d", code, exitUsage)
	}

	// `--theme charple` is ACCEPTED: the flag is peeled BEFORE the stray-arg
	// reject, so it must NOT trip the "takes no arguments" gate. A non-TTY writer
	// then stops it at the terminal gate — proving the flag was consumed and the
	// run proceeded past the reject (not rejected as a stray positional).
	stdout.Reset()
	stderr.Reset()
	code = runChat(w, globals{}, manifest.Context{Server: srv.URL}, []string{"--theme", "charple"})
	if code != exitGeneric {
		t.Fatalf("`--theme charple` exit = %d, want %d (accepted, then TTY-gated)", code, exitGeneric)
	}
	if strings.Contains(stderr.String(), "takes no arguments") {
		t.Fatalf("`--theme charple` must NOT be rejected as a stray arg: %q", stderr.String())
	}
	if !strings.Contains(stderr.String(), "needs a terminal") {
		t.Fatalf("`--theme charple` should reach the TTY gate, got %q", stderr.String())
	}

	// A bogus skin FALLS BACK to evergreen with a stderr notice (never an
	// error/crash and never a stray-arg reject) — it too proceeds to the TTY gate.
	stdout.Reset()
	stderr.Reset()
	code = runChat(w, globals{}, manifest.Context{Server: srv.URL}, []string{"--theme", "not-a-skin"})
	if code != exitGeneric {
		t.Fatalf("bogus `--theme` exit = %d, want %d (fallback, then TTY-gated)", code, exitGeneric)
	}
	if !strings.Contains(stderr.String(), "unknown --theme") || !strings.Contains(stderr.String(), "evergreen") {
		t.Fatalf("bogus `--theme` must print a fallback notice naming evergreen, got %q", stderr.String())
	}
	if strings.Contains(stderr.String(), "takes no arguments") {
		t.Fatalf("bogus `--theme` must fall back, NOT stray-arg reject: %q", stderr.String())
	}
}

// chatLsTestServer serves the widened sidebar wire (agent_state / cost) for
// the ls tests.
func chatLsTestServer(t *testing.T) *httptest.Server {
	t.Helper()
	return httptest.NewServer(http.HandlerFunc(func(rw http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/v1/chat/sessions" {
			http.NotFound(rw, r)
			return
		}
		rw.Header().Set("Content-Type", "application/json")
		_, _ = rw.Write([]byte(`{"sessions":[
			{"id":"11111111-1111-1111-1111-111111111111","title":"fix the auth bug",
			 "agent_state":"blocked","agent_state_at":"2026-07-18T11:55:00Z",
			 "message_count":4,"total_cost_usd":0.42},
			{"id":"22222222-2222-2222-2222-222222222222","title":"",
			 "agent_state":"idle","message_count":1}
		]}`))
	}))
}

func TestChatLsPadsTruncatedTitlesByColumn(t *testing.T) {
	prefix := "🇳🇴" + strings.Repeat("x", 33)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"sessions":[
			{"id":"a","agent_state":"idle","title":"` + prefix + `é界abc","message_count":4},
			{"id":"b","agent_state":"idle","title":"` + prefix + `e\u0301界abc","message_count":5}
		]}`))
	}))
	defer srv.Close()

	var stdout, stderr bytes.Buffer
	out := newWriter(&stdout, &stderr)
	out.output = "table"
	if code := runChatLs(out, globals{}, manifest.Context{Server: srv.URL, Token: "tok"}, nil); code != exitOK {
		t.Fatalf("exit = %d: %s", code, stderr.String())
	}
	// Both titles take 39 columns after the cut. Each needs one space before the separator.
	want := "a  idle     " + prefix + "é...  4 msg\n" +
		"b  idle     " + prefix + "e\u0301...  5 msg\n"
	if got := stdout.String(); got != want {
		t.Errorf("got %q, want %q", got, want)
	}
}

// TestChatLsOneShotJSON proves -o json emits the raw sidebar rows (the machine
// seam scripts consume) instead of the human table.
func TestChatLsOneShotJSON(t *testing.T) {
	srv := chatLsTestServer(t)
	defer srv.Close()

	var stdout, stderr bytes.Buffer
	w := newWriter(&stdout, &stderr)
	w.applyGlobals(globals{output: "json", outputSet: true})

	code := runChat(w, globals{output: "json", outputSet: true},
		manifest.Context{Server: srv.URL, Token: "tok"}, []string{"ls"})
	if code != exitOK {
		t.Fatalf("exit code = %d, want %d (stderr %q)", code, exitOK, stderr.String())
	}
	var payload struct {
		Sessions []map[string]any `json:"sessions"`
	}
	if err := json.Unmarshal(stdout.Bytes(), &payload); err != nil {
		t.Fatalf("-o json must emit one parseable document, got %q: %v", stdout.String(), err)
	}
	if len(payload.Sessions) != 2 {
		t.Fatalf("expected 2 sessions, got %d", len(payload.Sessions))
	}
	if payload.Sessions[0]["agent_state"] != "blocked" || payload.Sessions[0]["total_cost_usd"] != 0.42 {
		t.Fatalf("the widened fields must ride the JSON, got %+v", payload.Sessions[0])
	}
}

// TestFleetWatchLineFlipsOnly proves the --watch line law (D55h): one line per
// STATE flip carrying id + state (+ title when the frame has one); snapshots,
// heartbeats, and junk print nothing.
func TestFleetWatchLineFlipsOnly(t *testing.T) {
	line, ok := fleetWatchLine("state",
		[]byte(`{"session_id":"abc","agent_state":"blocked","ts":"2026-07-18T12:00:00Z","title":null}`))
	if !ok || line != "abc  blocked" {
		t.Fatalf("a null-title flip must print id+state, got %q ok=%v", line, ok)
	}
	line, ok = fleetWatchLine("state",
		[]byte(`{"session_id":"abc","agent_state":"working","title":"fix auth"}`))
	if !ok || line != "abc  working  fix auth" {
		t.Fatalf("a titled flip must carry the title, got %q ok=%v", line, ok)
	}
	for name, ev := range map[string][2]string{
		"snapshot":  {"snapshot", `{"sessions":[]}`},
		"heartbeat": {"heartbeat", `{"session_id":"abc","ts":"2026-07-18T12:00:00Z"}`},
		"junk":      {"state", `{not json`},
	} {
		if _, ok := fleetWatchLine(ev[0], []byte(ev[1])); ok {
			t.Fatalf("%s must print nothing", name)
		}
	}
}

// ── bp chat ls --archived (charter D28, t3w2-s7) ─────────────────────────────

// chatShelfServer records the archived= query it was asked for and answers with
// a shelf-specific roster, so a test can prove WHICH list was requested rather
// than merely that something printed.
func chatShelfServer(t *testing.T, gotArchived *string) *httptest.Server {
	t.Helper()
	return httptest.NewServer(http.HandlerFunc(func(rw http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/v1/chat/sessions" {
			http.NotFound(rw, r)
			return
		}
		*gotArchived = r.URL.Query().Get("archived")
		rw.Header().Set("Content-Type", "application/json")
		if *gotArchived == "true" {
			_, _ = rw.Write([]byte(`{"sessions":[{"id":"shelved-1","title":"old work","agent_state":"idle"}]}`))
			return
		}
		_, _ = rw.Write([]byte(`{"sessions":[{"id":"live-1","title":"current","agent_state":"working"}]}`))
	}))
}

// TestChatLsArchivedRequestsTheShelf: --archived asks for the archived list and
// prints it. The shelf IS the archived truth — no row carries a flag — so the
// query parameter is the only thing that can be wrong here, and it is exactly
// what this asserts.
func TestChatLsArchivedRequestsTheShelf(t *testing.T) {
	var asked string
	srv := chatShelfServer(t, &asked)
	defer srv.Close()

	var stdout, stderr bytes.Buffer
	w := newWriter(&stdout, &stderr)
	code := runChat(w, globals{}, manifest.Context{Server: srv.URL, Token: "tok"},
		[]string{"ls", "--archived"})
	if code != exitOK {
		t.Fatalf("exit = %d, want %d (stderr %q)", code, exitOK, stderr.String())
	}
	if asked != "true" {
		t.Errorf("--archived must request archived=true, server saw %q", asked)
	}
	if !strings.Contains(stdout.String(), "shelved-1") {
		t.Errorf("the shelf rows must print, got %q", stdout.String())
	}
	if strings.Contains(stdout.String(), "live-1") {
		t.Errorf("the ACTIVE herd must not leak into the shelf listing, got %q", stdout.String())
	}
}

// TestChatLsDefaultsToTheActiveHerd: the flag's absence is not "unset" — the
// client always states which shelf it wants, so the server never guesses.
func TestChatLsDefaultsToTheActiveHerd(t *testing.T) {
	var asked string
	srv := chatShelfServer(t, &asked)
	defer srv.Close()

	var stdout, stderr bytes.Buffer
	code := runChat(newWriter(&stdout, &stderr), globals{},
		manifest.Context{Server: srv.URL, Token: "tok"}, []string{"ls"})
	if code != exitOK {
		t.Fatalf("exit = %d, want %d", code, exitOK)
	}
	if asked != "false" {
		t.Errorf("bare `ls` must request archived=false EXPLICITLY, server saw %q", asked)
	}
}

// TestChatLsArchivedEmptyIsNamed: "no chat sessions" on the shelf would read as
// "you have no sessions at all". The empty line names the shelf it describes.
func TestChatLsArchivedEmptyIsNamed(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(rw http.ResponseWriter, r *http.Request) {
		_, _ = rw.Write([]byte(`{"sessions":[]}`))
	}))
	defer srv.Close()

	var stdout, stderr bytes.Buffer
	runChat(newWriter(&stdout, &stderr), globals{},
		manifest.Context{Server: srv.URL, Token: "tok"}, []string{"ls", "--archived"})
	if !strings.Contains(stdout.String(), "no archived chat sessions") {
		t.Errorf("an empty shelf must name itself, got %q", stdout.String())
	}
}

// TestChatLsArchivedRejectsWatch: there is no live stream for the shelf (an
// archived session emits no flips), so the combination would silently hang on
// an empty stream instead of failing.
func TestChatLsArchivedRejectsWatch(t *testing.T) {
	var stdout, stderr bytes.Buffer
	code := runChat(newWriter(&stdout, &stderr), globals{},
		manifest.Context{Server: "http://127.0.0.1:1", Token: "tok"},
		[]string{"ls", "--archived", "--watch"})
	if code == exitOK {
		t.Fatal("--archived --watch must be a usage error, not a silent hang")
	}
	if !strings.Contains(stderr.String(), "no live stream") {
		t.Errorf("the refusal must say why, got %q", stderr.String())
	}
}

// TestChatLsUnknownArgNamesBothFlags: the stray-arg message is the discovery
// surface for the flag set — a stale "takes only --watch" would hide --archived
// from every user who typos.
func TestChatLsUnknownArgNamesBothFlags(t *testing.T) {
	var stdout, stderr bytes.Buffer
	code := runChat(newWriter(&stdout, &stderr), globals{},
		manifest.Context{Server: "http://127.0.0.1:1", Token: "tok"}, []string{"ls", "--nope"})
	if code == exitOK {
		t.Fatal("an unknown ls argument must not succeed")
	}
	for _, want := range []string{"--watch", "--archived"} {
		if !strings.Contains(stderr.String(), want) {
			t.Errorf("the stray-arg message must name %s, got %q", want, stderr.String())
		}
	}
}

// TestChatHelpAdvertisesShelfAndArchiveKey: both the CLI flag and the TUI key
// are discoverable from `bp chat --help` alone.
func TestChatHelpAdvertisesShelfAndArchiveKey(t *testing.T) {
	var stdout, stderr bytes.Buffer
	printChatHelp(newWriter(&stdout, &stderr))
	if !strings.Contains(stdout.String(), "--archived") {
		t.Error("bp chat help must advertise the archived shelf")
	}
	if !strings.Contains(stdout.String(), "archive the row") {
		t.Error("bp chat help must advertise the TUI archive key")
	}

	stdout.Reset()
	printChatLsHelp(newWriter(&stdout, &stderr))
	if !strings.Contains(stdout.String(), "--archived") {
		t.Error("bp chat ls help must document --archived")
	}
	// The word that keeps `a` from reading as "delete".
	if !strings.Contains(stdout.String(), "DISMISSAL") {
		t.Error("the shelf help must say archiving is dismissal, not deletion")
	}
}

// ── bp chat unarchive (the shelf's way BACK, t3w2 lifecycle residuals) ───────

// chatUnarchiveServer records the path+method of the flip it was asked for and
// answers with the refreshed session, so a test can prove WHICH verb went over
// the wire rather than merely that the command exited 0.
func chatUnarchiveServer(t *testing.T, gotPath, gotMethod *string) *httptest.Server {
	t.Helper()
	return httptest.NewServer(http.HandlerFunc(func(rw http.ResponseWriter, r *http.Request) {
		if serveDevelopmentMeta(rw, r) {
			return
		}
		*gotPath = r.URL.Path
		*gotMethod = r.Method
		if r.URL.Path != "/v1/chat/sessions/shelved-1/unarchive" {
			http.NotFound(rw, r)
			return
		}
		rw.Header().Set("Content-Type", "application/json")
		_, _ = rw.Write([]byte(`{"id":"shelved-1","title":"old work","status":"active"}`))
	}))
}

// TestChatUnarchivePostsTheVerb: the door is two-way from a pipe. Before this
// verb existed, `a` in the TUI could shelve a row and NOTHING outside a terminal
// could put it back — the dismissal was permanent for every script.
func TestChatUnarchivePostsTheVerb(t *testing.T) {
	var path, method string
	srv := chatUnarchiveServer(t, &path, &method)
	defer srv.Close()

	var stdout, stderr bytes.Buffer
	code := runChat(newWriter(&stdout, &stderr), globals{},
		manifest.Context{Server: srv.URL, Token: "tok"}, []string{"unarchive", "shelved-1"})
	if code != exitOK {
		t.Fatalf("exit = %d, want %d (stderr %q)", code, exitOK, stderr.String())
	}
	if method != http.MethodPost || path != "/v1/chat/sessions/shelved-1/unarchive" {
		t.Errorf("server saw %s %s, want POST /v1/chat/sessions/shelved-1/unarchive", method, path)
	}
	// The confirmation names the row: "unarchived" alone leaves the operator
	// checking `ls --archived` to find out whether the right session moved.
	if !strings.Contains(stdout.String(), "unarchived shelved-1") ||
		!strings.Contains(stdout.String(), "old work") {
		t.Errorf("the confirmation must name the session, got %q", stdout.String())
	}
}

// TestChatUnarchiveJSONEmitsTheSession: `-o json` is the scripting contract —
// the refreshed wire row, under `session`.
func TestChatUnarchiveJSONEmitsTheSession(t *testing.T) {
	var path, method string
	srv := chatUnarchiveServer(t, &path, &method)
	defer srv.Close()

	var stdout, stderr bytes.Buffer
	w := newWriter(&stdout, &stderr)
	w.output = "json"
	if code := runChatUnarchive(w, globals{}, manifest.Context{Server: srv.URL, Token: "tok"},
		[]string{"shelved-1"}); code != exitOK {
		t.Fatalf("exit = %d, want %d (stderr %q)", code, exitOK, stderr.String())
	}
	var got struct {
		Session struct {
			ID    string `json:"id"`
			Title string `json:"title"`
		} `json:"session"`
	}
	if err := json.Unmarshal(stdout.Bytes(), &got); err != nil {
		t.Fatalf("-o json is not JSON (%v): %q", err, stdout.String())
	}
	if got.Session.ID != "shelved-1" || got.Session.Title != "old work" {
		t.Errorf("-o json must carry the refreshed session, got %+v", got.Session)
	}
}

// TestChatUnarchiveNeedsExactlyOneID: a lifecycle write takes one id — a batch
// that half-succeeds leaves the caller guessing which rows moved.
func TestChatUnarchiveNeedsExactlyOneID(t *testing.T) {
	for name, args := range map[string][]string{
		"no id":   {"unarchive"},
		"two ids": {"unarchive", "a", "b"},
	} {
		var stdout, stderr bytes.Buffer
		code := runChat(newWriter(&stdout, &stderr), globals{},
			manifest.Context{Server: "http://127.0.0.1:1", Token: "tok"}, args)
		if code != exitUsage {
			t.Errorf("%s: exit = %d, want %d", name, code, exitUsage)
		}
		if !strings.Contains(stderr.String(), "exactly one session id") {
			t.Errorf("%s: the refusal must say why, got %q", name, stderr.String())
		}
	}
}

// TestChatUnarchiveHelpIsReachable: `-h` must answer BEFORE the id check, and it
// must say archiving is dismissal — the word that keeps "unarchive" from reading
// as "restart the session".
func TestChatUnarchiveHelpIsReachable(t *testing.T) {
	var stdout, stderr bytes.Buffer
	if code := runChat(newWriter(&stdout, &stderr), globals{help: true},
		manifest.Context{}, []string{"unarchive"}); code != exitOK {
		t.Fatalf("help exit = %d, want %d", code, exitOK)
	}
	if !strings.Contains(stdout.String(), "usage: bp chat unarchive") {
		t.Fatalf("help missing its usage line: %q", stdout.String())
	}
	if !strings.Contains(stdout.String(), "DISMISSAL") {
		t.Error("the unarchive help must say archiving is dismissal, not a lifecycle restart")
	}
	// And the top-level help advertises the verb at all — an unadvertised verb
	// is one nobody finds.
	stdout.Reset()
	printChatHelp(newWriter(&stdout, &stderr))
	if !strings.Contains(stdout.String(), "bp chat unarchive") {
		t.Error("bp chat help must advertise the unarchive verb")
	}
}
