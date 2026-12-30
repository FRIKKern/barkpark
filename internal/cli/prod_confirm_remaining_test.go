package cli

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// Six more built-in writes ask before they write to production. The tests in
// prod_confirm_test.go run them with the others; what is special to them is here.

var remainingWrites = []string{
	"cmux dispatch --claim",
	"chat unarchive",
	"token create --permissions",
	"instance admin-token",
	"instance studio-token",
	"vercel quick-setup",
}

const mintedSecret = "minted-secret-DO-NOT-LEAK"

// twoTaskBoard answers with two ready tasks that can both be claimed.
func twoTaskBoard(t *testing.T) http.Handler {
	t.Helper()
	return nextFrontierServer(t, map[string]claimReply{
		"task-a": {body: `{"ok":true,"doc":{"claim":{"epoch":7}}}`},
		"task-b": {body: `{"ok":true,"doc":{"claim":{"epoch":8}}}`},
	}, nil).Config.Handler
}

// mintAnswers plays a server that says yes to every write. It also plays the
// Barkpark Cloud that `instance admin-token` asks for the instance, which is then
// at the same address.
func mintAnswers(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	switch {
	case strings.HasSuffix(r.URL.Path, "/credentials"):
		_, _ = io.WriteString(w, `{"admin_token":"`+cloudHeldSecret+`","url":"http://`+r.Host+`"}`)
	case r.URL.Path == "/v1/tokens/current":
		_, _ = io.WriteString(w, `{"token":{"id":"t-cloud","workspace":"acme"},"memberships":[]}`)
	case r.Method == http.MethodGet:
		_, _ = io.WriteString(w, `{"sessions":[]}`)
	case strings.HasSuffix(r.URL.Path, "/unarchive"):
		_, _ = io.WriteString(w, `{"id":"shelved-1","title":"old work"}`)
	default:
		_, _ = io.WriteString(w, `{"id":"id-1","token":"`+mintedSecret+`","permissions":["read"],"workspace":"acme"}`)
	}
}

// cmuxHere runs `bp cmux …` on a machine with or without cmux. Panes are counted,
// not opened.
func cmuxHere(installed bool, panes *int) func(*writer, globals, manifest.Context, []string) int {
	return func(out *writer, g globals, ctx manifest.Context, tail []string) int {
		look, spawn := cmuxLookPath, cmuxSpawn
		defer func() { cmuxLookPath, cmuxSpawn = look, spawn }()
		cmuxLookPath = func() (string, bool) { return "/fake/cmux", installed }
		cmuxSpawn = func(string, string, string) error { *panes++; return nil }
		return runCmux(out, g, ctx, tail)
	}
}

func runRegisteredTokenCreate(out *writer, g globals, ctx manifest.Context, tail []string) int {
	b, ok := lookupNounBuiltin("token", "create", g, tail)
	if !ok {
		return -1
	}
	return b.Run(out, g, ctx, tail)
}

// runInstanceSignedIn runs `bp instance …` signed in to a Cloud at ctx.Server.
func runInstanceSignedIn(out *writer, g globals, ctx manifest.Context, tail []string) int {
	if err := SaveConfig(&Config{CloudURL: ctx.Server, CloudToken: "synthetic"}); err != nil {
		out.errf("save config: %v", err)
		return -1
	}
	g.token = ctx.Token
	return runInstance(out, g, tail)
}

func runVercelWithToken(out *writer, g globals, ctx manifest.Context, tail []string) int {
	g.token = ctx.Token
	return runVercel(out, g, tail)
}

// runGuardedWriteAs is runGuardedWrite with an output format, and with what went
// to stdout told apart.
func runGuardedWriteAs(t *testing.T, output string, c guardedWrite, s *namedLocalServer, yes bool) (code int, stdout, said string) {
	t.Helper()
	var so strings.Builder
	run := c.run
	c.run = func(out *writer, g globals, ctx manifest.Context, tail []string) int {
		page := *out
		page.stdout, page.output = io.MultiWriter(out.stdout, &so), output
		return run(&page, g, ctx, tail)
	}
	code, said = runGuardedWrite(t, c, s, yes)
	return code, so.String(), said
}

// With no terminal the command says once how to go on, on stderr. Nothing goes to
// stdout, where a script reads the answer, and no key is shown. vercel quick-setup
// answers a script with one JSON object whatever happens, so it does here too.
func TestRemainingWritesRefuseOnStderrOnly(t *testing.T) {
	for _, command := range remainingWrites {
		for _, output := range []string{"table", "json"} {
			t.Run(command+" "+output, func(t *testing.T) {
				c := builtinGuardedWrites(t)[command]
				s := newNamedLocalServer(t, "production", `{}`, c.inner)
				code, stdout, said := runGuardedWriteAs(t, output, c, s, false)
				if code != exitUsage || s.writes.Load() != 0 || strings.Count(said, "needs confirmation") != 1 ||
					!strings.Contains(said, "aborted: prod write not confirmed") {
					t.Errorf("exit %d, %d writes; want %d, none and one refusal\n%s", code, s.writes.Load(), exitUsage, said)
				}
				if command == "vercel quick-setup" && output == "json" {
					var answer struct {
						OK    *bool `json:"ok"`
						Error struct {
							Message string `json:"message"`
						} `json:"error"`
					}
					if err := json.Unmarshal([]byte(stdout), &answer); err != nil || answer.OK == nil || *answer.OK || answer.Error.Message == "" {
						t.Errorf("stdout is not one JSON refusal (%v): %q", err, stdout)
					}
				} else if stdout != "" {
					t.Errorf("stdout = %q, want nothing", stdout)
				}
				if strings.Contains(stdout, "needs confirmation") {
					t.Errorf("the question is on stdout: %q", stdout)
				}
				for _, secret := range []string{"synthetic", cloudHeldSecret, mintedSecret} {
					if strings.Contains(said, secret) {
						t.Errorf("a key is shown (%s):\n%s", secret, said)
					}
				}
			})
		}
	}
}

