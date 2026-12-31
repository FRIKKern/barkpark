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

// A tunnel gives a production server a local address. The address then says
// nothing, but the server still calls itself "prod" or "production". The
// commands from the manifest ask on that name. The write commands bp has built
// in must ask on it too.

// namedLocalServer answers on a local address as a server with the given name,
// or as one that sends no manifest when the name is empty. meta is its answer to
// /v1/meta. The rest goes to inner.
type namedLocalServer struct {
	srv    *httptest.Server
	url    string
	writes atomic.Int64 // requests sent to change something
	asked  atomic.Int64 // requests for the manifest
}

func newNamedLocalServer(t *testing.T, name, meta string, inner http.Handler) *namedLocalServer {
	t.Helper()
	raw, err := os.ReadFile(fullManifest)
	if err != nil {
		t.Fatal(err)
	}
	var doc map[string]any
	if err := json.Unmarshal(raw, &doc); err != nil {
		t.Fatal(err)
	}
	doc["server"].(map[string]any)["name"] = name
	page, err := json.Marshal(doc)
	if err != nil {
		t.Fatal(err)
	}
	s := &namedLocalServer{}
	s.srv = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case manifest.CapabilitiesPath:
			s.asked.Add(1)
			if name == "" {
				http.NotFound(w, r)
				return
			}
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write(page)
			return
		case "/v1/meta":
			_, _ = io.WriteString(w, meta)
			return
		}
		if r.Method != http.MethodGet {
			s.writes.Add(1)
		}
		inner.ServeHTTP(w, r)
	}))
	t.Cleanup(s.srv.Close)
	s.url = s.srv.URL
	return s
}

type guardedWrite struct {
	inner http.Handler
	run   func(*writer, globals, manifest.Context, []string) int
	tail  []string
	exit  int // when nobody confirmed
}

