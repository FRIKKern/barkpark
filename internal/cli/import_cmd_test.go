package cli

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"sort"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// importFakeServer is an in-memory dataset that answers the two routes
// `bp export` and `bp import` use: the NDJSON export and the mutate batch. It
// follows the server's semantics for the ops the import sends:
// createOrReplace writes the DRAFT id (Content.Mutations apply_one/3 resolves
// DraftId.draft_id(id)), publish moves drafts.<id> onto <id>, and the direct
// publish ({"createOrReplace": doc, "publish": true}, task-6e2552cdeb223fa2)
// writes <id> and deletes drafts.<id>. Export renders each document with the
// envelope keys Content.Envelope adds.
type importFakeServer struct {
	t   testing.TB
	srv *httptest.Server

	mu   sync.Mutex
	docs map[string]map[string]json.RawMessage // id -> user fields + _type
	rev  int

	// requests records each mutate request: mutation count and body bytes.
	requests []importFakeRequest
	// failOn makes the mutate request with this 1-based index answer 422 and
	// apply nothing, as the server's single transaction does.
	failOn int
	// oldServer answers as a server that does not read `restore`: the batch
	// applies and the response names the key in a mutate.unknown_key warning.
	oldServer bool
	// slowOver makes a mutate request with more than this many mutations
	// answer slowStatus with storage_unavailable and apply nothing, as a server
	// that cannot finish the batch inside its connection checkout limit does.
	slowOver   int
	slowStatus int
	// slowBody, when set, replaces the slow answer's body.
	slowBody string
	// hang makes the first hang mutate requests wait until the client gives
	// up, as a request on a stalled connection does.
	hang int
	hung int
	// refuseDirect are the types the server refuses the direct publish for,
	// answered as Barkpark.Content.Errors does for direct_publish_unsupported.
	refuseDirect map[string]bool
	// delay holds every mutate request this long before it is applied, and
	// active/maxActive count the requests in the handler at once.
	delay     time.Duration
	active    int
	maxActive int
	// together, when set, holds every mutate request until that many are in
	// the handler at once, and then holds none again. A sender that never has
	// that many in flight is let through after importTogetherLimit, and
	// maxActive stays below together.
	together int
	metOnce  sync.Once
	met      chan struct{}
	// failIDs makes a request carrying any of these ids answer 422.
	failIDs map[string]bool
	// perMutation holds a mutate request this long for each mutation it
	// carries, a stand-in for the server's per-row write cost in benchmarks.
	perMutation time.Duration
	// dropAfterApply makes the mutate request with this 1-based index commit
	// and then close the connection without an answer, as a client killed or
	// cut off mid-request sees it.
	dropAfterApply int
}

// importTogetherLimit only ends a run that never sends enough at once. The
// requests of a working import meet as soon as they are sent.
const importTogetherLimit = 30 * time.Second

type importFakeRequest struct {
	mutations int
	bytes     int
	body      []byte
}

func newImportFakeServer(t testing.TB) *importFakeServer {
	t.Helper()
	f := &importFakeServer{t: t, docs: map[string]map[string]json.RawMessage{}, met: make(chan struct{})}
	f.srv = httptest.NewServer(http.HandlerFunc(f.handle))
	t.Cleanup(f.srv.Close)
	return f
}

func (f *importFakeServer) ctx() manifest.Context {
	return manifest.Context{Server: f.srv.URL, Workspace: "ws", Project: "proj", Dataset: "production"}
}

// seed stores a document directly, the way a dataset holds it.
func (f *importFakeServer) seed(id, typ string, fields map[string]any) {
	f.mu.Lock()
	defer f.mu.Unlock()
	doc := map[string]json.RawMessage{}
	for k, v := range fields {
		b, err := json.Marshal(v)
		if err != nil {
			f.t.Fatalf("seed %s: %v", id, err)
		}
		doc[k] = b
	}
	doc["_type"], _ = json.Marshal(typ)
	f.docs[id] = doc
}

func (f *importFakeServer) handle(w http.ResponseWriter, r *http.Request) {
	if serveDevelopmentMeta(w, r) {
		return
	}
	switch {
	case r.Method == http.MethodGet && strings.HasPrefix(r.URL.Path, "/w/ws/p/proj/v1/data/export/"):
		f.export(w, r.URL.Query().Get("type"))
	case r.Method == http.MethodPost && strings.HasPrefix(r.URL.Path, "/w/ws/p/proj/v1/data/mutate/"):
		f.mutate(w, r)
	default:
		http.NotFound(w, r)
	}
}

