package cli

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
)

// migrateDatasetFake is one server holding a "production" dataset with two
// posts. It records every request and answers schema and document writes
// into any dataset, as a server creating that dataset on its first schema.
type migrateDatasetFake struct {
	mu   sync.Mutex
	reqs []string
	srv  *httptest.Server
}

func newMigrateDatasetFake(t *testing.T) *migrateDatasetFake {
	t.Helper()
	f := &migrateDatasetFake{}
	f.srv = httptest.NewServer(http.HandlerFunc(f.handle))
	t.Cleanup(f.srv.Close)
	cfg := &Config{KnownServers: []ServerEntry{{Name: "local", Server: f.srv.URL, Token: "tok"}}}
	if err := SaveConfig(cfg); err != nil {
		t.Fatalf("save config: %v", err)
	}
	return f
}

func (f *migrateDatasetFake) handle(w http.ResponseWriter, r *http.Request) {
	f.mu.Lock()
	f.reqs = append(f.reqs, r.Method+" "+r.URL.Path)
	f.mu.Unlock()
	const base = "/w/default/p/default/v1/"
	switch {
	case r.Method == http.MethodGet && r.URL.Path == base+"schemas/production":
		_, _ = w.Write([]byte(`{"schemas":[{"name":"post","fields":[{"name":"title","type":"string"}]}]}`))
	case r.Method == http.MethodGet && r.URL.Path == base+"data/query/production/post":
		_, _ = w.Write([]byte(`{"result":{"documents":[{"_id":"p1","_type":"post"},{"_id":"drafts.p2","_type":"post"}]}}`))
	case r.Method == http.MethodPost && strings.HasPrefix(r.URL.Path, base+"schemas/"):
		_, _ = w.Write([]byte(`{"name":"post","ok":true}`))
	case r.Method == http.MethodPost && strings.HasPrefix(r.URL.Path, base+"data/mutate/"):
		var body struct {
			Mutations []json.RawMessage `json:"mutations"`
		}
		_ = json.NewDecoder(r.Body).Decode(&body)
		results := make([]map[string]string, len(body.Mutations))
		for i := range results {
			results[i] = map[string]string{"operation": "create"}
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"results": results})
	default:
		http.NotFound(w, r)
	}
}

func (f *migrateDatasetFake) requests() []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]string(nil), f.reqs...)
}

// --to-dataset names another dataset on the same server, so the same server,
// workspace and project is the same scope only when the datasets match too.
func TestSameMigrateScopeComparesDatasets(t *testing.T) {
	a := migrateEndpoint{url: "http://127.0.0.1:4000", workspace: "default", project: "default", dataset: "production"}
	b := a
	if !sameMigrateScope(a, b) {
		t.Error("the same server, workspace, project and dataset must be the same scope")
	}
	b.dataset = "staging"
	if sameMigrateScope(a, b) {
		t.Error("another dataset on the same server is a different scope")
	}
}

func TestMigrateToDatasetRefusalsComeBeforeAnyRequest(t *testing.T) {
	withTempConfigHome(t)
	f := newMigrateDatasetFake(t)
	for _, tc := range []struct {
		args []string
		want string
	}{
		{[]string{"local", "local", "--dataset", "production", "--to-dataset", "production", "--yes"}, "source and target are the same scope"},
		{[]string{"local", "local", "--dataset", "production"}, "source and target are the same scope"},
		{[]string{"local", "local", "--to-dataset", "Staging Copy", "--yes"}, "is not a dataset name"},
		{[]string{"local", "local", "--to-dataset", "-staging"}, "is not a dataset name"},
		{[]string{"local", "local", "--to-dataset", "staging", "--media", "--yes"}, "--media cannot copy into another dataset on the same server"},
	} {
		var stdout, stderr bytes.Buffer
		code := runMigrate(newWriter(&stdout, &stderr), globals{}, tc.args)
		if code != exitUsage {
			t.Errorf("migrate %v: exit = %d, want exitUsage (%d); stderr=%q", tc.args, code, exitUsage, stderr.String())
		}
		if !strings.Contains(stderr.String(), tc.want) {
			t.Errorf("migrate %v: stderr = %q, want %q", tc.args, stderr.String(), tc.want)
		}
	}
	if reqs := f.requests(); len(reqs) != 0 {
		t.Fatalf("each refusal must come before any request; the server saw %v", reqs)
	}
}

