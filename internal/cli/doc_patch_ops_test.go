package cli

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

const docPatchOpsManifestJSON = `{"manifest_version": "1", "etag": "test",
  "server": {"name": "test", "base_url": "http://replaced"}, "nouns": [{"name": "doc", "summary": "Documents."}],
  "commands": [
    {"id":"doc.patch","noun":"doc","verb":"patch","summary":"Patch.","auth_tier":"write","writes":true,
     "http":{"method":"POST","path_template":"/v1/data/mutate/:dataset"},
     "args":[{"name":"type","required":true,"type":"string"},{"name":"id","required":true,"type":"string"}],
     "flags":[{"name":"file","type":"file"},{"name":"set","type":"string","repeatable":true}],
     "default_output":"minimal","scoped_prefix":"/w/:workspace_slug/p/:project_slug","mutation_op":"patch","set_key":"set"},
    {"id":"doc.mutate","noun":"doc","verb":"mutate","summary":"Mutate.","auth_tier":"write","writes":true,"batch":true,
     "http":{"method":"POST","path_template":"/v1/data/mutate/:dataset"},
     "flags":[{"name":"file","type":"file"},{"name":"quiet","type":"bool","default":false}],
     "default_output":"minimal","scoped_prefix":"/w/:workspace_slug/p/:project_slug"}]}`

