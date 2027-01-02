package cli

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// `bp … -o json > out.json` leaves one error body in the file also when bp
// refuses before the command itself has started. Without -o json the output is
// what it was: nothing on stdout, the text on stderr.

// oneErrorBody reads stdout as exactly one JSON document and returns its
// message.
func oneErrorBody(t *testing.T, stdout string) (code, message string) {
	t.Helper()
	dec := json.NewDecoder(strings.NewReader(stdout))
	var body struct {
		OK    *bool `json:"ok"`
		Error struct {
			Code    string `json:"code"`
			Message string `json:"message"`
		} `json:"error"`
	}
	if err := dec.Decode(&body); err != nil {
		t.Fatalf("stdout is not a JSON document (%v): %q", err, stdout)
	}
	var second any
	if err := dec.Decode(&second); err != io.EOF {
		t.Errorf("there is more than one document on stdout: %q", stdout)
	}
	if body.OK == nil || *body.OK || body.Error.Code == "" || body.Error.Message == "" {
		t.Errorf("the body is not {ok:false, error:{code, message}}: %q", stdout)
	}
	return body.Error.Code, body.Error.Message
}

// earlyErrorHome gives a test its own config, cache and working directory.
func earlyErrorHome(t *testing.T) string {
	t.Helper()
	manifestFile, err := filepath.Abs(fullManifest)
	if err != nil {
		t.Fatal(err)
	}
	isolatedEnv(t)
	clearBarkparkEnv(t)
	t.Setenv("BARKPARK_MANIFEST", manifestFile)
	dir := t.TempDir()
	t.Chdir(dir)
	return dir
}

func TestEarlyErrorsWithJSONGiveOneBody(t *testing.T) {
	for _, tc := range []struct {
		name     string
		args     []string
		repoFile string
		exit     int
		says     string // in the body, and on stderr without -o json
	}{
		{name: "a bad flag value", args: []string{"doc", "ls", "post", "--limit", "abc"}, exit: exitUsage, says: `invalid --limit "abc"`},
		{name: "a flag without its value", args: []string{"doc", "ls", "post", "--limit"}, exit: exitUsage, says: `flag "--limit" needs a value`},
		{name: "a value on a switch", args: []string{"doc", "ls", "post", "--yes=false"}, exit: exitUsage, says: `flag "--yes" takes no value`},
		{name: "a repo file with a token", args: []string{"doc", "ls", "post"}, repoFile: `{"server":"http://localhost:4000","token":"synthetic"}`, exit: exitUsage, says: "token"},
		{name: "a repo file that does not parse", args: []string{"doc", "ls", "post"}, repoFile: `{`, exit: exitUsage, says: ".barkpark.json"},
		{name: "a manifest that cannot be read", args: []string{"doc", "ls", "post", "--manifest", "missing.json"}, exit: exitGeneric, says: "missing.json"},
		{name: "capabilities without a manifest", args: []string{"capabilities", "--manifest", "missing.json"}, exit: exitGeneric, says: "missing.json"},
		{name: "several deletes without a manifest", args: []string{"doc", "delete", "post", "p1", "p2", "--manifest", "missing.json"}, exit: exitGeneric, says: "missing.json"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			dir := earlyErrorHome(t)
			if tc.repoFile != "" {
				writeRepoFile(t, dir, tc.repoFile)
			}

			plainOut, plainErr, code := captureExecuteArgv(t, tc.args...)
			if code != tc.exit || plainOut != "" || !strings.Contains(plainErr, tc.says) {
				t.Errorf("without -o json: exit %d, stdout %q, stderr %q; want %d, nothing and %q", code, plainOut, plainErr, tc.exit, tc.says)
			}

			// Before the command, after it, and as --json. After it, a flag that
			// lacks its value is still followed by -o json.
			for _, args := range [][]string{
				append([]string{"-o", "json"}, tc.args...),
				append(append([]string{}, tc.args...), "-o", "json"),
				append(append([]string{}, tc.args...), "--output=json"),
				append(append([]string{}, tc.args...), "--json"),
			} {
				stdout, stderr, code := captureExecuteArgv(t, args...)
				if code != tc.exit {
					t.Errorf("%v: exit %d, want %d as without -o json", args, code, tc.exit)
				}
				if _, message := oneErrorBody(t, stdout); !strings.Contains(message, tc.says) {
					t.Errorf("%v: the body says %q, want %q", args, message, tc.says)
				}
				if strings.Contains(stderr, tc.says) || strings.Contains(stderr, "usage:") {
					t.Errorf("%v: the refusal is also on stderr: %q", args, stderr)
				}
			}
		})
	}
}

