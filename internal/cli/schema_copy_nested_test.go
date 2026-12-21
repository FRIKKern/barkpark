package cli

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// inProcessServers answers each request with the handler for its host, in
// this process: no socket is opened, loopback included.
type inProcessServers map[string]http.Handler

func (s inProcessServers) RoundTrip(r *http.Request) (*http.Response, error) {
	h := s[r.URL.Host]
	if h == nil {
		return nil, fmt.Errorf("no in-process server for %s", r.URL.Host)
	}
	if r.Body == nil {
		r.Body = http.NoBody
	}
	defer r.Body.Close()
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, r)
	resp := rec.Result()
	// A real server frames its body; bp refuses an unframed export stream.
	resp.ContentLength = int64(rec.Body.Len())
	resp.Request = r
	return resp, nil
}

// useInProcessServers sends every bp request in the test to servers: the
// default transport (which apiclient and the dispatch client build on) and
// each import sender's transport get it as their http handler, and the
// schema import client uses it directly.
func useInProcessServers(t *testing.T, servers inProcessServers) {
	t.Helper()
	transport := func() *http.Transport {
		tr := &http.Transport{}
		tr.RegisterProtocol("http", servers)
		return tr
	}
	prevDefault, prevImport, prevClient := http.DefaultTransport, newImportTransport, newSchemaCopyClient
	http.DefaultTransport = transport()
	newImportTransport = transport
	newSchemaCopyClient = func() *http.Client { return &http.Client{Transport: servers} }
	t.Cleanup(func() {
		http.DefaultTransport = prevDefault
		newImportTransport = prevImport
		newSchemaCopyClient = prevClient
	})
}

// newInProcessSchemaServer is a schemaFakeServer with no listener, reached
// at http://host through useInProcessServers.
func newInProcessSchemaServer(t *testing.T, host string) (*schemaFakeServer, manifest.Context) {
	t.Helper()
	s := &schemaFakeServer{
		importFakeServer: &importFakeServer{t: t, docs: map[string]map[string]json.RawMessage{}},
		schemas:          map[string]map[string]any{},
	}
	return s, manifest.Context{Server: "http://" + host, Workspace: "ws", Project: "proj", Dataset: "production"}
}

// schemaServedMembers cuts each member of every field's `of` and `to` down
// to type, to and name, as the default list serves them and as an older bp
// wrote them to an export file.
func schemaServedMembers(fields []any) []any {
	out := make([]any, 0, len(fields))
	for _, f := range fields {
		m, ok := f.(map[string]any)
		if !ok {
			out = append(out, f)
			continue
		}
		c := map[string]any{}
		for k, v := range m {
			c[k] = v
		}
		for _, key := range []string{"of", "to"} {
			if list, ok := m[key].([]any); ok {
				c[key] = schemaElementSpecs(list)
			}
		}
		out = append(out, c)
	}
	return out
}

func schemaCopyJSON(v any) string {
	b, _ := json.Marshal(v)
	return string(b)
}

