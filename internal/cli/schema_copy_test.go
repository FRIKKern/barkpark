package cli

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// schemaFakeServer adds the schema routes to an importFakeServer: the list
// with a schemaHash per schema, and the upsert. It records the order of the
// writes it gets, so a test can tell the schemas went before the documents.
type schemaFakeServer struct {
	*importFakeServer
	srv *httptest.Server

	mu       sync.Mutex
	schemas  map[string]map[string]any
	order    []string // "schema:<name>" or "mutate", per write
	throttle int      // answer this many schema writes with 429 first
	missing  bool     // every schema route answers 404, as for a missing workspace
	old      bool     // ignores ?definition=stored, as a server without that read
}

// schemaServedField is a field as the default list serves it: each member of
// `of` is cut down to type, to and name, as the real server does.
func schemaServedField(f any) any {
	m, ok := f.(map[string]any)
	if !ok {
		return f
	}
	of, ok := m["of"].([]any)
	if !ok {
		return m
	}
	out := map[string]any{}
	for k, v := range m {
		out[k] = v
	}
	cut := []any{}
	for _, member := range of {
		mm, _ := member.(map[string]any)
		c := map[string]any{}
		for _, k := range []string{"type", "to", "name"} {
			if v, ok := mm[k]; ok {
				c[k] = v
			}
		}
		cut = append(cut, c)
	}
	out["of"] = cut
	return out
}

func newSchemaFakeServer(t *testing.T) *schemaFakeServer {
	t.Helper()
	s := &schemaFakeServer{importFakeServer: newImportFakeServer(t), schemas: map[string]map[string]any{}}
	s.srv = httptest.NewServer(http.HandlerFunc(s.handle))
	t.Cleanup(s.srv.Close)
	return s
}

func (s *schemaFakeServer) ctx() manifest.Context {
	return manifest.Context{Server: s.srv.URL, Workspace: "ws", Project: "proj", Dataset: "production"}
}