// export streams every document, or only those of typ when the request
// names one, as the server's ?type= filter does.
func (f *importFakeServer) export(w http.ResponseWriter, typ string) {
	f.mu.Lock()
	defer f.mu.Unlock()
	ids := make([]string, 0, len(f.docs))
	for id := range f.docs {
		if typ != "" && string(f.docs[id]["_type"]) != strconv.Quote(typ) {
			continue
		}
		ids = append(ids, id)
	}
	sort.Strings(ids)
	w.Header().Set("Content-Type", "application/x-ndjson")
	for _, id := range ids {
		env := map[string]json.RawMessage{}
		for k, v := range f.docs[id] {
			env[k] = v
		}
		f.rev++
		env["_id"], _ = json.Marshal(id)
		env["_rev"], _ = json.Marshal(fmt.Sprintf("rev-%d", f.rev))
		env["_draft"], _ = json.Marshal(strings.HasPrefix(id, "drafts."))
		env["_publishedId"], _ = json.Marshal(strings.TrimPrefix(id, "drafts."))
		env["_createdAt"], _ = json.Marshal(fmt.Sprintf("2026-10-07T00:00:%02dZ", f.rev%60))
		env["_updatedAt"], _ = json.Marshal(fmt.Sprintf("2026-10-07T00:01:%02dZ", f.rev%60))
		line, _ := json.Marshal(env)
		_, _ = w.Write(append(line, '\n'))
	}
}

func (f *importFakeServer) mutate(w http.ResponseWriter, r *http.Request) {
	body, _ := io.ReadAll(r.Body)
	f.mu.Lock()
	hang := f.hung < f.hang
	if hang {
		f.hung++
	}
	f.mu.Unlock()
	if hang {
		<-r.Context().Done()
		return
	}
	f.mu.Lock()
	f.active++
	if f.active > f.maxActive {
		f.maxActive = f.active
	}
	if f.together > 0 && f.active >= f.together {
		f.metOnce.Do(func() { close(f.met) })
	}
	delay := f.delay
	f.mu.Unlock()
	defer func() {
		f.mu.Lock()
		f.active--
		f.mu.Unlock()
	}()
	if f.together > 0 {
		select {
		case <-f.met:
		case <-time.After(importTogetherLimit):
			f.metOnce.Do(func() { close(f.met) })
		}
	}
	var req struct {
		Mutations []map[string]json.RawMessage `json:"mutations"`
	}
	// A refused direct publish is answered at once, before the delay: the
	// server refuses it before it writes anything.
	if delay > 0 && !f.refusesDirect(body) {
		time.Sleep(delay)
	}
	if err := json.Unmarshal(body, &req); err != nil {
		w.WriteHeader(http.StatusBadRequest)
		_, _ = w.Write([]byte(`{"error":{"code":"malformed","message":"invalid request body"}}`))
		return
	}

	if f.perMutation > 0 {
		time.Sleep(time.Duration(len(req.Mutations)) * f.perMutation)
	}

	f.mu.Lock()
	defer f.mu.Unlock()
	f.requests = append(f.requests, importFakeRequest{mutations: len(req.Mutations), bytes: len(body), body: body})
	if len(req.Mutations) > importMaxMutations {
		w.WriteHeader(http.StatusUnprocessableEntity)
		_, _ = w.Write([]byte(`{"error":{"code":"batch_too_large","message":"too many mutations"}}`))
		return
	}
	if f.slowOver > 0 && len(req.Mutations) > f.slowOver {
		w.WriteHeader(f.slowStatus)
		if f.slowBody != "" {
			_, _ = w.Write([]byte(f.slowBody))
			return
		}
		_, _ = w.Write([]byte(`{"error":{"code":"storage_unavailable","message":"storage is unavailable"}}`))
		return
	}
	if f.failOn == len(f.requests) {
		w.WriteHeader(http.StatusUnprocessableEntity)
		_, _ = w.Write([]byte(`{"error":{"code":"validation_failed","message":"title is required"}}`))
		return
	}

	// Apply on a copy and commit at the end: one request, one transaction.
	next := map[string]map[string]json.RawMessage{}
	for k, v := range f.docs {
		next[k] = v
	}
	var results []map[string]string
	for _, m := range req.Mutations {
		direct := string(m["publish"]) == "true"
		for op, raw := range m {
			if direct && op == "publish" {
				continue
			}
			var attrs map[string]json.RawMessage
			if err := json.Unmarshal(raw, &attrs); err != nil {
				f.t.Errorf("mutation %s is not an object: %s", op, raw)
				continue
			}
			var id, typ string
			_ = json.Unmarshal(attrs["_id"], &id)
			_ = json.Unmarshal(attrs["id"], &id)
			_ = json.Unmarshal(attrs["_type"], &typ)
			_ = json.Unmarshal(attrs["type"], &typ)
			if f.failIDs[id] {
				w.WriteHeader(http.StatusUnprocessableEntity)
				_, _ = w.Write([]byte(`{"error":{"code":"validation_failed","message":"title is required"}}`))
				return
			}
			if direct && f.refuseDirect[typ] {
				w.WriteHeader(http.StatusUnprocessableEntity)
				fmt.Fprintf(w, `{"error":{"code":"validation_failed","message":"createOrReplace with publish: true is not supported for type \"%s\"; send createOrReplace and then publish","details":{"mutation":"createOrReplace","publish":true,"type":%q}}}`, typ, typ)
				return
			}
			switch op {
			case "createOrReplace":
				for _, k := range importServerOwnedKeys {
					if _, ok := attrs[k]; ok {
						f.t.Errorf("createOrReplace for %s carried the server-owned key %s", id, k)
					}
				}
				doc := map[string]json.RawMessage{}
				for k, v := range attrs {
					if k != "_id" {
						doc[k] = v
					}
				}
				if direct {
					if strings.HasPrefix(id, "drafts.") {
						f.t.Errorf("direct publish of the draft id %s", id)
					}
					next[id] = doc
					delete(next, "drafts."+id)
				} else {
					next["drafts."+strings.TrimPrefix(id, "drafts.")] = doc
				}
			case "publish":
				draft, ok := next["drafts."+id]
				if !ok {
					w.WriteHeader(http.StatusNotFound)
					_, _ = w.Write([]byte(`{"error":{"code":"not_found","message":"no draft to publish"}}`))
					return
				}
				next[id] = draft
				delete(next, "drafts."+id)
			default:
				f.t.Errorf("unexpected mutation op %q", op)
			}
			results = append(results, map[string]string{"id": id, "operation": op})
		}
	}
	f.docs = next
	if f.dropAfterApply == len(f.requests) {
		if hj, ok := w.(http.Hijacker); ok {
			if conn, _, err := hj.Hijack(); err == nil {
				conn.Close()
			}
			return
		}
	}
	resp := map[string]any{"transactionId": "tx", "results": results}
	if f.oldServer {
		resp["warnings"] = []map[string]string{{"code": "mutate.unknown_key", "message": "ignored unknown top-level key(s): restore"}}
	}
	_ = json.NewEncoder(w).Encode(resp)
}