// bp migrate local local --dataset production --to-dataset staging reads
// production and writes staging: the schemas first, which creates the new
// dataset, then every document.
func TestMigrateIntoAnotherDatasetOnTheSameServer(t *testing.T) {
	withTempConfigHome(t)
	f := newMigrateDatasetFake(t)

	var stdout, stderr bytes.Buffer
	args := []string{"local", "local", "--dataset", "production", "--to-dataset", "staging"}
	if code := runMigrate(newWriter(&stdout, &stderr), globals{}, args); code != exitOK {
		t.Fatalf("dry run: exit = %d; stderr=%q", code, stderr.String())
	}
	if !strings.Contains(stdout.String(), "dataset: production -> staging") {
		t.Errorf("the plan must name both datasets; stdout=%q", stdout.String())
	}
	for _, req := range f.requests() {
		if !strings.HasPrefix(req, "GET ") {
			t.Fatalf("a dry run wrote %q", req)
		}
	}

	stdout.Reset()
	stderr.Reset()
	args = append(args, "--include-schemas", "--yes")
	if code := runMigrate(newWriter(&stdout, &stderr), globals{}, args); code != exitOK {
		t.Fatalf("migrate --yes: exit = %d; stdout=%q stderr=%q", code, stdout.String(), stderr.String())
	}
	if !strings.Contains(stdout.String(), "migrated 2/2 docs") {
		t.Errorf("want every document copied; stdout=%q", stdout.String())
	}
	var writes []string
	for _, req := range f.requests() {
		if strings.HasPrefix(req, "POST ") {
			writes = append(writes, req)
		}
	}
	want := []string{
		"POST /w/default/p/default/v1/schemas/staging",
		"POST /w/default/p/default/v1/data/mutate/staging",
	}
	if strings.Join(writes, "\n") != strings.Join(want, "\n") {
		t.Fatalf("writes = %v, want the schema into staging first, then the documents into staging: %v", writes, want)
	}
}

// --media copies each file once with its asset id; a second run finds every
// file on the target with the same size and SHA-1 and uploads none.
func TestMigrateMediaCopiesEachFileOnceThenSkipsHeldFiles(t *testing.T) {
	src := newMediaFakeServer(t, "src")
	dst := newMediaFakeServer(t, "dst")
	const id = "11111111-1111-1111-1111-111111111111"
	src.store(id, "red.png", []byte("red square bytes"))
	from := migrateEndpoint{name: "src", url: src.srv.URL, workspace: "ws", project: "proj", dataset: "production"}
	to := migrateEndpoint{name: "dst", url: dst.srv.URL, workspace: "ws", project: "proj", dataset: "production"}

	for run, wantSend := range []int{1, 0} {
		m, err := migratePlanMedia(from, to)
		if err != nil {
			t.Fatalf("run %d: plan: %v", run+1, err)
		}
		if len(m.send) != wantSend || m.skipped != 1-wantSend {
			t.Fatalf("run %d: send %d, skipped %d; want %d and %d", run+1, len(m.send), m.skipped, wantSend, 1-wantSend)
		}
		var so, se bytes.Buffer
		if err := migrateCopyMedia(newWriter(&so, &se), migratePlan{from: from, to: to, media: m}); err != nil {
			t.Fatalf("run %d: copy: %v", run+1, err)
		}
		if dst.uploads != 1 {
			t.Fatalf("run %d: the target saw %d uploads, want exactly 1 over both runs", run+1, dst.uploads)
		}
		if got := m.paths[id]; got != dst.files[id].Path {
			t.Fatalf("run %d: path %q, want the target's %q", run+1, got, dst.files[id].Path)
		}
	}
	if !bytes.Equal(dst.bytes[id], src.bytes[id]) {
		t.Fatalf("the target holds %q, want the source's bytes", dst.bytes[id])
	}
}

// A file longer than the source lists is cut at one byte past that size and
// refused, and nothing is left behind.
func TestMigrateFetchMediaStopsAtTheListedSize(t *testing.T) {
	src := newMediaFakeServer(t, "src")
	const id = "22222222-2222-2222-2222-222222222222"
	src.store(id, "big.png", []byte("more bytes than listed"))
	a := src.files[id]
	a.Size = 4
	from := migrateEndpoint{url: src.srv.URL, workspace: "ws", project: "proj", dataset: "production"}
	dest := filepath.Join(t.TempDir(), id)
	err := migrateFetchMedia(newTransferClient(), newMediaPacer(0), from, a, dest)
	if err == nil || !strings.Contains(err.Error(), "listed 4 bytes") {
		t.Fatalf("err = %v, want the size refusal", err)
	}
	if _, serr := os.Stat(dest); !os.IsNotExist(serr) {
		t.Fatalf("the refused file was left at %s", dest)
	}
}