func (s *schemaFakeServer) handle(w http.ResponseWriter, r *http.Request) {
	const route = "/w/ws/p/proj/v1/schemas/production"
	switch {
	case r.URL.Path == route && s.missing:
		w.WriteHeader(http.StatusNotFound)
		_ = json.NewEncoder(w).Encode(map[string]any{"error": map[string]any{"code": "not_found", "message": "workspace not found"}})
	case r.Method == http.MethodGet && r.URL.Path == route:
		stored := r.URL.Query().Get("definition") == "stored" && !s.old
		s.mu.Lock()
		list := []map[string]any{}
		for name, def := range s.schemas {
			out := map[string]any{"schemaHash": "hash-of-" + name}
			for k, v := range def {
				out[k] = v
			}
			if fields, ok := def["fields"].([]any); ok && !stored {
				served := make([]any, 0, len(fields))
				for _, f := range fields {
					served = append(served, schemaServedField(f))
				}
				out["fields"] = served
			}
			list = append(list, out)
		}
		s.mu.Unlock()
		env := map[string]any{"schemas": list, "datasetSchemaHash": "dataset-hash", "_schemaVersion": 1}
		if stored {
			env["definition"] = "stored"
		}
		_ = json.NewEncoder(w).Encode(env)
	case r.Method == http.MethodPost && r.URL.Path == route:
		s.mu.Lock()
		if s.throttle > 0 {
			s.throttle--
			s.mu.Unlock()
			w.Header().Set("Retry-After", "2")
			w.WriteHeader(http.StatusTooManyRequests)
			_ = json.NewEncoder(w).Encode(map[string]any{"error": map[string]any{"code": "rate_limited", "message": "slow down"}})
			return
		}
		s.mu.Unlock()
		body, _ := io.ReadAll(r.Body)
		var def map[string]any
		if err := json.Unmarshal(body, &def); err != nil {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		name, _ := def["name"].(string)
		s.mu.Lock()
		s.schemas[name] = def
		s.order = append(s.order, "schema:"+name)
		s.mu.Unlock()
		w.WriteHeader(http.StatusCreated)
		_ = json.NewEncoder(w).Encode(def)
	case r.Method == http.MethodPost && strings.HasPrefix(r.URL.Path, "/w/ws/p/proj/v1/data/mutate/"):
		s.mu.Lock()
		s.order = append(s.order, "mutate")
		s.mu.Unlock()
		s.importFakeServer.handle(w, r)
	default:
		s.importFakeServer.handle(w, r)
	}
}

// schemaCopySource is a source with two schemas and two documents, exported
// with --schemas into a temp dir.
func schemaCopySource(t *testing.T) (backup, schemasPath string) {
	t.Helper()
	src := newSchemaFakeServer(t)
	src.schemas["post"] = map[string]any{"name": "post", "title": "Post", "fields": []any{map[string]any{"name": "title", "type": "string"}}}
	src.schemas["author"] = map[string]any{"name": "author", "title": "Author", "fields": []any{map[string]any{"name": "name", "type": "string"}}}
	src.seed("post-1", "post", map[string]any{"title": "One"})
	src.seed("author-1", "author", map[string]any{"name": "Ada"})
	dir := t.TempDir()
	backup = filepath.Join(dir, "backup.ndjson")
	schemasPath = filepath.Join(dir, "schemas.json")
	var so, se strings.Builder
	if code := runExport(newWriter(&so, &se), globals{}, src.ctx(), []string{"--out", backup, "--schemas", schemasPath}); code != exitOK {
		t.Fatalf("export exit = %d; stderr=%s", code, se.String())
	}
	if !strings.Contains(se.String(), "exported 2 schema(s)") {
		t.Errorf("export stderr = %s, want the schema count", se.String())
	}
	return backup, schemasPath
}

// SCHEMAS TRAVEL WITH THE DATA (task-cdd4555f010c1893). One export with
// --schemas and one import with --schemas copy a dataset to an empty target:
// every schema arrives without the source's schemaHash, all schemas are
// written before the first document, and no per-schema apply is needed.
func TestExportImportSchemasCopiesEverySchemaBeforeTheDocuments(t *testing.T) {
	backup, schemasPath := schemaCopySource(t)

	raw, err := os.ReadFile(schemasPath)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(raw), "schemaHash") {
		t.Errorf("schema file keeps the source's schemaHash: %s", raw)
	}

	dst := newSchemaFakeServer(t)
	code, stdout, stderr := runImportForTest(t, dst.ctx(), globals{}, backup, "--schemas", schemasPath)
	if code != exitOK {
		t.Fatalf("import exit = %d; stdout=%s stderr=%s", code, stdout, stderr)
	}
	if len(dst.schemas) != 2 || dst.schemas["post"] == nil || dst.schemas["author"] == nil {
		t.Fatalf("target schemas = %v, want post and author", dst.schemas)
	}
	if _, ok := dst.schemas["post"]["schemaHash"]; ok {
		t.Error("the import sent schemaHash to the target")
	}
	if len(dst.order) < 3 || dst.order[0] == "mutate" || dst.order[1] == "mutate" || dst.order[2] != "mutate" {
		t.Errorf("write order = %v, want both schemas before the first mutate", dst.order)
	}
	if _, ok := dst.docs["post-1"]; !ok {
		t.Error("post-1 was not imported")
	}
	if !strings.Contains(stderr, "applied 2 schema(s)") {
		t.Errorf("import stderr = %s, want the schema count", stderr)
	}

	// A second run with --overwrite applies the same schemas again and
	// changes nothing.
	if code, stdout, stderr := runImportForTest(t, dst.ctx(), globals{}, backup, "--schemas", schemasPath, "--overwrite"); code != exitOK {
		t.Fatalf("second import exit = %d; stdout=%s stderr=%s", code, stdout, stderr)
	}
	if len(dst.schemas) != 2 {
		t.Errorf("target schemas after a re-run = %d, want 2", len(dst.schemas))
	}
}

// The dry run names the schema count and writes no schema.
func TestImportSchemasDryRunWritesNothing(t *testing.T) {
	backup, schemasPath := schemaCopySource(t)
	dst := newSchemaFakeServer(t)
	code, stdout, stderr := runImportForTest(t, dst.ctx(), globals{}, backup, "--schemas", schemasPath, "--dry-run")
	if code != exitOK {
		t.Fatalf("dry run exit = %d; stdout=%s stderr=%s", code, stdout, stderr)
	}
	if !strings.Contains(stdout, "2 schema(s) from") {
		t.Errorf("dry run stdout = %s, want the schema count", stdout)
	}
	if len(dst.order) != 0 {
		t.Errorf("dry run wrote %v", dst.order)
	}
}

