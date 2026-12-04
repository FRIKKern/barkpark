package cli

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

const docDeleteManyManifestJSON = `{
  "manifest_version": "1",
  "etag": "test",
  "server": {"name": "test", "base_url": "http://replaced"},
  "nouns": [{"name": "doc", "summary": "Documents."}],
  "commands": [
    {"id":"doc.delete","noun":"doc","verb":"delete","summary":"Delete a document.",
     "http":{"method":"POST","path_template":"/v1/data/mutate/:dataset"},
     "auth_tier":"write",
     "args":[{"name":"type","required":true,"type":"string","summary":"Document type."},
             {"name":"id","required":true,"type":"string","summary":"Document id."}],
     "flags":[],
     "writes":true,"batch":false,"paginated":false,"dry_run":false,
     "default_output":"minimal","scoped_prefix":"/w/:workspace_slug/p/:project_slug",
     "mutation_op":"delete"}
  ]
}`

// docDeleteManyHarness is a fake instance that records the id of every
// delete mutation it receives and refuses the ids in refuse.
type docDeleteManyHarness struct {
	t       *testing.T
	ctx     manifest.Context
	path    string
	refuse  map[string]bool
	deletes []string
}

func newDocDeleteManyHarness(t *testing.T, refuse ...string) *docDeleteManyHarness {
	t.Helper()
	h := &docDeleteManyHarness{t: t, refuse: map[string]bool{}}
	for _, id := range refuse {
		h.refuse[id] = true
	}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		var batch struct {
			Mutations []struct {
				Delete struct {
					ID   string `json:"id"`
					Type string `json:"type"`
				} `json:"delete"`
			} `json:"mutations"`
		}
		_ = json.Unmarshal(body, &batch)
		w.Header().Set("Content-Type", "application/json")
		if r.Method != http.MethodPost || len(batch.Mutations) != 1 {
			w.WriteHeader(http.StatusBadRequest)
			_, _ = w.Write([]byte(`{"error":{"code":"bad_request","message":"unexpected request"}}`))
			return
		}
		id := batch.Mutations[0].Delete.ID
		h.deletes = append(h.deletes, batch.Mutations[0].Delete.Type+"/"+id)
		if h.refuse[id] {
			w.WriteHeader(http.StatusConflict)
			_, _ = w.Write([]byte(`{"error":{"code":"conflict","message":"refused"}}`))
			return
		}
		_, _ = w.Write([]byte(`{"transactionId":"tx1","results":[{"id":"` + id + `","operation":"delete"}]}`))
	}))
	t.Cleanup(srv.Close)

	h.path = filepath.Join(t.TempDir(), "manifest.json")
	body := strings.Replace(docDeleteManyManifestJSON, "http://replaced", srv.URL, 1)
	if err := os.WriteFile(h.path, []byte(body), 0o600); err != nil {
		t.Fatalf("write manifest: %v", err)
	}
	h.ctx = manifest.Context{
		Server: srv.URL, Token: "tok", Workspace: "acme", Project: "site", Dataset: "production",
		WorkspaceExplicit: true, ProjectExplicit: true,
	}
	return h
}

// run dispatches `doc delete <tail>` the way Execute does: the registry first,
// the manifest verb when no built-in claims it.
func (h *docDeleteManyHarness) run(tail ...string) (code int, output string, viaBuiltin bool) {
	h.t.Helper()
	var so, se bytes.Buffer
	w := newWriter(&so, &se)
	g := globals{yes: true, manifestPath: h.path}
	w.applyGlobals(g)
	if b, ok := lookupNounBuiltin("doc", "delete", g, tail); ok {
		return b.Run(w, g, h.ctx, tail), so.String() + se.String(), true
	}
	m, err := loadManifest(g, h.ctx)
	if err != nil {
		h.t.Fatalf("load manifest: %v", err)
	}
	cmd, _ := m.Tree().Lookup("doc", "delete")
	return runCommand(w, g, h.ctx, m, *cmd, tail), so.String() + se.String(), false
}

func TestDocDeleteSeveralIdsSendsOneDeleteEach(t *testing.T) {
	h := newDocDeleteManyHarness(t)
	code, out, builtin := h.run("post", "a", "b", "c")
	if !builtin {
		t.Fatal("three ids did not reach the doc delete built-in")
	}
	if code != exitOK {
		t.Fatalf("exit = %d, want 0; output:\n%s", code, out)
	}
	if got := strings.Join(h.deletes, " "); got != "post/a post/b post/c" {
		t.Errorf("deletes sent = %q, want post/a post/b post/c", got)
	}
	for _, id := range []string{"a", "b", "c"} {
		if !strings.Contains(out, "deleted  "+id) {
			t.Errorf("no line for %s in output:\n%s", id, out)
		}
	}
}

func TestDocDeleteSeveralIdsNamesTheRefusedOne(t *testing.T) {
	h := newDocDeleteManyHarness(t, "b")
	code, out, _ := h.run("post", "a", "b", "c")
	if code == exitOK {
		t.Fatalf("exit = 0 with b refused; output:\n%s", out)
	}
	if got := strings.Join(h.deletes, " "); got != "post/a post/b post/c" {
		t.Errorf("deletes sent = %q, want all three tried", got)
	}
	if !strings.Contains(out, "failed   b") || !strings.Contains(out, "1 of 3 failed: b") {
		t.Errorf("output does not name b as failed:\n%s", out)
	}
	if strings.Contains(out, "failed   a") || strings.Contains(out, "failed   c") {
		t.Errorf("output names a or c as failed:\n%s", out)
	}
}

func TestDocDeleteOneIdIsThePlainManifestVerb(t *testing.T) {
	h := newDocDeleteManyHarness(t)
	code, out, builtin := h.run("post", "a")
	if builtin {
		t.Fatal("one id was taken by the built-in; it must stay the manifest verb")
	}
	if code != exitOK || strings.Join(h.deletes, " ") != "post/a" {
		t.Errorf("exit = %d, deletes = %v; output:\n%s", code, h.deletes, out)
	}
	if docDeleteManyGated(globals{help: true}, []string{"post", "a", "b"}) {
		t.Error("--help with several ids must stay with the manifest verb's help")
	}
}