// runDocPatch dispatches `doc patch <tail>` the way Execute does against a
// fake instance, and returns the patch objects the instance received.
func runDocPatch(t *testing.T, g globals, tail ...string) (code int, output string, viaBuiltin bool, patches []map[string]any) {
	t.Helper()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		// A struct would accept "Mutations", but the server requires "mutations".
		var batch map[string][]map[string]map[string]any
		if err := json.Unmarshal(body, &batch); err != nil {
			t.Errorf("decode patch body: %v", err)
		}
		if len(batch) != 1 || len(batch["mutations"]) != 1 {
			t.Errorf("want exactly one mutation under %q, got %s", "mutations", body)
		}
		for _, m := range batch["mutations"] {
			if len(m) != 1 || m["patch"] == nil {
				t.Errorf("want only a patch object, got %v", m)
			}
			patches = append(patches, m["patch"])
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"transactionId":"tx1","results":[{"id":"p1","operation":"update"}]}`))
	}))
	t.Cleanup(srv.Close)
	path := filepath.Join(t.TempDir(), "manifest.json")
	_ = os.WriteFile(path, []byte(strings.Replace(docPatchOpsManifestJSON, "http://replaced", srv.URL, 1)), 0o600)
	ctx := manifest.Context{Server: srv.URL, Token: "tok", Workspace: "acme", Project: "site", Dataset: "production",
		WorkspaceExplicit: true, ProjectExplicit: true}
	var so, se bytes.Buffer
	w := newWriter(&so, &se)
	g.yes, g.manifestPath = true, path
	w.applyGlobals(g)
	if b, ok := lookupNounBuiltin("doc", "patch", g, tail); ok {
		code = b.Run(w, g, ctx, tail)
		return code, so.String() + se.String(), true, patches
	}
	m, err := loadManifest(g, ctx)
	if err != nil {
		t.Fatalf("load manifest: %v", err)
	}
	cmd, _ := m.Tree().Lookup("doc", "patch") // a plain --set: the manifest verb
	code = runCommand(w, g, ctx, m, *cmd, tail)
	return code, so.String() + se.String(), false, patches
}

func TestDocPatchOpsUnsetAndIncTakeTheServerShape(t *testing.T) {
	ops, rest, err := splitDocPatchOps([]string{"post", "p1", "--unset", "a", "--unset=b",
		"--inc", "views=1", "--dec", "stock:=2.5", "--set-if-missing", "tags:=[]", "--", "--inc"})
	if err != nil {
		t.Fatal(err)
	}
	want := map[string]any{
		"unset":        []any{"a", "b"},
		"inc":          map[string]any{"views": float64(1)},
		"dec":          map[string]any{"stock": 2.5},
		"setIfMissing": map[string]any{"tags": []any{}},
	}
	if !reflect.DeepEqual(ops, want) || !reflect.DeepEqual(rest, []string{"post", "p1", "--", "--inc"}) {
		t.Errorf("ops = %#v\nrest = %v", ops, rest)
	}
}

func TestDocPatchOpsSendExactKeys(t *testing.T) {
	for _, tc := range []struct {
		flag, arg, key string
		value          any
	}{
		{"--inc", "views=1", "inc", map[string]any{"views": float64(1)}},
		{"--inc", "views=0", "inc", map[string]any{"views": float64(0)}},
		{"--dec", "stock:=2.5", "dec", map[string]any{"stock": 2.5}},
		{"--dec", "stock= -1.5 ", "dec", map[string]any{"stock": -1.5}},
		{"--unset", "subtitle", "unset", []any{"subtitle"}},
		{"--set-if-missing", "tags:=[]", "setIfMissing", map[string]any{"tags": []any{}}},
	} {
		t.Run(tc.flag, func(t *testing.T) {
			code, out, builtin, patches := runDocPatch(t, globals{}, "post", "p1", tc.flag, tc.arg)
			want := map[string]any{"id": "p1", "type": "post", tc.key: tc.value}
			if !builtin || code != exitOK || len(patches) != 1 || !reflect.DeepEqual(patches[0], want) {
				t.Fatalf("builtin=%v exit=%d sent %#v\nwant one patch %#v\n%s", builtin, code, patches, want, out)
			}
		})
	}
}

func TestDocPatchOpsRefusesANonNumberInc(t *testing.T) {
	for _, bad := range [][]string{{"--inc", "views=many"}, {"--inc", "views"}, {"--dec", "=1"}, {"--inc"}, {"--unset", ""}} {
		if _, _, err := splitDocPatchOps(bad); err == nil {
			t.Errorf("%v was accepted; want a refusal", bad)
		}
	}
	code, out, builtin, patches := runDocPatch(t, globals{}, "post", "p1", "--inc", "views=lots")
	if !builtin || code != exitUsage || len(patches) != 0 {
		t.Errorf("builtin=%v exit=%d sent=%v; want a refusal that sends nothing\n%s", builtin, code, patches, out)
	}
}

func TestDocPatchOpsInvalidNumberStopsWholePatch(t *testing.T) {
	for _, flag := range []string{"--inc", "--dec"} {
		for _, arg := range []string{"views=null", "views:= null ", "views=", "views=   ", "views=lots"} {
			code, out, builtin, patches := runDocPatch(t, globals{}, "post", "p1",
				"--set", "title=x", "--unset", "subtitle", flag, arg)
			if !builtin || code != exitUsage || len(patches) != 0 ||
				!strings.Contains(out, "invalid "+flag) || !strings.Contains(out, "is not a number") {
				t.Errorf("%s %q: builtin=%v exit=%d sent=%v; want a number error and no patch\n%s",
					flag, arg, builtin, code, patches, out)
			}
		}
	}
}

func TestDocPatchSetAloneStaysTheManifestVerb(t *testing.T) {
	if _, ok := lookupNounBuiltin("doc", "patch", globals{help: true}, []string{"post", "p1", "--unset", "a"}); ok {
		t.Error("--help must stay with the manifest verb's help")
	}
	_, out, builtin, patches := runDocPatch(t, globals{}, "post", "p1", "--set", "title=x")
	if builtin || len(patches) != 1 || !reflect.DeepEqual(patches[0]["set"], map[string]any{"title": "x"}) {
		t.Errorf("builtin=%v patches=%v; want the manifest verb to send set {title: x}\n%s", builtin, patches, out)
	}
}

func TestDocPatchUnsetSendsOnePatchWithSetKept(t *testing.T) {
	code, out, builtin, patches := runDocPatch(t, globals{},
		"post", "p1", "--unset", "subtitle", "--set", "title=x", "--set", "old:=null", "--inc", "views=1")
	want := map[string]any{
		"id": "p1", "type": "post",
		"set":   map[string]any{"title": "x"},
		"unset": []any{"old", "subtitle"},
		"inc":   map[string]any{"views": float64(1)},
	}
	if !builtin || code != exitOK || len(patches) != 1 || !reflect.DeepEqual(patches[0], want) {
		t.Fatalf("builtin=%v exit=%d sent %#v\nwant one patch %#v\n%s", builtin, code, patches, want, out)
	}
	_, out, _, patches = runDocPatch(t, globals{}, "post", "p1", "--unset", "subtitle")
	if len(patches) != 1 || patches[0]["set"] != nil || !reflect.DeepEqual(patches[0]["unset"], []any{"subtitle"}) {
		t.Errorf("--unset alone sent %#v; want unset [subtitle] and no set\n%s", patches, out)
	}
}

func TestDocPatchOpsDryRunSendsNothing(t *testing.T) {
	code, out, builtin, patches := runDocPatch(t, globals{dryRun: true}, "post", "p1", "--unset", "subtitle")
	if !builtin || code != exitOK || len(patches) != 0 ||
		!strings.Contains(out, `"mutations":`) || !strings.Contains(out, `"subtitle"`) {
		t.Errorf("builtin=%v exit=%d sent=%v; want a dry run showing the unset under mutations and sending nothing\n%s",
			builtin, code, patches, out)
	}
}

func TestDocPatchHelpListsFieldOperations(t *testing.T) {
	path := filepath.Join(t.TempDir(), "manifest.json")
	if err := os.WriteFile(path, []byte(docPatchOpsManifestJSON), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("BARKPARK_MANIFEST", path)

	out, code := captureExecuteCode(t, []string{"doc", "patch", "--help"})
	if code != exitOK {
		t.Fatalf("doc patch --help exited %d:\n%s", code, out)
	}
	for _, usage := range []string{
		"--set ", "--file ", "--unset <field>", "--inc <field>=<number>",
		"--dec <field>=<number>", "--set-if-missing <field>=<value>",
	} {
		if !strings.Contains(out, usage) {
			t.Errorf("doc patch --help is missing %q:\n%s", usage, out)
		}
	}
}