// importExportTo runs `bp export --out` against srv and returns the file path.
func importExportTo(t *testing.T, f *importFakeServer) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "backup.ndjson")
	var so, se bytes.Buffer
	if code := runExport(newWriter(&so, &se), globals{}, f.ctx(), []string{"--out", path}); code != exitOK {
		t.Fatalf("export exit = %d; stderr=%s", code, se.String())
	}
	return path
}

// importDocsByID reads an NDJSON export and keys each document by _id with the
// keys the server rewrites on every write removed (_rev and the timestamps).
func importDocsByID(t *testing.T, path string) map[string]map[string]any {
	t.Helper()
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read %s: %v", path, err)
	}
	out := map[string]map[string]any{}
	for _, line := range strings.Split(strings.TrimSpace(string(raw)), "\n") {
		var doc map[string]any
		if err := json.Unmarshal([]byte(line), &doc); err != nil {
			t.Fatalf("bad line %q: %v", line, err)
		}
		delete(doc, "_rev")
		delete(doc, "_createdAt")
		delete(doc, "_updatedAt")
		out[doc["_id"].(string)] = doc
	}
	return out
}

func runImportForTest(t *testing.T, ctx manifest.Context, g globals, args ...string) (int, string, string) {
	t.Helper()
	var so, se bytes.Buffer
	out := newWriter(&so, &se)
	out.output = g.output
	code := runImport(out, g, ctx, args)
	return code, so.String(), se.String()
}

func seedRoundTripSource(f *importFakeServer) {
	f.seed("post-1", "post", map[string]any{"title": "First", "body": "Hello", "tags": []string{"a", "b"}})
	f.seed("post-2", "post", map[string]any{"title": "Second", "meta": map[string]any{"views": 12, "ratio": 0.5, "nested": map[string]any{"ok": true}}})
	// A draft on top of a published twin: the draft must stay a draft and
	// must not be lost under the published row.
	f.seed("drafts.post-2", "post", map[string]any{"title": "Second, edited"})
	// A draft with no published twin.
	f.seed("drafts.post-3", "post", map[string]any{"title": "Unpublished"})
	f.seed("author-1", "author", map[string]any{"name": "Åse", "ref": map[string]any{"_ref": "post-1", "_type": "reference"}})
}

// ROUND TRIP (criterion 4). Export a dataset, import the file into an EMPTY
// dataset, export that, and compare: the same number of documents and the
// same content for every document, drafts and published alike.
func TestRunImportRoundTripsExportIntoEmptyDataset(t *testing.T) {
	src := newImportFakeServer(t)
	seedRoundTripSource(src)
	backup := importExportTo(t, src)

	dst := newImportFakeServer(t)
	code, stdout, stderr := runImportForTest(t, dst.ctx(), globals{}, backup)
	if code != exitOK {
		t.Fatalf("import exit = %d; stdout=%s stderr=%s", code, stdout, stderr)
	}
	if !strings.Contains(stdout, "imported 5 documents into ws/proj/production") {
		t.Errorf("stdout = %q, want the applied count and scope", stdout)
	}

	restored := importExportTo(t, dst)
	want := importDocsByID(t, backup)
	got := importDocsByID(t, restored)
	if len(got) != len(want) {
		t.Fatalf("restored %d documents, backup has %d", len(got), len(want))
	}
	for id, w := range want {
		if !reflect.DeepEqual(got[id], w) {
			t.Errorf("document %s differs after the round trip:\n got %v\nwant %v", id, got[id], w)
		}
	}
}