// A command line that names no command, or a noun without a verb, is refused
// with exit 2. The page about it stays on stderr when nobody asked for JSON.
func TestIncompleteCommandWithJSONGivesOneBody(t *testing.T) {
	earlyErrorHome(t)
	for _, args := range [][]string{{}, {"doc"}} {
		stdout, stderr, code := captureExecuteArgv(t, append(append([]string{}, args...), "--no-color")...)
		if code != exitUsage || stdout != "" || !strings.Contains(stderr, "usage:") {
			t.Errorf("%v: exit %d, stdout %q, stderr %q; want %d and a page on stderr", args, code, stdout, stderr, exitUsage)
		}
		stdout, stderr, code = captureExecuteArgv(t, append(append([]string{}, args...), "-o", "json")...)
		if code != exitUsage || strings.Contains(stderr, "usage:") {
			t.Errorf("%v -o json: exit %d, stderr %q; want %d and no page", args, code, stderr, exitUsage)
		}
		oneErrorBody(t, stdout)
	}
}

// JSON was asked for only by the word itself: not by a value that looks like
// it, and not by what comes after "--".
func TestEarlyErrorWithoutAskingForJSON(t *testing.T) {
	earlyErrorHome(t)
	for _, args := range [][]string{
		{"doc", "ls", "post", "--limit", "abc", "--", "-o", "json"},
		{"doc", "ls", "post", "--limit", "abc", "-o", "table"},
		{"-o", "json", "doc", "ls", "post", "--limit", "abc", "-o", "table"},
		{"doc", "ls", "post", "-json"},
	} {
		stdout, stderr, code := captureExecuteArgv(t, args...)
		if code != exitUsage || stdout != "" || stderr == "" {
			t.Errorf("%v: exit %d, stdout %q, stderr %q; want %d and only text on stderr", args, code, stdout, stderr, exitUsage)
		}
	}
}

// The write guard, for every command that asks. Nothing is written, and the
// refusal has the exit code it has without -o json.
func TestWriteGuardWithJSONGivesOneBody(t *testing.T) {
	var writes atomic.Int64
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet {
			writes.Add(1)
		}
		w.WriteHeader(http.StatusNotFound)
	}))
	defer server.Close()
	m := loadFixtureManifest(t)
	m.Server.Name = "production"
	ctx := manifest.Context{Server: server.URL, Token: "synthetic", Workspace: "default", Project: "default", Dataset: "production"}
	del, ok := m.Tree().Lookup("doc", "delete")
	if !ok {
		t.Fatal("the fixture has no doc delete")
	}

	for name, run := range map[string]func(out *writer, g globals) int{
		"one delete": func(out *writer, g globals) int {
			return runCommand(out, g, ctx, m, *del, []string{"post", "p1"})
		},
		"several deletes": func(out *writer, g globals) int {
			return deleteDocsOneByOne(out, g, ctx, m, *del, []string{"post", "p1", "p2", "p3"})
		},
	} {
		t.Run(name, func(t *testing.T) {
			var so, se bytes.Buffer
			out := newWriter(&so, &se)
			out.applyGlobals(globals{})
			if code := run(out, globals{}); code != exitUsage || so.String() != "" ||
				!strings.Contains(se.String(), "bp: prod write to "+server.URL+" needs confirmation — re-run with --yes\naborted: prod write not confirmed\n") {
				t.Errorf("without -o json: exit %d, stdout %q, stderr %q", code, so.String(), se.String())
			}

			so.Reset()
			se.Reset()
			g := globals{output: "json", outputSet: true}
			out = newWriter(&so, &se)
			out.applyGlobals(g)
			if code := run(out, g); code != exitUsage {
				t.Errorf("-o json: exit %d, want %d", code, exitUsage)
			}
			if _, message := oneErrorBody(t, so.String()); !strings.Contains(message, "re-run with --yes") {
				t.Errorf("the body does not name --yes: %q", message)
			}
			if strings.Contains(se.String(), "aborted") || strings.Contains(se.String(), "needs confirmation") {
				t.Errorf("the refusal is also on stderr: %q", se.String())
			}
		})
	}
	if n := writes.Load(); n != 0 {
		t.Errorf("%d writes were sent without --yes", n)
	}
}