// ROUND TRIP KEEPS NESTED MEMBERS (#26318). export --schemas then
// import --schemas copies an array member's nested fields and a reference's
// `to` members whole, and the file says it holds the stored form. A file
// from an older export, whose members are cut down to type, to and name, is
// refused before any write rather than replacing what the target stores.
func TestExportImportSchemasRoundTripKeepsNestedMembers(t *testing.T) {
	const srcHost, dstHost = "localhost:18101", "localhost:18102"
	src, srcCtx := newInProcessSchemaServer(t, srcHost)
	dst, dstCtx := newInProcessSchemaServer(t, dstHost)
	useInProcessServers(t, inProcessServers{srcHost: http.HandlerFunc(src.handle), dstHost: http.HandlerFunc(dst.handle)})

	src.schemas["page"] = map[string]any{"name": "page", "fields": []any{
		map[string]any{"name": "sections", "type": "array", "of": []any{
			map[string]any{"type": "object", "name": "hero", "title": "Hero", "fields": []any{
				map[string]any{"name": "heading", "type": "string"},
				map[string]any{"name": "cta", "type": "url"},
			}},
			map[string]any{"type": "reference", "name": "related", "title": "Related", "to": []any{map[string]any{"type": "page"}}},
		}},
		map[string]any{"name": "owner", "type": "reference", "to": []any{
			map[string]any{"type": "person", "title": "Person", "options": map[string]any{"filter": "active == true"}},
		}},
	}}
	src.schemas["person"] = map[string]any{"name": "person", "fields": []any{map[string]any{"name": "name", "type": "string"}}}
	src.seed("page-1", "page", map[string]any{"title": "Home"})
	src.seed("person-1", "person", map[string]any{"name": "Ada"})
	wantPage := schemaCopyJSON(src.schemas["page"]["fields"])

	dir := t.TempDir()
	backup := filepath.Join(dir, "backup.ndjson")
	schemasPath := filepath.Join(dir, "schemas.json")
	var so, se strings.Builder
	if code := runExport(newWriter(&so, &se), globals{}, srcCtx, []string{"--out", backup, "--schemas", schemasPath}); code != exitOK {
		t.Fatalf("export exit = %d; stderr=%s", code, se.String())
	}
	sc, err := readSchemaCopy(schemasPath)
	if err != nil {
		t.Fatal(err)
	}
	var mark struct {
		Definition string `json:"definition"`
	}
	if raw, err := os.ReadFile(schemasPath); err != nil || json.Unmarshal(raw, &mark) != nil || mark.Definition != "stored" {
		t.Errorf("schema file definition = %q, want \"stored\" (err %v)", mark.Definition, err)
	}

	// The round trip: the target ends up with the source's members whole.
	code, stdout, stderr := runImportForTest(t, dstCtx, globals{}, backup, "--schemas", schemasPath)
	if code != exitOK {
		t.Fatalf("import exit = %d; stdout=%s stderr=%s", code, stdout, stderr)
	}
	if got := schemaCopyJSON(dst.schemas["page"]["fields"]); got != wantPage {
		t.Errorf("target page fields = %s\nwant the source's %s", got, wantPage)
	}
	if _, ok := dst.docs["page-1"]; !ok {
		t.Error("page-1 was not imported")
	}

	// An older export file: no definition mark, members cut down.
	old := map[string]any{"scope": sc.Scope, "schemas": []any{}}
	for _, raw := range sc.Schemas {
		var obj map[string]any
		if err := json.Unmarshal(raw, &obj); err != nil {
			t.Fatal(err)
		}
		if fields, ok := obj["fields"].([]any); ok {
			obj["fields"] = schemaServedMembers(fields)
		}
		old["schemas"] = append(old["schemas"].([]any), obj)
	}
	oldPath := filepath.Join(dir, "old-schemas.json")
	if err := os.WriteFile(oldPath, []byte(schemaCopyJSON(old)), 0o644); err != nil {
		t.Fatal(err)
	}
	writes := len(dst.order)
	for _, extra := range [][]string{{"--dry-run"}, nil} {
		args := append([]string{backup, "--schemas", oldPath, "--overwrite"}, extra...)
		code, stdout, stderr = runImportForTest(t, dstCtx, globals{}, args...)
		if code != exitValidation {
			t.Errorf("import %v of an older cut-down file exit = %d, want %d; stdout=%s stderr=%s", extra, code, exitValidation, stdout, stderr)
		}
		if !strings.Contains(stderr, "page (sections.of, owner.to)") {
			t.Errorf("import %v stderr = %s, want the cut fields of page named", extra, stderr)
		}
	}
	if got := schemaCopyJSON(dst.schemas["page"]["fields"]); got != wantPage {
		t.Errorf("after the older file, target page fields = %s\nwant them kept as %s", got, wantPage)
	}
	if len(dst.order) != writes {
		t.Errorf("the refused import wrote %v", dst.order[writes:])
	}

	// A file without the mark whose members are whole changes nothing the
	// target stores, so it is applied.
	whole := map[string]any{"scope": sc.Scope, "schemas": sc.Schemas}
	wholePath := filepath.Join(dir, "whole-schemas.json")
	if err := os.WriteFile(wholePath, []byte(schemaCopyJSON(whole)), 0o644); err != nil {
		t.Fatal(err)
	}
	if code, stdout, stderr := runImportForTest(t, dstCtx, globals{}, backup, "--schemas", wholePath, "--overwrite"); code != exitOK {
		t.Errorf("import of an unmarked file with whole members exit = %d; stdout=%s stderr=%s", code, stdout, stderr)
	}
	if got := schemaCopyJSON(dst.schemas["page"]["fields"]); got != wantPage {
		t.Errorf("after the whole file, target page fields = %s, want %s", got, wantPage)
	}
}