// importMutationSeq lists the mutations of one mutate body as op:id, with a
// direct publish as direct:id.
func importMutationSeq(t *testing.T, body []byte) []string {
	t.Helper()
	var req struct {
		Mutations []map[string]json.RawMessage `json:"mutations"`
	}
	if err := json.Unmarshal(body, &req); err != nil {
		t.Fatal(err)
	}
	var seq []string
	for _, m := range req.Mutations {
		direct := string(m["publish"]) == "true"
		for op, raw := range m {
			if direct && op == "publish" {
				continue
			}
			var attrs map[string]any
			_ = json.Unmarshal(raw, &attrs)
			id, _ := attrs["_id"].(string)
			if id == "" {
				id, _ = attrs["id"].(string)
			}
			if direct {
				op = "direct"
			}
			seq = append(seq, op+":"+id)
		}
	}
	return seq
}

// ORDER AND SHAPE (criterion 1). Published rows are applied before drafts, a
// published row is one direct publish (task-c3c095c3969e25d2), a draft row is
// createOrReplace only, and no server-owned key is sent (the fake server fails
// the test when one arrives). Every published row is confirmed before the
// first draft row goes out, because a direct publish deletes the draft twin.
// --two-step-publish sends the older createOrReplace + publish pair.
func TestRunImportAppliesPublishedBeforeDraftsAndDropsServerKeys(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "backup.ndjson")
	lines := []string{
		`{"_id":"drafts.a","_type":"post","_rev":"r1","_draft":true,"_publishedId":"a","_createdAt":"x","_updatedAt":"y","title":"draft a"}`,
		`{"_id":"a","_type":"post","_rev":"r2","_draft":false,"_publishedId":"a","_createdAt":"x","_updatedAt":"y","title":"pub a"}`,
		`{"_id":"b","_type":"post","_rev":"r3","title":"pub b"}`,
	}
	if err := os.WriteFile(path, []byte(strings.Join(lines, "\n")+"\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		name string
		args []string
		want [][]string
	}{
		{"direct", nil, [][]string{{"direct:a", "direct:b"}, {"createOrReplace:drafts.a"}}},
		// The draft row's createOrReplace comes after the publishes. Sent
		// before them, `publish a` would promote the draft's content over the
		// published row, which is what this test first caught.
		{"two-step", []string{"--two-step-publish"}, [][]string{{"createOrReplace:a", "createOrReplace:b", "publish:a", "publish:b"}, {"createOrReplace:drafts.a"}}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			dst := newImportFakeServer(t)
			code, stdout, stderr := runImportForTest(t, dst.ctx(), globals{}, append([]string{path}, tc.args...)...)
			if code != exitOK {
				t.Fatalf("import exit = %d; stdout=%s stderr=%s", code, stdout, stderr)
			}
			if len(dst.requests) != len(tc.want) {
				t.Fatalf("mutate requests = %d, want %d", len(dst.requests), len(tc.want))
			}
			for k, want := range tc.want {
				if got := importMutationSeq(t, dst.requests[k].body); !reflect.DeepEqual(got, want) {
					t.Errorf("request %d mutations = %v, want %v", k+1, got, want)
				}
			}
			if got := string(dst.docs["drafts.a"]["title"]); got != `"draft a"` {
				t.Errorf("drafts.a title = %s, want the draft row's", got)
			}
			if got := string(dst.docs["a"]["title"]); got != `"pub a"` {
				t.Errorf("a title = %s, want the published row's", got)
			}
		})
	}
}

// DRY RUN (criterion 2). It reports create, overwrite and skip per document
// and writes nothing.
func TestRunImportDryRunReportsAndWritesNothing(t *testing.T) {
	src := newImportFakeServer(t)
	seedRoundTripSource(src)
	backup := importExportTo(t, src)

	dst := newImportFakeServer(t)
	dst.seed("post-1", "post", map[string]any{"title": "already here"})

	// The export sorts ids: author-1, drafts.post-2, drafts.post-3, post-1,
	// post-2 on lines 1 to 5. Apply order puts the published rows first
	// (author-1, post-1, post-2), so --from-line 4 (post-1) skips author-1 only.
	code, stdout, stderr := runImportForTest(t, dst.ctx(), globals{dryRun: true, output: "json"}, backup, "--overwrite", "--from-line", "4")
	if code != exitOK {
		t.Fatalf("dry-run exit = %d; stdout=%s stderr=%s", code, stdout, stderr)
	}
	if len(dst.requests) != 0 {
		t.Fatalf("dry run sent %d mutate requests, want 0", len(dst.requests))
	}
	var report struct {
		DryRun    bool `json:"dry_run"`
		Documents []struct {
			Line   int    `json:"line"`
			ID     string `json:"id"`
			Action string `json:"action"`
		} `json:"documents"`
	}
	if err := json.Unmarshal([]byte(stdout), &report); err != nil {
		t.Fatalf("dry-run stdout is not one JSON document: %v\n%s", err, stdout)
	}
	got := map[string]string{}
	for _, d := range report.Documents {
		got[d.ID] = d.Action
	}
	want := map[string]string{
		"author-1": "skip", "post-1": "overwrite", "post-2": "create",
		"drafts.post-2": "create", "drafts.post-3": "create",
	}
	if !report.DryRun || !reflect.DeepEqual(got, want) {
		t.Errorf("dry-run actions = %v (dry_run=%v), want %v", got, report.DryRun, want)
	}
	if len(dst.docs) != 1 {
		t.Errorf("target holds %d documents after a dry run, want the 1 it had", len(dst.docs))
	}
}

