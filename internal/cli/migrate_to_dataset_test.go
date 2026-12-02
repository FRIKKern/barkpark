package cli

import (
	"bytes"
	"crypto/sha1"
	"encoding/hex"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
)

// migFake is one server holding several datasets in workspace and project
// default: schemas, documents and media files per dataset. Every request is
// recorded as "METHOD path".
type migFake struct {
	srv      *httptest.Server
	prefix   string // where this server stores uploaded files
	mu       sync.Mutex
	requests []string
	schemas  map[string][]string
	docs     map[string]map[string]json.RawMessage // dataset -> id -> doc
	media    map[string][]mediaCopyAsset
	bytes    map[string][]byte // path -> bytes
	uploads  int
}

func newMigFake(t *testing.T, prefix string) *migFake {
	t.Helper()
	f := &migFake{prefix: prefix, schemas: map[string][]string{}, docs: map[string]map[string]json.RawMessage{},
		media: map[string][]mediaCopyAsset{}, bytes: map[string][]byte{}}
	f.srv = httptest.NewServer(http.HandlerFunc(f.handle))
	t.Cleanup(f.srv.Close)
	return f
}

func (f *migFake) put(dataset, id, typ string, extra map[string]any) {
	doc := map[string]any{"_id": id, "_type": typ}
	for k, v := range extra {
		doc[k] = v
	}
	b, _ := json.Marshal(doc)
	if f.docs[dataset] == nil {
		f.docs[dataset] = map[string]json.RawMessage{}
	}
	f.docs[dataset][id] = b
}

func (f *migFake) addMedia(dataset, id string, data []byte) {
	sum := sha1.Sum(data)
	path := f.prefix + "/" + id + ".png"
	f.media[dataset] = append(f.media[dataset], mediaCopyAsset{ID: id, SHA1: hex.EncodeToString(sum[:]),
		Size: int64(len(data)), OriginalName: id + ".png", MimeType: "image/png", Path: path})
	f.bytes[path] = data
}

// locked runs fn under the server's lock, so the race detector sees the test
// and the handler agree on the maps.
func (f *migFake) locked(fn func()) {
	f.mu.Lock()
	defer f.mu.Unlock()
	fn()
}

func (f *migFake) handle(w http.ResponseWriter, r *http.Request) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.requests = append(f.requests, r.Method+" "+r.URL.Path)
	rest := strings.TrimPrefix(r.URL.Path, "/w/default/p/default")
	parts := strings.Split(strings.TrimPrefix(rest, "/"), "/")
	switch {
	case len(parts) == 3 && parts[0] == "v1" && parts[1] == "schemas" && r.Method == http.MethodGet:
		out := []map[string]string{}
		for _, n := range f.schemas[parts[2]] {
			out = append(out, map[string]string{"name": n})
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"schemas": out})
	case len(parts) == 3 && parts[0] == "v1" && parts[1] == "schemas" && r.Method == http.MethodPost:
		body, _ := io.ReadAll(r.Body)
		var s struct{ Name string }
		_ = json.Unmarshal(body, &s)
		f.schemas[parts[2]] = append(f.schemas[parts[2]], s.Name)
		_, _ = w.Write(body)
	case len(parts) == 5 && parts[1] == "data" && parts[2] == "query":
		docs := []json.RawMessage{}
		for _, d := range f.docs[parts[3]] {
			var head struct {
				Type string `json:"_type"`
			}
			_ = json.Unmarshal(d, &head)
			if head.Type == parts[4] {
				docs = append(docs, d)
			}
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"result": map[string]any{"documents": docs}})
	case len(parts) == 4 && parts[1] == "data" && parts[2] == "mutate":
		var body struct {
			Mutations []map[string]json.RawMessage `json:"mutations"`
		}
		_ = json.NewDecoder(r.Body).Decode(&body)
		results := []map[string]string{}
		for _, m := range body.Mutations {
			var head struct {
				ID string `json:"_id"`
			}
			_ = json.Unmarshal(m["createOrReplace"], &head)
			if f.docs[parts[3]] == nil {
				f.docs[parts[3]] = map[string]json.RawMessage{}
			}
			f.docs[parts[3]][head.ID] = m["createOrReplace"]
			results = append(results, map[string]string{"id": head.ID, "operation": "update"})
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"results": results})
	case len(parts) == 3 && parts[0] == "v1" && parts[1] == "media":
		_ = json.NewEncoder(w).Encode(map[string]any{"result": map[string]any{"assets": append([]mediaCopyAsset{}, f.media[parts[2]]...), "hasMore": false}})
	case parts[0] == "media" && parts[1] == "files":
		_, _ = w.Write(f.bytes[strings.Join(parts[2:], "/")])
	case len(parts) == 4 && parts[1] == "media" && parts[3] == "upload":
		file, _, err := r.FormFile("file")
		if err != nil {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		data, _ := io.ReadAll(file)
		id := r.FormValue("mediaFileId")
		f.uploads++
		f.addMedia(parts[2], id, data)
		a := f.media[parts[2]][len(f.media[parts[2]])-1]
		w.WriteHeader(http.StatusCreated)
		_ = json.NewEncoder(w).Encode(map[string]any{"result": map[string]any{"id": a.ID, "sha1": a.SHA1, "path": a.Path}})
	default:
		http.NotFound(w, r)
	}
}

func migSave(t *testing.T, servers ...ServerEntry) {
	t.Helper()
	withTempConfigHome(t)
	if err := SaveConfig(&Config{KnownServers: servers}); err != nil {
		t.Fatalf("save config: %v", err)
	}
}