// A command that will write nothing asks nothing, and does not look the server's
// name up: a read, a dry run, a command that is typed wrong.
func TestRemainingCommandsDoNotAskWhenNothingIsWritten(t *testing.T) {
	dry := func(run func(*writer, globals, manifest.Context, []string) int) func(*writer, globals, manifest.Context, []string) int {
		return func(out *writer, g globals, ctx manifest.Context, tail []string) int {
			g.dryRun = true
			return run(out, g, ctx, tail)
		}
	}
	mint := http.HandlerFunc(mintAnswers)
	panes := 0
	for name, c := range map[string]guardedWrite{
		"cmux dispatch":                  {twoTaskBoard(t), cmuxHere(true, &panes), []string{"dispatch"}, exitOK},
		"cmux dispatch dry run":          {twoTaskBoard(t), dry(cmuxHere(true, new(int))), []string{"dispatch", "--claim"}, exitOK},
		"cmux dispatch without cmux":     {twoTaskBoard(t), cmuxHere(false, new(int)), []string{"dispatch", "--claim"}, exitOK},
		"cmux dispatch bad flag":         {twoTaskBoard(t), cmuxHere(true, new(int)), []string{"dispatch", "--claim", "--max", "x"}, exitUsage},
		"chat ls":                        {mint, runChat, []string{"ls"}, exitOK},
		"chat unarchive without an id":   {mint, runChat, []string{"unarchive"}, exitUsage},
		"token create dry run":           {mint, dry(runRegisteredTokenCreate), []string{"site", "--permissions", "read"}, exitOK},
		"token create without a label":   {mint, runRegisteredTokenCreate, []string{"--permissions", "read"}, exitUsage},
		"admin-token with no sink":       {mint, runInstanceSignedIn, []string{"admin-token", "inst-1"}, exitUsage},
		"studio-token with no workspace": {mint, runInstanceSignedIn, []string{"studio-token"}, exitUsage},
		"vercel without a site":          {mint, runVercelWithToken, []string{"quick-setup", "--no-deploy"}, exitUsage},
		"vercel static":                  {mint, runVercelWithToken, []string{"quick-setup", "--static", "/no/such/static/path"}, exitGeneric},
	} {
		t.Run(name, func(t *testing.T) {
			s := newNamedLocalServer(t, "production", `{}`, c.inner)
			code, said := runGuardedWrite(t, c, s, false)
			if code != c.exit || s.writes.Load() != 0 || s.asked.Load() != 0 || strings.Contains(said, "needs confirmation") {
				t.Errorf("exit %d, %d writes, asked for the name %d times; want %d, none and 0\n%s",
					code, s.writes.Load(), s.asked.Load(), c.exit, said)
			}
			if name == "cmux dispatch" && panes != 2 {
				t.Errorf("opened %d panes, want 2", panes)
			}
		})
	}
}

// `instance admin-token` writes to the instance that Cloud names, whatever server
// bp points at. So the question is about the instance, and it comes before the
// instance is sent anything.
func TestInstanceAdminTokenAsksAboutTheInstance(t *testing.T) {
	for _, tc := range []struct {
		name, instance, pointsAt string
		asks                     bool
	}{
		{"the instance is production", "production", "http://localhost:4000", true},
		{"only the server bp points at is", "barkpark", "http://cms.example.test", false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			isolatedEnv(t)
			clearBarkparkEnv(t)
			t.Setenv(CloudTokenEnv, "")
			resetManifestMemo()
			var sent atomic.Int64
			meta := `{"production":false}`
			if tc.asks {
				meta = `{"production":true}`
			}
			instance := newNamedLocalServer(t, tc.instance, meta, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				sent.Add(1)
				mintAnswers(w, r)
			}))
			cloud := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
				_, _ = io.WriteString(w, `{"admin_token":"`+cloudHeldSecret+`","url":"`+instance.url+`"}`)
			}))
			defer cloud.Close()
			if err := SaveConfig(&Config{CloudURL: cloud.URL, CloudToken: "synthetic"}); err != nil {
				t.Fatal(err)
			}
			path := filepath.Join(t.TempDir(), "admin.token")

			var so, se strings.Builder
			code := runInstance(newWriter(&so, &se), globals{server: tc.pointsAt, token: "synthetic"},
				[]string{"admin-token", "inst-1", "--out", path})
			_, statErr := os.Stat(path)
			if !tc.asks {
				if code != exitOK || instance.writes.Load() != 1 || statErr != nil || strings.Contains(se.String(), "needs confirmation") {
					t.Errorf("exit %d, %d writes, file %v; want 0, one and a file\n%s%s", code, instance.writes.Load(), statErr, so.String(), se.String())
				}
				return
			}
			if code != exitUsage || sent.Load() != 0 || !strings.Contains(se.String(), "prod write to "+instance.url+" needs confirmation") {
				t.Errorf("exit %d, %d requests; want %d, none and the instance's address\n%s%s", code, sent.Load(), exitUsage, so.String(), se.String())
			}
			if !os.IsNotExist(statErr) {
				t.Errorf("a refused mint left %s behind (%v)", path, statErr)
			}
		})
	}
}