// COLLISION (criterion 2). An id that already exists is refused unless
// --overwrite is given, the refusal names the ids, and nothing is written.
func TestRunImportRefusesExistingIDsUnlessOverwrite(t *testing.T) {
	src := newImportFakeServer(t)
	seedRoundTripSource(src)
	backup := importExportTo(t, src)

	dst := newImportFakeServer(t)
	dst.seed("post-1", "post", map[string]any{"title": "already here"})
	// A draft-only document in the target collides with the published row
	// post-2 too, because createOrReplace writes drafts.post-2.
	dst.seed("drafts.post-2", "post", map[string]any{"title": "local draft"})

	code, _, stderr := runImportForTest(t, dst.ctx(), globals{}, backup)
	if code != exitConflict {
		t.Fatalf("exit = %d, want %d (conflict); stderr=%s", code, exitConflict, stderr)
	}
	for _, id := range []string{"post-1", "post-2", "drafts.post-2"} {
		if !strings.Contains(stderr, id) {
			t.Errorf("refusal does not name %s:\n%s", id, stderr)
		}
	}
	if strings.Contains(stderr, "author-1") {
		t.Errorf("refusal names author-1, which does not exist in the target:\n%s", stderr)
	}
	if len(dst.requests) != 0 {
		t.Fatalf("a refused import sent %d mutate requests", len(dst.requests))
	}

	code, _, stderr = runImportForTest(t, dst.ctx(), globals{}, backup, "--overwrite")
	if code != exitOK {
		t.Fatalf("--overwrite exit = %d; stderr=%s", code, stderr)
	}
	if got := string(dst.docs["post-1"]["title"]); got != `"First"` {
		t.Errorf("post-1 title = %s after --overwrite, want the backup's", got)
	}
}

// MISSING. --missing creates only the ids the target lacks: a held id is
// skipped, not refused and not replaced, and the dry run predicts the same.
func TestRunImportMissingCreatesOnlyAbsentIDs(t *testing.T) {
	path := filepath.Join(t.TempDir(), "backup.ndjson")
	lines := `{"_id":"a","_type":"post","title":"backup a"}` + "\n" + `{"_id":"b","_type":"post","title":"backup b"}` + "\n"
	if err := os.WriteFile(path, []byte(lines), 0o644); err != nil {
		t.Fatal(err)
	}
	dst := newImportFakeServer(t)
	dst.seed("a", "post", map[string]any{"title": "already here"})

	code, stdout, stderr := runImportForTest(t, dst.ctx(), globals{dryRun: true}, path, "--missing")
	if code != exitOK {
		t.Fatalf("--missing --dry-run exit = %d; stdout=%s stderr=%s", code, stdout, stderr)
	}
	if !strings.Contains(stdout, "1 to create, 0 to overwrite, 1 to skip") {
		t.Errorf("dry-run stdout = %q, want 1 to create and 1 to skip", stdout)
	}
	if len(dst.requests) != 0 {
		t.Fatalf("dry run sent %d mutate requests, want 0", len(dst.requests))
	}

	code, stdout, stderr = runImportForTest(t, dst.ctx(), globals{}, path, "--missing")
	if code != exitOK {
		t.Fatalf("--missing exit = %d; stdout=%s stderr=%s", code, stdout, stderr)
	}
	if !strings.Contains(stdout, "(1 created, 0 overwritten, 1 skipped)") {
		t.Errorf("stdout = %q, want 1 created and 1 skipped", stdout)
	}
	if len(dst.requests) != 1 {
		t.Fatalf("mutate requests = %d, want 1", len(dst.requests))
	}
	body := string(dst.requests[0].body)
	if !strings.Contains(body, `"b"`) || strings.Contains(body, `"a"`) {
		t.Errorf("mutate body = %s, want only b", body)
	}
	if got := string(dst.docs["a"]["title"]); got != `"already here"` {
		t.Errorf("a title = %s after --missing, want the target's own", got)
	}

	code, _, stderr = runImportForTest(t, dst.ctx(), globals{}, path, "--missing", "--overwrite")
	if code != exitUsage {
		t.Errorf("--missing --overwrite exit = %d, want %d; stderr=%s", code, exitUsage, stderr)
	}
}