// `bp task create` refuses with exit 1, where the other commands use 2.
func TestTaskCreateGuardWithJSONGivesOneBody(t *testing.T) {
	s := newDocFakeServer(t, nil)
	dialAllTo(t, s)
	ctx := s.ctx()
	ctx.Server = "http://cms.example.test"

	for _, g := range []globals{{}, {output: "json", outputSet: true}} {
		var so, se bytes.Buffer
		out := newWriter(&so, &se)
		out.applyGlobals(g)
		if code := runTaskCreate(out, g, ctx, []string{"A synthetic task"}); code != exitGeneric || s.postCount() != 0 {
			t.Errorf("exit %d, %d writes; want %d and none", code, s.postCount(), exitGeneric)
		}
		const says = "prod write to http://cms.example.test needs confirmation — re-run with --yes"
		if !g.outputSet {
			if so.String() != "" || se.String() != "bp: "+says+"\n" {
				t.Errorf("without -o json: stdout %q, stderr %q", so.String(), se.String())
			}
			continue
		}
		if _, message := oneErrorBody(t, so.String()); message != says || se.String() != "" {
			t.Errorf("-o json: the body says %q, stderr %q", message, se.String())
		}
	}
}

// A destroy that nobody confirmed. The line that names what would be destroyed
// stays on stderr.
func TestDestroyGuardWithJSONGivesOneBody(t *testing.T) {
	stdin, isTTY := destroyStdin, destroyStdinIsTTY
	t.Cleanup(func() { destroyStdin, destroyStdinIsTTY = stdin, isTTY })
	ctx := manifest.Context{Server: "http://127.0.0.1:1", Workspace: "w", Project: "p", WorkspaceExplicit: true, ProjectExplicit: true}
	m := loadFixtureManifest(t)
	for _, tc := range []struct {
		terminal bool
		says     string
	}{
		{terminal: false, says: "re-run with --yes"},
		{terminal: true, says: "not confirmed"},
	} {
		destroyStdin = strings.NewReader("n\n")
		destroyStdinIsTTY = func(io.Reader) bool { return tc.terminal }
		var so, se bytes.Buffer
		g := globals{output: "json", outputSet: true}
		out := newWriter(&so, &se)
		out.applyGlobals(g)
		if confirmDestroy(out, g, ctx, m, manifest.Command{ID: "token.revoke"}, map[string]string{destroyTargets["token.revoke"].argName: "t1"}) {
			t.Fatal("the destroy was confirmed")
		}
		if _, message := oneErrorBody(t, so.String()); !strings.Contains(message, tc.says) {
			t.Errorf("terminal %v: the body says %q, want %q", tc.terminal, message, tc.says)
		}
		if !strings.Contains(se.String(), "about to destroy") {
			t.Errorf("stderr does not name what would be destroyed: %q", se.String())
		}
	}
}

