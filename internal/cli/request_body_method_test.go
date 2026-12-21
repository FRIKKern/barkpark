package cli

import (
	"bytes"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// readOnlyRenderCmd mirrors the served `bulldocs.render`: a POST that takes a
// doc body and stores nothing, so it declares writes: false.
func readOnlyRenderCmd() manifest.Command {
	return manifest.Command{
		ID: "bulldocs.render", Noun: "bulldocs", Verb: "render",
		Writes: false, WritesDeclared: true,
		HTTP:  manifest.HTTP{Method: "POST", PathTemplate: "/v1/plugins/bulldocs/render"},
		Flags: []manifest.Flag{{Name: "file", Type: "file"}},
	}
}

// TestReadOnlyPostSendsBodyOnProdWithoutYes is the fail-first test for
// task-50676048afc6a313 (#25043). On unpatched main assembleBody returned no
// body for any `writes: false` command, so a read-only POST reached the server
// EMPTY — which is why bulldocs.render had to declare `writes: true` and pay
// for it with the prod --yes prompt. Here the target is prod (manifest server
// "prod"), no --yes is given, and stdin is not a TTY: the request must still
// go out, carrying the --file body verbatim.
func TestReadOnlyPostSendsBodyOnProdWithoutYes(t *testing.T) {
	const doc = `{"blocks":[{"type":"paragraph","text":"hi"}]}`
	path := filepath.Join(t.TempDir(), "doc.json")
	if err := os.WriteFile(path, []byte(doc), 0o600); err != nil {
		t.Fatal(err)
	}

	var hits int
	var gotMethod, gotBody string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits++
		gotMethod = r.Method
		b, _ := io.ReadAll(r.Body)
		gotBody = string(b)
		w.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(w, `{"html":"<p>hi</p>"}`)
	}))
	defer srv.Close()

	var stdout, stderr bytes.Buffer
	out := newWriter(&stdout, &stderr)
	g := globals{}
	out.applyGlobals(g)

	m := &manifest.Manifest{Server: manifest.Server{Name: "prod", BaseURL: srv.URL}}
	ctx := manifest.Context{Server: srv.URL}
	if !isProd(ctx, m) {
		t.Fatalf("fixture must look like prod so the write-guard would fire on a write")
	}

	code := runCommand(out, g, ctx, m, readOnlyRenderCmd(), []string{"--file", path})

	if code != exitOK {
		t.Fatalf("exit %d, want %d; stderr=%q", code, exitOK, stderr.String())
	}
	if hits != 1 {
		t.Fatalf("server hit %d times, want 1; stderr=%q", hits, stderr.String())
	}
	if gotMethod != "POST" {
		t.Errorf("method = %q, want POST", gotMethod)
	}
	if strings.TrimSpace(gotBody) != doc {
		t.Errorf("server received body %q, want the --file doc %q", gotBody, doc)
	}
	if strings.Contains(stderr.String(), "prod write") {
		t.Errorf("a read-only POST hit the prod write-guard: %q", stderr.String())
	}
}