// BATCHING (criterion 3). No request carries more than 1000 mutations or more
// bytes than the cap, and a published row's two mutations never split.
func TestRunImportBatchesStayUnderMutateLimits(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "backup.ndjson")
	var b strings.Builder
	for n := 0; n < 1200; n++ {
		fmt.Fprintf(&b, `{"_id":"p-%04d","_type":"post","title":"%s"}`+"\n", n, strings.Repeat("x", 100))
	}
	for n := 0; n < 300; n++ {
		fmt.Fprintf(&b, `{"_id":"drafts.d-%04d","_type":"post","title":"draft"}`+"\n", n)
	}
	if err := os.WriteFile(path, []byte(b.String()), 0o644); err != nil {
		t.Fatal(err)
	}

	dst := newImportFakeServer(t)
	code, _, stderr := runImportForTest(t, dst.ctx(), globals{}, path)
	if code != exitOK {
		t.Fatalf("import exit = %d; stderr=%s", code, stderr)
	}
	total := 0
	for k, r := range dst.requests {
		if r.mutations > importMaxMutations {
			t.Errorf("request %d carried %d mutations, over %d", k+1, r.mutations, importMaxMutations)
		}
		total += r.mutations
	}
	// One direct publish per published row, one createOrReplace per draft.
	if total != 1200+300 {
		t.Errorf("sent %d mutations, want %d", total, 1200+300)
	}
	if len(dst.docs) != 1500 {
		t.Errorf("target holds %d documents, want 1500", len(dst.docs))
	}

	// --two-step-publish sends two mutations per published row, and the two
	// never land in different requests (the fake answers 404 for a publish
	// whose draft is not there).
	dstTwo := newImportFakeServer(t)
	code, _, stderr = runImportForTest(t, dstTwo.ctx(), globals{}, path, "--two-step-publish")
	if code != exitOK {
		t.Fatalf("import --two-step-publish exit = %d; stderr=%s", code, stderr)
	}
	total = 0
	for k, r := range dstTwo.requests {
		if r.mutations > importMaxMutations {
			t.Errorf("request %d carried %d mutations, over %d", k+1, r.mutations, importMaxMutations)
		}
		total += r.mutations
	}
	if total != 1200*2+300 || len(dstTwo.docs) != 1500 {
		t.Errorf("--two-step-publish sent %d mutations for %d documents, want %d for 1500", total, len(dstTwo.docs), 1200*2+300)
	}

	// A small byte cap forces many batches; each must fit it.
	dst2 := newImportFakeServer(t)
	const cap = 20_000
	code, _, stderr = runImportForTest(t, dst2.ctx(), globals{}, path, "--batch-bytes", fmt.Sprint(cap))
	if code != exitOK {
		t.Fatalf("import --batch-bytes exit = %d; stderr=%s", code, stderr)
	}
	if len(dst2.requests) < 10 {
		t.Errorf("--batch-bytes %d produced %d requests, want many", cap, len(dst2.requests))
	}
	for k, r := range dst2.requests {
		if r.bytes > cap {
			t.Errorf("request %d is %d bytes, over the %d cap", k+1, r.bytes, cap)
		}
	}
	if len(dst2.docs) != 1500 {
		t.Errorf("target holds %d documents, want 1500", len(dst2.docs))
	}
}

// RESUME (criterion 3). A failed batch names the first line it did not apply,
// and a rerun with --from-line on that line finishes the restore.
func TestRunImportFailedBatchNamesLineAndResumes(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "backup.ndjson")
	var b strings.Builder
	for n := 0; n < 1200; n++ {
		fmt.Fprintf(&b, `{"_id":"p-%04d","_type":"post","title":"t"}`+"\n", n)
	}
	if err := os.WriteFile(path, []byte(b.String()), 0o644); err != nil {
		t.Fatal(err)
	}

	dst := newImportFakeServer(t)
	dst.failOn = 2
	// One connection, so the second request is batch 2.
	code, _, stderr := runImportForTest(t, dst.ctx(), globals{}, path, "--concurrency", "1")
	if code == exitOK {
		t.Fatalf("import with a failing batch exited 0; stderr=%s", stderr)
	}
	// 1000 direct publishes per batch, so batch 2 starts on line 1001.
	if !strings.Contains(stderr, "stopped at line 1001") || !strings.Contains(stderr, "--from-line 1001") {
		t.Fatalf("stderr does not name line 1001 as the resume point:\n%s", stderr)
	}
	if len(dst.docs) != 1000 {
		t.Fatalf("target holds %d documents after the failure, want the first batch's 1000", len(dst.docs))
	}

	dst.failOn = 0
	code, stdout, stderr := runImportForTest(t, dst.ctx(), globals{}, path, "--from-line", "1001")
	if code != exitOK {
		t.Fatalf("resume exit = %d; stderr=%s", code, stderr)
	}
	if !strings.Contains(stdout, "1000 skipped") {
		t.Errorf("resume stdout = %q, want 1000 skipped", stdout)
	}
	if len(dst.docs) != 1200 {
		t.Errorf("target holds %d documents after the resume, want 1200", len(dst.docs))
	}
}