// A 429 on a schema write waits out Retry-After and sends the same schema
// again, so the copy finishes without a manual step.
func TestImportSchemasRetriesAfter429(t *testing.T) {
	var slept time.Duration
	oldSleep := mediaSleep
	mediaSleep = func(d time.Duration) { slept += d }
	t.Cleanup(func() { mediaSleep = oldSleep })

	backup, schemasPath := schemaCopySource(t)
	dst := newSchemaFakeServer(t)
	dst.throttle = 2
	code, stdout, stderr := runImportForTest(t, dst.ctx(), globals{}, backup, "--schemas", schemasPath)
	if code != exitOK {
		t.Fatalf("import exit = %d; stdout=%s stderr=%s", code, stdout, stderr)
	}
	if len(dst.schemas) != 2 {
		t.Errorf("target schemas = %d, want 2", len(dst.schemas))
	}
	if slept < 4*time.Second {
		t.Errorf("waited %s, want at least the two Retry-After values of 2 s", slept)
	}
	if !strings.Contains(stderr, "answered 429 to 2 schema write(s)") {
		t.Errorf("import stderr = %s, want the 429 count", stderr)
	}
}

// A target without the workspace refuses the first schema. The import names
// `bp workspace create` and writes no document.
func TestImportSchemasMissingWorkspaceNamesTheFix(t *testing.T) {
	backup, schemasPath := schemaCopySource(t)
	dst := newSchemaFakeServer(t)
	dst.missing = true
	code, stdout, stderr := runImportForTest(t, dst.ctx(), globals{}, backup, "--schemas", schemasPath)
	if code == exitOK {
		t.Fatalf("import exit = 0, want a refusal; stdout=%s", stdout)
	}
	if !strings.Contains(stdout+stderr, "bp workspace create ws") {
		t.Errorf("import output lacks the workspace hint: %s %s", stdout, stderr)
	}
	if len(dst.docs) != 0 {
		t.Errorf("target holds %d documents, want none", len(dst.docs))
	}
}

// A file that is not a schema export is refused before anything is written.
func TestImportSchemasRefusesAFileWithoutNames(t *testing.T) {
	backup, _ := schemaCopySource(t)
	bad := filepath.Join(t.TempDir(), "bad.json")
	if err := os.WriteFile(bad, []byte(`{"schemas":[{"title":"no name"}]}`), 0o644); err != nil {
		t.Fatal(err)
	}
	dst := newSchemaFakeServer(t)
	code, _, _ := runImportForTest(t, dst.ctx(), globals{}, backup, "--schemas", bad)
	if code != exitValidation {
		t.Fatalf("import exit = %d, want %d", code, exitValidation)
	}
	if len(dst.order) != 0 {
		t.Errorf("a refused import wrote %v", dst.order)
	}
}

// PART OF A DATASET (task-38f43e680192393f). --type takes several types as a
// comma list or a repeated flag. The export writes only documents of those
// types, one request per type in the order named, and --schemas writes only
// their schemas. A named type with no schema is reported, not invented.
func TestExportSeveralTypesWritesOnlyThoseTypesAndSchemas(t *testing.T) {
	src := newSchemaFakeServer(t)
	for _, name := range []string{"post", "author", "comment"} {
		src.schemas[name] = map[string]any{"name": name, "fields": []any{map[string]any{"name": "title", "type": "string"}}}
	}
	src.seed("post-1", "post", map[string]any{"title": "One"})
	src.seed("drafts.post-2", "post", map[string]any{"title": "Two"})
	src.seed("author-1", "author", map[string]any{"name": "Ada"})
	src.seed("comment-1", "comment", map[string]any{"title": "Left out"})

	dir := t.TempDir()
	backup := filepath.Join(dir, "backup.ndjson")
	schemasPath := filepath.Join(dir, "schemas.json")
	var so, se strings.Builder
	code := runExport(newWriter(&so, &se), globals{}, src.ctx(),
		[]string{"--out", backup, "--schemas", schemasPath, "--type", "author,post", "--type", "post", "--type", "mediaAsset"})
	if code != exitOK {
		t.Fatalf("export exit = %d; stderr=%s", code, se.String())
	}

	raw, err := os.ReadFile(backup)
	if err != nil {
		t.Fatal(err)
	}
	var gotTypes []string
	for _, line := range strings.Split(strings.TrimSpace(string(raw)), "\n") {
		var head struct {
			Type string `json:"_type"`
		}
		if err := json.Unmarshal([]byte(line), &head); err != nil {
			t.Fatalf("line %q: %v", line, err)
		}
		gotTypes = append(gotTypes, head.Type)
	}
	if strings.Join(gotTypes, ",") != "author,post,post" {
		t.Errorf("exported types = %v, want author, then both posts, and no comment", gotTypes)
	}
	if !strings.Contains(se.String(), "exported 3 documents") || !strings.Contains(se.String(), "of type author, post, mediaAsset") {
		t.Errorf("export stderr = %s, want the count and the types", se.String())
	}

	sc, err := readSchemaCopy(schemasPath)
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, s := range sc.Schemas {
		names = append(names, schemaCopyName(s))
	}
	sort.Strings(names)
	if strings.Join(names, ",") != "author,post" {
		t.Errorf("schema file holds %v, want author and post only", names)
	}
	if !strings.Contains(se.String(), "no schema for type mediaAsset") {
		t.Errorf("export stderr = %s, want the type without a schema named", se.String())
	}

	var meta exportMeta
	metaRaw, _ := os.ReadFile(backup + exportMetaSuffix)
	if err := json.Unmarshal(metaRaw, &meta); err != nil {
		t.Fatal(err)
	}
	if strings.Join(meta.Types, ",") != "author,post,mediaAsset" || meta.Documents != 3 {
		t.Errorf("sidecar = %+v, want the three types and 3 documents", meta)
	}

	// The partial file imports into an empty target with its schemas.
	dst := newSchemaFakeServer(t)
	if code, stdout, stderr := runImportForTest(t, dst.ctx(), globals{}, backup, "--schemas", schemasPath); code != exitOK {
		t.Fatalf("import exit = %d; stdout=%s stderr=%s", code, stdout, stderr)
	}
	if len(dst.schemas) != 2 || len(dst.docs) != 3 {
		t.Errorf("target holds %d schemas and %d documents, want 2 and 3", len(dst.schemas), len(dst.docs))
	}
}