func migRun(args ...string) (int, string, string) {
	var stdout, stderr bytes.Buffer
	code := runMigrate(newWriter(&stdout, &stderr), globals{}, args)
	return code, stdout.String(), stderr.String()
}

// --to-dataset on the same server writes into the named dataset through its
// own mutate URL, and --include-schemas creates it first.
func TestMigrateToDatasetOnTheSameServer(t *testing.T) {
	f := newMigFake(t, "local")
	f.locked(func() {
		f.schemas["production"] = []string{"post"}
		f.put("production", "p1", "post", nil)
		f.put("production", "p2", "post", nil)
	})
	migSave(t, ServerEntry{Name: "local", Server: f.srv.URL, Token: "tok"})

	args := []string{"local", "local", "--dataset", "production", "--to-dataset", "staging", "--include-schemas"}
	code, out, errOut := migRun(args...)
	if code != exitOK || !strings.Contains(out, "dataset: production → staging") {
		t.Fatalf("dry run: exit %d, want a plan naming both datasets\nstdout:%s\nstderr:%s", code, out, errOut)
	}
	code, out, errOut = migRun(append(args, "--yes")...)
	if code != exitOK {
		t.Fatalf("exit %d\nstdout:%s\nstderr:%s", code, out, errOut)
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	if got := f.schemas["staging"]; len(got) != 1 || got[0] != "post" {
		t.Errorf("schemas applied to staging = %v, want [post]", got)
	}
	if len(f.docs["staging"]) != 2 {
		t.Errorf("staging holds %d docs, want 2", len(f.docs["staging"]))
	}
	joined := strings.Join(f.requests, "\n")
	if !strings.Contains(joined, "POST /w/default/p/default/v1/data/mutate/staging") ||
		strings.Contains(joined, "POST /w/default/p/default/v1/data/mutate/production") {
		t.Errorf("writes must go to the staging mutate URL only:\n%s", joined)
	}
	if !strings.Contains(out, "local/production to local/staging") {
		t.Errorf("the receipt must name both datasets:\n%s", out)
	}
}

// The same dataset on the same scope is still refused, and so is a target
// dataset name the server could never hold, both before any request.
func TestMigrateToDatasetRefusalsBeforeAnyRequest(t *testing.T) {
	f := newMigFake(t, "local")
	migSave(t, ServerEntry{Name: "local", Server: f.srv.URL, Token: "tok"})
	for _, tc := range []struct {
		args []string
		want string
	}{
		{[]string{"local", "local", "--dataset", "production", "--to-dataset", "production", "--yes"}, "same scope"},
		{[]string{"local", "local", "--to-dataset", "Staging!", "--yes"}, "is not a dataset name"},
		{[]string{"local", "local", "--to-dataset", "staging", "--media", "--yes"}, "media file id is unique on one server"},
	} {
		code, _, errOut := migRun(tc.args...)
		if code != exitUsage || !strings.Contains(errOut, tc.want) {
			t.Errorf("migrate %v: exit %d, stderr %q; want exitUsage and %q", tc.args, code, errOut, tc.want)
		}
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	if len(f.requests) != 0 {
		t.Fatalf("refusals must come before any request; server saw %v", f.requests)
	}
	if !validMigrateDataset("staging_2-b") || validMigrateDataset("-x") || validMigrateDataset(strings.Repeat("a", 64)) {
		t.Error("validMigrateDataset must follow the server's dataset slug rule")
	}
}

// --media copies each file once with its id, points the copied asset
// document at the target's path, and a second run skips every file.
func TestMigrateMediaCopiesOnceThenSkips(t *testing.T) {
	src, dst := newMigFake(t, "src"), newMigFake(t, "dst")
	src.locked(func() {
		src.schemas["production"] = []string{"mediaAsset"}
		src.addMedia("production", "m1", []byte("one"))
		src.addMedia("production", "m2", []byte("two!"))
		src.put("production", "asset-m1", "mediaAsset", map[string]any{"fileInfo": map[string]any{"path": "src/m1.png", "url": "/media/files/src/m1.png"}})
	})
	migSave(t, ServerEntry{Name: "a", Server: src.srv.URL, Token: "tok"}, ServerEntry{Name: "b", Server: dst.srv.URL, Token: "tok"})

	for run := 1; run <= 2; run++ {
		code, out, errOut := migRun("a", "b", "--media", "--yes")
		if code != exitOK {
			t.Fatalf("run %d: exit %d\nstdout:%s\nstderr:%s", run, code, out, errOut)
		}
		var uploads int
		dst.locked(func() { uploads = dst.uploads })
		if uploads != 2 {
			t.Fatalf("run %d: target saw %d uploads, want 2 in total (the second run skips both)", run, uploads)
		}
	}
	dst.mu.Lock()
	defer dst.mu.Unlock()
	if got := string(dst.bytes["dst/m2.png"]); got != "two!" {
		t.Errorf("target holds %q for m2, want the source bytes", got)
	}
	var doc struct {
		FileInfo struct{ Path, URL string } `json:"fileInfo"`
	}
	_ = json.Unmarshal(dst.docs["production"]["asset-m1"], &doc)
	if doc.FileInfo.Path != "dst/m1.png" || doc.FileInfo.URL != "/media/files/dst/m1.png" {
		t.Errorf("copied asset document fileInfo = %+v, want the target's path", doc.FileInfo)
	}
}