func TestVercelGuardWithJSONGivesOneBody(t *testing.T) {
	s := newNamedLocalServer(t, "production", `{"production":true}`, http.NotFoundHandler())
	earlyErrorHome(t)
	stdout, stderr, exit := captureExecuteArgv(t, "vercel", "quick-setup", "--site", "sample",
		"--no-deploy", "-s", s.url, "--token", "synthetic", "-o", "json")
	if exit != exitUsage || s.writes.Load() != 0 || stderr != "" {
		t.Errorf("exit %d, %d writes, stderr %q; want exit 2, no writes and no stderr", exit, s.writes.Load(), stderr)
	}
	if code, msg := oneErrorBody(t, stdout); code != "usage" || !strings.Contains(msg, "re-run with --yes") {
		t.Errorf("want one usage refusal naming --yes, got %q", stdout)
	}
}

// The other commands that ask before they write to production, run as they are
// typed. With -o json the refusal is the one body on stdout. What else the
// command says on stderr is the same with and without it: nothing, except for
// the two that report as they go.
func TestOtherWriteGuardsWithJSONGiveOneBody(t *testing.T) {
	look, spawn, stdin := cmuxLookPath, cmuxSpawn, tinkerStdin
	t.Cleanup(func() { cmuxLookPath, cmuxSpawn, tinkerStdin = look, spawn, stdin })
	panes := 0
	cmuxLookPath = func() (string, bool) { return "/fake/cmux", true }
	cmuxSpawn = func(string, string, string) error { panes++; return nil }

	for _, tc := range []struct {
		args  []string
		inner http.Handler
		also  string // what the command says on stderr besides the refusal
	}{
		{args: []string{"chat", "unarchive", "shelved-1"}},
		{args: []string{"cmux", "dispatch", "--claim"}, inner: twoTaskBoard(t)},
		{args: []string{"instance", "admin-token", "inst-1", "--reveal"}},
		{args: []string{"instance", "studio-token", "--workspace", "acme"}},
		{args: []string{"task", "next", "worker-1", "--frontier"}, inner: frontierBoard(t)},
		{args: []string{"token", "create", "site", "--permissions", "read"}},
		{args: []string{"tinker"}, inner: http.HandlerFunc(tinkerAnswers), also: "tinker> "},
		{args: []string{"doc", "delete", "post", "p1", "p2"}, also: "stopped: p2 not tried"},
	} {
		t.Run(strings.Join(tc.args, " "), func(t *testing.T) {
			inner := tc.inner
			if inner == nil {
				inner = http.HandlerFunc(mintAnswers)
			}
			s := newNamedLocalServer(t, "production", `{"production":true}`, inner)
			earlyErrorHome(t)
			t.Setenv(CloudTokenEnv, "")
			// `instance admin-token` asks Cloud for the instance. Both are s.
			if err := SaveConfig(&Config{CloudURL: s.url, CloudToken: "synthetic"}); err != nil {
				t.Fatal(err)
			}
			run := func(more ...string) (stdout, stderr string, code int) {
				tinkerStdin = strings.NewReader(tinkerMutateLine + tinkerMutateLine)
				args := append(append([]string{}, tc.args...), "-s", s.url, "--token", "synthetic")
				return captureExecuteArgv(t, append(args, more...)...)
			}

			question := "prod write to " + s.url + " needs confirmation — re-run with --yes"
			plainOut, plainErr, code := run()
			before, after, refused := strings.Cut(plainErr, "bp: "+question+"\naborted: prod write not confirmed\n")
			rest := before + after
			if code != exitUsage || plainOut != "" || !refused || (tc.also == "" && rest != "") || !strings.Contains(rest, tc.also) {
				t.Errorf("without -o json: exit %d, stdout %q, stderr %q", code, plainOut, plainErr)
			}

			stdout, stderr, code := run("-o", "json")
			if code != exitUsage {
				t.Errorf("-o json: exit %d, want %d as without it", code, exitUsage)
			}
			if kind, message := oneErrorBody(t, stdout); kind != "usage" || message != question {
				t.Errorf("the body says %q, %q; want usage and %q", kind, message, question)
			}
			if stderr != rest {
				t.Errorf("-o json: stderr %q, want %q", stderr, rest)
			}
			if n := s.writes.Load(); n != 0 || panes != 0 {
				t.Errorf("%d writes and %d panes without --yes", n, panes)
			}
		})
	}
}