func TestExportTypeRefusesAnEmptyName(t *testing.T) {
	src := newSchemaFakeServer(t)
	var so, se strings.Builder
	if code := runExport(newWriter(&so, &se), globals{}, src.ctx(), []string{"--type", "post,,author"}); code == exitOK {
		t.Fatalf("export exit = 0, want a usage error")
	}
}

// task-5b5fdb17a8a70795: with --type, --schemas writes the named types and
// every schema they reach. The shapes are the ones the gyl schemas use: an
// object field (namedType), array and block members (of[].namedType,
// blocks.of[].namedType), a reference annotation inside a block
// (blocks.annotations[].fields[].to[].type) and a reference array (of.refType).
// Objects that name each other end the walk, and a schema nothing reaches
// stays out.
func TestExportTypedSchemasIncludeEverySchemaTheTypesUse(t *testing.T) {
	src := newSchemaFakeServer(t)
	obj := func(name string, fields ...any) map[string]any {
		return map[string]any{"name": name, "kind": "object", "fields": fields}
	}
	src.schemas["book"] = map[string]any{"name": "book", "kind": "document", "fields": []any{
		map[string]any{"name": "cover", "type": "object", "namedType": "coverImage"},
		map[string]any{"name": "parts", "type": "array", "of": []any{map[string]any{"type": "object", "namedType": "part"}}},
		map[string]any{"name": "body", "type": "richText", "blocks": map[string]any{
			"of": []any{map[string]any{"namedType": "callout"}},
			"annotations": []any{map[string]any{"name": "link", "fields": []any{
				map[string]any{"name": "target", "type": "reference", "to": []any{map[string]any{"type": "author"}}},
			}}},
		}},
		map[string]any{"name": "related", "type": "array", "of": map[string]any{"type": "reference", "refType": "series"}},
	}}
	src.schemas["coverImage"] = obj("coverImage", map[string]any{"name": "alt", "type": "string"})
	src.schemas["part"] = obj("part", map[string]any{"name": "next", "type": "object", "namedType": "section"})
	src.schemas["section"] = obj("section", map[string]any{"name": "back", "type": "object", "namedType": "part"})
	src.schemas["callout"] = obj("callout", map[string]any{"name": "tone", "type": "string"})
	src.schemas["author"] = map[string]any{"name": "author", "kind": "document", "fields": []any{
		map[string]any{"name": "bio", "type": "object", "namedType": "bioBlock"},
	}}
	src.schemas["bioBlock"] = obj("bioBlock", map[string]any{"name": "text", "type": "string"})
	src.schemas["series"] = map[string]any{"name": "series", "kind": "document", "fields": []any{}}
	src.schemas["unrelated"] = obj("unrelated", map[string]any{"name": "x", "type": "string"})
	src.schemas["pensumCatalogue"] = map[string]any{"name": "pensumCatalogue", "kind": "document", "fields": []any{
		map[string]any{"name": "title", "type": "string"},
	}}
	src.seed("book-1", "book", map[string]any{"title": "One"})

	dir := t.TempDir()
	schemasPath := filepath.Join(dir, "schemas.json")
	var so, se strings.Builder
	code := runExport(newWriter(&so, &se), globals{}, src.ctx(),
		[]string{"--out", filepath.Join(dir, "backup.ndjson"), "--schemas", schemasPath, "--type", "book"})
	if code != exitOK {
		t.Fatalf("export exit = %d; stderr=%s", code, se.String())
	}
	sc, err := readSchemaCopy(schemasPath)
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, s := range sc.Schemas {
		names = append(names, schemaCopyName(s))
	}
	sort.Strings(names)
	want := "author,bioBlock,book,callout,coverImage,part,section,series"
	if strings.Join(names, ",") != want {
		t.Errorf("schema file holds %v, want %s", names, want)
	}
	if !strings.Contains(se.String(), "use 7 more schema(s), written too") {
		t.Errorf("stderr does not name the schemas added: %s", se.String())
	}
	if !strings.Contains(se.String(), "holds 8 of the 10 schemas") {
		t.Errorf("stderr does not say the file is a subset: %s", se.String())
	}

	// A type that uses no other schema still writes only itself, and a
	// file with every schema says nothing about a subset.
	var so2, se2 strings.Builder
	code = runExport(newWriter(&so2, &se2), globals{}, src.ctx(),
		[]string{"--out", filepath.Join(dir, "cat.ndjson"), "--schemas", schemasPath, "--type", "pensumCatalogue"})
	if code != exitOK {
		t.Fatalf("export exit = %d; stderr=%s", code, se2.String())
	}
	sc, _ = readSchemaCopy(schemasPath)
	if len(sc.Schemas) != 1 || strings.Contains(se2.String(), "more schema") {
		t.Errorf("pensumCatalogue alone wrote %d schemas; stderr=%s", len(sc.Schemas), se2.String())
	}
}

