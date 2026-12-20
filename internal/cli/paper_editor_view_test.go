package cli

import (
	"bytes"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

func TestBarkdownMultiblockReadAndSave(t *testing.T) {
	const blocks = `[{"id":"a","text":"First"},{"id":"b","text":"Second"}]`
	const merge = `{"ifRev":1,"ops":[{"op":"remove-block","id":"b"},{"op":"patch-block","id":"a","patch":{"text":"joined"}}]}`
	const get = "/v1/data/doc/production/paper/probe?perspective=raw"
	const patch = "/v1/plugins/bulldocs/papers/probe/ops"
	digest := fmt.Sprintf("%x", sha256.Sum256([]byte(blocks)))
	var requests atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests.Add(1)
		w.Header().Set("Content-Type", "application/json")
		switch r.Method + " " + r.URL.RequestURI() {
		case "GET " + get:
			fmt.Fprintf(w, `{"result":{"_type":"paper","_id":"probe","rev":1,"blocks":%s}}`, blocks)
		case "POST " + patch:
			var batch struct {
				BlocksView string
				IfRev      int
				Ops        []json.RawMessage
			}
			if err := json.NewDecoder(r.Body).Decode(&batch); err != nil || batch.IfRev != 1 || len(batch.Ops) != 2 || batch.BlocksView != digest {
				w.WriteHeader(http.StatusPreconditionFailed)
				return
			}
			fmt.Fprint(w, `{"rev":2}`)
		default:
			t.Errorf("unexpected editor request %s", r.URL.RequestURI())
			w.WriteHeader(http.StatusBadRequest)
		}
	}))
	defer server.Close()
	m, tree := loadTreeFrom(t, liveCapabilitiesFixture)
	ctx := manifest.Context{Server: server.URL, Dataset: "production", Token: "editor-fixture"}
	run := func(wantOK bool, noun, verb string, args ...string) {
		t.Helper()
		cmd, ok := tree.Lookup(noun, verb)
		if !ok {
			t.Fatalf("missing %s %s", noun, verb)
		}
		var stdout, stderr bytes.Buffer
		out := newWriter(&stdout, &stderr)
		g := globals{yes: true, output: "json", outputSet: true}
		out.applyGlobals(g)
		code := runCommand(out, g, ctx, m, *cmd, args)
		if (code == exitOK) != wantOK {
			t.Fatalf("%s %s exit %d: %s %s", noun, verb, code, stdout.String(), stderr.String())
		}
	}
	read := func() { run(true, "doc", "get", "paper", "probe", "--perspective", "raw") }
	save := func(wantOK bool) {
		withStdin(t, merge, func() { run(wantOK, "bulldocs", "patch", "probe", "--file", "-") })
	}

	t.Setenv("BARKDOWN_PAPER_VIEW_DIR", "")
	read()
	save(false)
	t.Setenv("BARKDOWN_PAPER_VIEW_DIR", t.TempDir())
	save(false)
	read()
	save(true)
	if n := requests.Load(); n != 5 {
		t.Fatalf("expected exactly two reads and three saves, got %d requests", n)
	}
}

func TestBarkdownViewBoundToRawRead(t *testing.T) {
	root := t.TempDir()
	ctx := manifest.Context{Server: "https://example.invalid", Dataset: "production", Workspace: "ws", Project: "p"}
	const edit = `{"ifRev":7,"ops":[{"op":"remove-block","id":"a"}]}`
	read := func(blocks string) {
		rememberEditorRead(root, ctx, "slug", []byte(`{"result":{"_type":"paper","_id":"slug","rev":7,"blocks":`+blocks+`}}`))
	}
	read(`[{"id":"a"}]`)
	for _, body := range []string{
		`{"ifRev":8,"ops":[]}`,
		`{"ops":[]}`,
		`{"ifRev":7,"ops":[],"bpmlView":null}`,
		`{"ifRev":7,"ops":[],"blocksView":"stale"}`,
		`{"ifRev":7,"ops":[],"dataset":"other"}`,
	} {
		if got := string(withEditorView(root, ctx, "slug", []byte(body))); got != body {
			t.Errorf("changed %s", body)
		}
	}
	if got := string(withEditorView(root, ctx, "other", []byte(edit))); got != edit {
		t.Fatal("crossed slugs")
	}
	other := ctx
	other.Workspace = "other"
	if got := string(withEditorView(root, other, "slug", []byte(edit))); got != edit {
		t.Fatal("crossed workspaces")
	}
	if got := string(withEditorView(root, ctx, "slug", []byte(edit))); got == edit {
		t.Fatal("lost matching view")
	}
	read(`[{"id":"a","text":"revealed"}]`)
	read(`[{"id":"a"}]`)
	if got := string(withEditorView(root, ctx, "slug", []byte(edit))); got != edit {
		t.Fatal("selected a proof after the view changed at the same revision")
	}
}