// A backup the server cut short ends with the export's incomplete marker. The
// import must refuse it before writing anything.
func TestRunImportRefusesIncompleteExportMarker(t *testing.T) {
	path := filepath.Join(t.TempDir(), "backup.ndjson")
	body := `{"_id":"a","_type":"post","title":"t"}` + "\n" + `{"_barkpark_export":"incomplete","documents":1}` + "\n"
	if err := os.WriteFile(path, []byte(body), 0o644); err != nil {
		t.Fatal(err)
	}
	dst := newImportFakeServer(t)
	code, _, stderr := runImportForTest(t, dst.ctx(), globals{}, path)
	if code != exitValidation {
		t.Fatalf("exit = %d, want %d; stderr=%s", code, exitValidation, stderr)
	}
	if !strings.Contains(stderr, "line 2") || !strings.Contains(stderr, "incomplete marker") {
		t.Errorf("stderr = %q, want it to name line 2 and the incomplete marker", stderr)
	}
	if len(dst.requests) != 0 {
		t.Errorf("sent %d mutate requests for a refused file", len(dst.requests))
	}
}

// A backup whose sidecar disagrees with it is truncated or edited; the import
// refuses it.
func TestRunImportRefusesFileThatDoesNotMatchItsSidecar(t *testing.T) {
	src := newImportFakeServer(t)
	seedRoundTripSource(src)
	backup := importExportTo(t, src)
	raw, err := os.ReadFile(backup)
	if err != nil {
		t.Fatal(err)
	}
	lines := strings.SplitAfter(string(raw), "\n")
	if err := os.WriteFile(backup, []byte(strings.Join(lines[:2], "")), 0o644); err != nil {
		t.Fatal(err)
	}
	dst := newImportFakeServer(t)
	code, _, stderr := runImportForTest(t, dst.ctx(), globals{}, backup)
	if code != exitValidation || !strings.Contains(stderr, "does not match its sidecar") {
		t.Fatalf("exit = %d, stderr = %q; want a sidecar refusal", code, stderr)
	}
	if len(dst.requests) != 0 {
		t.Errorf("sent %d mutate requests for a refused file", len(dst.requests))
	}
}

func TestRunImportHelpAndUsage(t *testing.T) {
	var so, se bytes.Buffer
	if code := runImport(newWriter(&so, &se), globals{help: true}, manifest.Context{}, nil); code != exitOK {
		t.Fatalf("--help exit = %d", code)
	}
	for _, want := range []string{"--dry-run", "--overwrite", "--from-line", "--concurrency", "--two-step-publish", "--no-resume", `"publish": true`, "createOrReplace + publish", "1000 mutations", importJournalSuffix} {
		if !strings.Contains(so.String(), want) {
			t.Errorf("import --help does not mention %q", want)
		}
	}
	so.Reset()
	se.Reset()
	if code := runImport(newWriter(&so, &se), globals{}, manifest.Context{}, nil); code != exitUsage {
		t.Errorf("no file: exit = %d, want %d", code, exitUsage)
	}
}