// The default schema list cuts each array member down to type, to and name.
// Export reads the stored form, so a copy keeps a member's nested fields, and
// a server that cannot send the stored form fails the export.
func TestExportImportSchemasKeepsNestedMemberFields(t *testing.T) {
	src := newSchemaFakeServer(t)
	src.schemas["page"] = map[string]any{"name": "page", "fields": []any{
		map[string]any{"name": "sections", "type": "array", "of": []any{
			map[string]any{"type": "object", "name": "hero", "fields": []any{
				map[string]any{"name": "heading", "type": "string"},
				map[string]any{"name": "cta", "type": "url"},
			}},
		}},
		map[string]any{"name": "seo", "type": "seo"},
	}}
	src.schemas["seo"] = map[string]any{"name": "seo", "kind": "object", "fields": []any{map[string]any{"name": "title", "type": "string"}}}
	src.schemas["other"] = map[string]any{"name": "other", "fields": []any{}}
	src.seed("page-1", "page", map[string]any{"title": "Home"})

	dir := t.TempDir()
	backup := filepath.Join(dir, "backup.ndjson")
	schemasPath := filepath.Join(dir, "schemas.json")
	var so, se strings.Builder
	if code := runExport(newWriter(&so, &se), globals{}, src.ctx(), []string{"--out", backup, "--schemas", schemasPath, "--type", "page"}); code != exitOK {
		t.Fatalf("export exit = %d; stderr=%s", code, se.String())
	}
	sc, err := readSchemaCopy(schemasPath)
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, s := range sc.Schemas {
		names = append(names, schemaCopyName(s))
	}
	sort.Strings(names)
	if strings.Join(names, ",") != "page,seo" {
		t.Errorf("schema file holds %v, want page and the seo object it uses", names)
	}

	dst := newSchemaFakeServer(t)
	if code, stdout, stderr := runImportForTest(t, dst.ctx(), globals{}, backup, "--schemas", schemasPath); code != exitOK {
		t.Fatalf("import exit = %d; stdout=%s stderr=%s", code, stdout, stderr)
	}
	got, _ := json.Marshal(dst.schemas["page"]["fields"])
	want, _ := json.Marshal(src.schemas["page"]["fields"])
	if string(got) != string(want) {
		t.Errorf("target page fields = %s, want the source's %s", got, want)
	}

	old := newSchemaFakeServer(t)
	old.old = true
	old.schemas["page"] = src.schemas["page"]
	var so2, se2 strings.Builder
	if code := runExport(newWriter(&so2, &se2), globals{}, old.ctx(), []string{"--out", filepath.Join(dir, "old.ndjson"), "--schemas", filepath.Join(dir, "old.json")}); code == exitOK {
		t.Fatalf("export from a server without the stored read exit = 0, want a refusal")
	}
	if !strings.Contains(se2.String(), "did not send the schemas as stored") {
		t.Errorf("stderr = %s, want the stored-form refusal", se2.String())
	}
	if _, err := os.Stat(filepath.Join(dir, "old.json")); err == nil {
		t.Error("the refused export wrote a schema file")
	}
}
