package cli

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

func localWriteEnv(t *testing.T) {
	t.Helper()
	t.Setenv("HOME", t.TempDir())
	isolatedEnv(t)
	clearBarkparkEnv(t)
	pipeStdin(t, "")
	resetManifestMemo()
	t.Cleanup(resetManifestMemo)
}

// Keep the address and token while changing the server behind the tunnel.
func TestLocalWriteFreshTarget(t *testing.T) {
	localWriteEnv(t)
	dev := newNamedLocalServer(t, "development", `{"production":false}`, http.NotFoundHandler())
	prod := newNamedLocalServer(t, "production", `{"production":true}`, http.HandlerFunc(mintAnswers))
	var switched atomic.Bool
	tunnel := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if switched.Load() {
			prod.srv.Config.Handler.ServeHTTP(w, r)
			return
		}
		dev.srv.Config.Handler.ServeHTTP(w, r)
	}))
	defer tunnel.Close()
	ctx := manifest.Context{Server: tunnel.URL, Token: "synthetic", Dataset: "production"}
	g := globals{server: ctx.Server}
	m, err := loadManifest(g, ctx)
	if err != nil || m.Server.Name != "development" {
		t.Fatalf("load development manifest: %v", err)
	}
	cache := manifest.NewCacheWithTTL("", manifest.DefaultManifestTTL)
	if _, ok := cache.LoadFresh(manifest.CacheKey(ctx.Server, ctx.Token)); !ok {
		t.Fatal("expected a fresh development manifest on disk")
	}
	switched.Store(true)
	var se strings.Builder
	out := newWriter(io.Discard, &se)
	check := func(name string, code int) {
		t.Helper()
		if code != 2 || prod.writes.Load() != 0 || !strings.Contains(se.String(), "needs confirmation") {
			t.Errorf("%s: exit %d, writes %d, want 2 and none: %s", name, code, prod.writes.Load(), se.String())
		}
		se.Reset()
	}
	check("manifest", runCommand(out, g, ctx, m, stdinNoticeDocCreate(), []string{"paper"}))
	check("memo", runChatUnarchive(out, g, ctx, []string{"s1"}))
	resetManifestMemo()
	check("disk", runChatUnarchive(out, g, ctx, []string{"s1"}))
}

func TestLocalWriteScript(t *testing.T) {
	for _, tc := range []struct {
		name, meta string
		unknown    bool
	}{
		{"no reply", "", true},
		{"invalid", "<html>", true},
		{"missing flag", "{}", true},
		{"wrong type", `{"production":"false"}`, true},
		{"production", `{"production":true}`, false},
		{"development", `{"production":false}`, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			localWriteEnv(t)
			var writes atomic.Int64
			s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				switch r.URL.Path {
				case manifest.CapabilitiesPath:
					http.NotFound(w, r)
				case "/v1/meta":
					if tc.meta == "" {
						panic(http.ErrAbortHandler)
					}
					_, _ = io.WriteString(w, tc.meta)
				default:
					if r.Method != http.MethodGet {
						writes.Add(1)
					}
					mintAnswers(w, r)
				}
			}))
			defer s.Close()
			ctx := manifest.Context{Server: s.URL, Token: "synthetic"}
			var se strings.Builder
			run := func(yes bool) int {
				se.Reset()
				return runChatUnarchive(newWriter(io.Discard, &se), globals{server: s.URL, yes: yes}, ctx, []string{"s1"})
			}
			code := run(false)
			if tc.name == "development" {
				if code != 0 || writes.Load() != 1 || strings.Contains(se.String(), "confirmation") {
					t.Errorf("development: exit %d, writes %d: %s", code, writes.Load(), se.String())
				}
				return
			}
			if code != 2 || writes.Load() != 0 || !strings.Contains(se.String(), "re-run with --yes") ||
				(tc.unknown && !strings.Contains(se.String(), "target not confirmed")) {
				t.Errorf("script: exit %d, writes %d, want 2 and none: %s", code, writes.Load(), se.String())
			}
			writes.Store(0)
			if code := run(true); code != 0 || writes.Load() != 1 {
				t.Errorf("confirmed: exit %d, writes %d: %s", code, writes.Load(), se.String())
			}
		})
	}
}