// RESTORE (task-419052f535f92f4b). Every mutate body asks the server to write
// the documents as exported, and a server that does not read the flag is named
// once on stderr.
func TestRunImportSendsRestoreAndNotesAnOldServer(t *testing.T) {
	src := newImportFakeServer(t)
	seedRoundTripSource(src)
	backup := importExportTo(t, src)

	dst := newImportFakeServer(t)
	code, _, stderr := runImportForTest(t, dst.ctx(), globals{}, backup)
	if code != exitOK {
		t.Fatalf("import exit = %d; stderr=%s", code, stderr)
	}
	var body struct {
		Restore *bool `json:"restore"`
	}
	if err := json.Unmarshal(dst.requests[0].body, &body); err != nil || body.Restore == nil || !*body.Restore {
		t.Fatalf("mutate body = %s, want restore: true", dst.requests[0].body)
	}
	if strings.Contains(stderr, "does not read `restore`") {
		t.Errorf("stderr names an old server for a current one: %s", stderr)
	}

	// Three documents of about 600 bytes each, so a 1024-byte cap sends three
	// batches.
	big := filepath.Join(t.TempDir(), "big.ndjson")
	var lines []string
	for i := 1; i <= 3; i++ {
		lines = append(lines, fmt.Sprintf(`{"_id":"big-%d","_type":"post","title":%q}`, i, strings.Repeat("x", 600)))
	}
	if err := os.WriteFile(big, []byte(strings.Join(lines, "\n")+"\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	old := newImportFakeServer(t)
	old.oldServer = true
	code, _, stderr = runImportForTest(t, old.ctx(), globals{}, big, "--batch-bytes", "1024")
	if code != exitOK {
		t.Fatalf("import exit = %d; stderr=%s", code, stderr)
	}
	if len(old.requests) < 2 {
		t.Fatalf("mutate requests = %d, want several for the note to be shown once", len(old.requests))
	}
	if n := strings.Count(stderr, "does not read `restore`"); n != 1 {
		t.Errorf("old-server note shown %d times, want 1; stderr=%s", n, stderr)
	}
}

// SHRINK (task-b90ed463fad4488c). A batch the server cannot finish is sent
// again at half its documents until it fits, the rest of the run keeps that
// size, every document lands, and the report names the size it ended with.
func TestRunImportHalvesABatchTheServerCannotFinish(t *testing.T) {
	for _, status := range []int{http.StatusServiceUnavailable, http.StatusGatewayTimeout, http.StatusRequestEntityTooLarge} {
		t.Run(fmt.Sprint(status), func(t *testing.T) {
			dir := t.TempDir()
			path := filepath.Join(dir, "backup.ndjson")
			var b strings.Builder
			for n := 0; n < 40; n++ {
				fmt.Fprintf(&b, `{"_id":"p-%04d","_type":"post","title":"t"}`+"\n", n)
			}
			if err := os.WriteFile(path, []byte(b.String()), 0o644); err != nil {
				t.Fatal(err)
			}
			dst := newImportFakeServer(t)
			// One direct publish per row: 40 and 20 rows fail, 10 fit.
			dst.slowOver, dst.slowStatus = 10, status
			code, stdout, stderr := runImportForTest(t, dst.ctx(), globals{}, path)
			if code != exitOK {
				t.Fatalf("import exit = %d; stdout=%s stderr=%s", code, stdout, stderr)
			}
			if len(dst.docs) != 40 {
				t.Fatalf("target holds %d documents, want 40", len(dst.docs))
			}
			for _, want := range []string{"Sending 20 documents per batch", "Sending 10 documents per batch"} {
				if !strings.Contains(stderr, want) {
					t.Errorf("stderr does not say %q:\n%s", want, stderr)
				}
			}
			if !strings.Contains(stdout, "in 4 batch(es)") || !strings.Contains(stdout, "ended at 10 documents per batch") {
				t.Errorf("stdout = %q, want 4 batches and the size it ended with", stdout)
			}
		})
	}
}

// task-61dbf8a21cd155d1: a database pool timeout during an import batch now
// answers the server's real 503 envelope, code storage_unavailable with reason
// connection_unavailable and its own hint. Before the fix it was a 500
// internal_error and the import stopped. The client halves the batch and
// finishes.
func TestRunImportHalvesABatchOnAPoolTimeout(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "backup.ndjson")
	var b strings.Builder
	for n := 0; n < 40; n++ {
		fmt.Fprintf(&b, `{"_id":"p-%04d","_type":"post","title":"t"}`+"\n", n)
	}
	if err := os.WriteFile(path, []byte(b.String()), 0o644); err != nil {
		t.Fatal(err)
	}
	dst := newImportFakeServer(t)
	dst.slowOver, dst.slowStatus = 10, http.StatusServiceUnavailable
	dst.slowBody = `{"error":{"code":"storage_unavailable","reason":"connection_unavailable",` +
		`"message":"the database connection pool timed out before this request finished.",` +
		`"hint":"Transient: the database connection dropped mid-write.","request_id":"req-1"}}`
	code, stdout, stderr := runImportForTest(t, dst.ctx(), globals{}, path)
	if code != exitOK {
		t.Fatalf("import exit = %d; stdout=%s stderr=%s", code, stdout, stderr)
	}
	if len(dst.docs) != 40 {
		t.Fatalf("target holds %d documents, want 40", len(dst.docs))
	}
	if !strings.Contains(stderr, "HTTP 503 storage_unavailable") || !strings.Contains(stderr, "Sending 10 documents per batch") {
		t.Errorf("stderr does not show the 503 retry at a smaller size:\n%s", stderr)
	}
}

// A single document the server still cannot finish stops the run with the
// usual resume point, so the run stays resumable.
func TestRunImportStopsWhenOneDocumentCannotFinish(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "backup.ndjson")
	if err := os.WriteFile(path, []byte(`{"_id":"a","_type":"post"}`+"\n"+`{"_id":"b","_type":"post"}`+"\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	dst := newImportFakeServer(t)
	// Two-step rows are two mutations each, so even one document is over.
	dst.slowOver, dst.slowStatus = 1, http.StatusServiceUnavailable
	code, _, stderr := runImportForTest(t, dst.ctx(), globals{}, path, "--two-step-publish")
	if code == exitOK {
		t.Fatalf("import exited 0; stderr=%s", stderr)
	}
	if !strings.Contains(stderr, "Sending 1 documents per batch") || !strings.Contains(stderr, "--from-line 1") {
		t.Errorf("stderr does not shrink to one and name the resume line:\n%s", stderr)
	}
}

// refusesDirect reports whether body carries a direct publish of a type in
// refuseDirect.
func (f *importFakeServer) refusesDirect(body []byte) bool {
	f.mu.Lock()
	refused := f.refuseDirect
	f.mu.Unlock()
	if len(refused) == 0 {
		return false
	}
	var req struct {
		Mutations []map[string]json.RawMessage `json:"mutations"`
	}
	if json.Unmarshal(body, &req) != nil {
		return false
	}
	for _, m := range req.Mutations {
		if string(m["publish"]) != "true" {
			continue
		}
		var doc struct {
			Type string `json:"_type"`
		}
		if json.Unmarshal(m["createOrReplace"], &doc) == nil && refused[doc.Type] {
			return true
		}
	}
	return false
}