// builtinGuardedWrites are the built-in writes that ask before they write.
func builtinGuardedWrites(t *testing.T) map[string]guardedWrite {
	t.Helper()
	dir := t.TempDir()
	rows := filepath.Join(dir, "rows.ndjson")
	if err := os.WriteFile(rows, []byte(`{"_id":"post-1","_type":"post","title":"Synthetic"}`+"\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	pictures := []string{filepath.Join(dir, "one.png"), filepath.Join(dir, "two.png")}
	for _, p := range pictures {
		if err := os.WriteFile(p, []byte("synthetic"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	schemas := filepath.Join(dir, "schemas")
	if err := os.Mkdir(schemas, 0o755); err != nil {
		t.Fatal(err)
	}
	writeSyncFile(t, schemas, "post", syncSchema("post", "title"))

	docs := newDocFakeServer(t, map[string]string{docDiffPubPath: docDupSource}).srv.Config.Handler
	mint := http.HandlerFunc(mintAnswers)
	return map[string]guardedWrite{
		"import":        {inner: newImportFakeServer(t).srv.Config.Handler, run: runImport, tail: []string{rows, "--no-resume"}, exit: exitUsage},
		"schema push":   {inner: newSyncFakeServer(t).srv.Config.Handler, run: runSchemaPush, tail: []string{schemas}, exit: exitUsage},
		"media upload":  {inner: http.NotFoundHandler(), run: runMediaUploadBatch, tail: pictures, exit: exitUsage},
		"doc duplicate": {inner: docs, run: runDocDuplicate, tail: []string{"post", "p1"}, exit: exitUsage},
		"task create":   {inner: docs, run: runTaskCreate, tail: []string{"A synthetic task"}, exit: exitGeneric},

		"task next --frontier": {inner: frontierBoard(t), run: runRegisteredTaskNext, tail: []string{"worker-1", "--frontier"}, exit: exitUsage},
		"tinker mutate":        {inner: http.HandlerFunc(tinkerAnswers), run: tinkerTyping(tinkerMutateLine), exit: exitUsage},

		"cmux dispatch --claim":      {inner: twoTaskBoard(t), run: cmuxHere(true, new(int)), tail: []string{"dispatch", "--claim"}, exit: exitUsage},
		"chat unarchive":             {inner: mint, run: runChat, tail: []string{"unarchive", "shelved-1"}, exit: exitUsage},
		"token create --permissions": {inner: mint, run: runRegisteredTokenCreate, tail: []string{"site", "--permissions", "read"}, exit: exitUsage},
		"instance admin-token":       {inner: mint, run: runInstanceSignedIn, tail: []string{"admin-token", "inst-1", "--reveal"}, exit: exitUsage},
		"instance studio-token":      {inner: mint, run: runInstanceSignedIn, tail: []string{"studio-token", "--workspace", "acme"}, exit: exitUsage},
		"vercel quick-setup":         {inner: mint, run: runVercelWithToken, tail: []string{"quick-setup", "--site", "acme", "--seed", rows, "--no-deploy"}, exit: exitUsage},
	}
}

// runGuardedWrite runs the command as `bp -s <url>` does.
func runGuardedWrite(t *testing.T, c guardedWrite, s *namedLocalServer, yes bool) (code int, said string) {
	t.Helper()
	isolatedEnv(t)
	clearBarkparkEnv(t)
	resetManifestMemo()
	ctx := manifest.Context{Server: s.url, Token: "synthetic", Workspace: "ws", Project: "proj", Dataset: "production"}
	var so, se strings.Builder
	code = c.run(newWriter(&so, &se), globals{server: s.url, yes: yes}, ctx, c.tail)
	return code, so.String() + se.String()
}

func TestBuiltinWritesAskALocalServerNamedProduction(t *testing.T) {
	for _, name := range []string{"prod", "Production"} {
		for command, c := range builtinGuardedWrites(t) {
			t.Run(command+" on "+name, func(t *testing.T) {
				s := newNamedLocalServer(t, name, `{}`, c.inner)
				code, said := runGuardedWrite(t, c, s, false)
				if code != c.exit || s.writes.Load() != 0 || !strings.Contains(said, "re-run with --yes") {
					t.Errorf("without --yes: exit %d, %d writes; want %d and none\n%s", code, s.writes.Load(), c.exit, said)
				}

				// --yes answers it, and then the name is not looked up.
				s = newNamedLocalServer(t, name, `{}`, c.inner)
				_, said = runGuardedWrite(t, c, s, true)
				if s.writes.Load() == 0 || s.asked.Load() != 0 || strings.Contains(said, "needs confirmation") {
					t.Errorf("with --yes: %d writes, asked for the name %d times; want a write and 0\n%s", s.writes.Load(), s.asked.Load(), said)
				}
			})
		}
	}
}

// A fresh production:false settles the question regardless of the manifest.
func TestBuiltinWritesDoNotAskOtherLocalServers(t *testing.T) {
	for _, server := range []struct{ name, meta string }{
		{"barkpark", `{"production":false}`},
		{"production", `{"production":false}`},
		{"", `{"production":false}`},
	} {
		for command, c := range builtinGuardedWrites(t) {
			t.Run(command+" on "+server.name, func(t *testing.T) {
				s := newNamedLocalServer(t, server.name, server.meta, c.inner)
				if _, said := runGuardedWrite(t, c, s, false); s.writes.Load() == 0 || strings.Contains(said, "needs confirmation") {
					t.Errorf("%d writes; want a write and no question\n%s", s.writes.Load(), said)
				}
			})
		}
	}
}

// Test servers for unrelated writes explicitly identify as development.
// Leave requests redirected here from nonlocal test addresses alone.
func serveDevelopmentMeta(w http.ResponseWriter, r *http.Request) bool {
	if r.Method != http.MethodGet || r.URL.Path != "/v1/meta" || !isLocalHost("http://"+r.Host) {
		return false
	}
	_, _ = io.WriteString(w, `{"production":false}`)
	return true
}

// A server that is not local asks by its address alone: bp does not fetch the
// manifest to find out.
func TestBuiltinWritesAskByTheAddressFirst(t *testing.T) {
	for command, c := range builtinGuardedWrites(t) {
		t.Run(command, func(t *testing.T) {
			s := newNamedLocalServer(t, "barkpark", `{}`, c.inner)
			dialAllTo(t, &docFakeServer{srv: s.srv})
			s.url = "http://cms.example.test"
			code, said := runGuardedWrite(t, c, s, false)
			if code != c.exit || s.writes.Load() != 0 || s.asked.Load() != 0 || !strings.Contains(said, "re-run with --yes") {
				t.Errorf("exit %d, %d writes, asked for the name %d times; want %d, none and 0\n%s", code, s.writes.Load(), s.asked.Load(), c.exit, said)
			}
		})
	}
}