func TestLocalWriteBatch(t *testing.T) {
	for _, tc := range []struct {
		name, first string
		code, panes int
	}{
		{"unknown", "{}", 2, 0},
		{"production", `{"production":true}`, 2, 0},
		{"development", `{"production":false}`, 0, 2},
	} {
		t.Run(tc.name, func(t *testing.T) {
			localWriteEnv(t)
			var probes, claims atomic.Int64
			board := twoTaskBoard(t)
			s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				switch r.URL.Path {
				case manifest.CapabilitiesPath:
					http.NotFound(w, r)
				case "/v1/meta":
					reply := tc.first
					if probes.Add(1) > 1 {
						reply = `{"production":false}`
					}
					_, _ = io.WriteString(w, reply)
				default:
					if strings.HasSuffix(r.URL.Path, "/claim") {
						if probes.Load() != 1 {
							t.Error("claim without a single prior decision")
						}
						claims.Add(1)
					}
					board.ServeHTTP(w, r)
				}
			}))
			defer s.Close()
			panes := 0
			code := cmuxHere(true, &panes)(newWriter(io.Discard, io.Discard), globals{server: s.URL},
				dispatchCtx(s.URL), []string{"dispatch", "--claim"})
			if code != tc.code || probes.Load() != 1 || claims.Load() != int64(tc.panes) || panes != tc.panes {
				t.Errorf("exit %d, probes %d, claims %d, panes %d", code, probes.Load(), claims.Load(), panes)
			}
		})
	}
}

func TestLocalWriteDeleteMany(t *testing.T) {
	for _, tc := range []struct {
		name, first string
		code        int
		deletes     int64
	}{
		{"unknown", "{}", 2, 0},
		{"production", `{"production":true}`, 2, 0},
		{"development", `{"production":false}`, 0, 2},
	} {
		t.Run(tc.name, func(t *testing.T) {
			localWriteEnv(t)
			checkLocalDeleteMany(t, tc.first, tc.code, tc.deletes, 0)
		})
	}
}

func checkLocalDeleteMany(t *testing.T, first string, wantCode int, wantDeletes int64, wantQuestions int) {
	t.Helper()
	var probes, deletes atomic.Int64
	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case manifest.CapabilitiesPath:
			_, _ = io.WriteString(w, strings.Replace(docDeleteManyManifestJSON, "http://replaced", "http://"+r.Host, 1))
		case "/v1/meta":
			reply := first
			if probes.Add(1) > 1 {
				reply = `{"production":true}`
			}
			_, _ = io.WriteString(w, reply)
		default:
			var batch struct {
				Mutations []struct{ Delete struct{ ID string } }
			}
			if r.Method != http.MethodPost || json.NewDecoder(r.Body).Decode(&batch) != nil || len(batch.Mutations) != 1 {
				t.Errorf("unexpected request: %s %s", r.Method, r.URL.Path)
				http.NotFound(w, r)
				return
			}
			id := batch.Mutations[0].Delete.ID
			n := deletes.Add(1)
			if probes.Load() != 1 || n > 2 || id != []string{"a", "b"}[n-1] {
				t.Errorf("delete %d: id %q after %d probes", n, id, probes.Load())
			}
			_, _ = io.WriteString(w, `{"transactionId":"t","results":[{"id":"`+id+`","operation":"delete"}]}`)
		}
	}))
	defer s.Close()
	ctx := manifest.Context{Server: s.URL, Token: "synthetic", Workspace: "acme", Project: "site", Dataset: "production",
		WorkspaceExplicit: true, ProjectExplicit: true}
	var se strings.Builder
	code := runDocDeleteMany(newWriter(io.Discard, &se), globals{server: s.URL}, ctx, []string{"post", "a", "b"})
	questions := strings.Count(se.String(), "Continue?")
	if code != wantCode || probes.Load() != 1 || deletes.Load() != wantDeletes || questions != wantQuestions {
		t.Errorf("exit %d, probes %d, deletes %d, questions %d: %s", code, probes.Load(), deletes.Load(), questions, se.String())
	}
}

func TestDispatchOneLookup(t *testing.T) {
	localWriteEnv(t)
	s := newNamedLocalServer(t, "production", `{"production":true}`, twoTaskBoard(t))
	look, spawn := cmuxLookPath, cmuxSpawn
	t.Cleanup(func() { cmuxLookPath, cmuxSpawn = look, spawn })
	lookups, panes := 0, 0
	cmuxLookPath = func() (string, bool) {
		lookups++
		return "/fake/cmux", lookups > 1
	}
	cmuxSpawn = func(string, string, string) error { panes++; return nil }
	var so strings.Builder
	code := runCmuxDispatchCommand(newWriter(&so, io.Discard), globals{server: s.url}, dispatchCtx(s.url), []string{"--claim"})
	if code != 0 || lookups != 1 || s.writes.Load() != 0 || panes != 0 || !strings.Contains(so.String(), "dry-run") {
		t.Fatalf("exit %d, lookups %d, claims %d, panes %d", code, lookups, s.writes.Load(), panes)
	}
}
