package cli

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"

	"github.com/FRIKKern/barkpark/internal/manifest"
	"github.com/modelcontextprotocol/go-sdk/mcp"
)

func TestBarkifactCLIVerbs(t *testing.T) {
	file := filepath.Join(t.TempDir(), "page.json")
	if err := os.WriteFile(file, []byte(`{"entry":"<main>Fixture</main>","ifRev":"older"}`), 0600); err != nil {
		t.Fatal(err)
	}

	for _, tc := range barkifactCases() {
		t.Run(tc.cmd.Verb, func(t *testing.T) {
			m, ctx := barkifactTransport(t, tc)
			tail := buildCommandTail(tc.cmd, tc.args)
			if tc.cmd.Verb == "publish" {
				tail = []string{"--id", "page", "--ifRev", "current", "--file", file}
			}
			var stdout, stderr bytes.Buffer
			out := newWriter(&stdout, &stderr)
			if code := runCommand(out, globals{}, ctx, m, tc.cmd, tail); code != 0 {
				t.Fatalf("exit %d, stdout %s, stderr %s", code, &stdout, &stderr)
			}
			assertBarkifactResult(t, stdout.String(), tc.response)
		})
	}
}

func TestBarkifactMCPTools(t *testing.T) {
	for _, tc := range barkifactCases() {
		t.Run(tc.cmd.Verb, func(t *testing.T) {
			m, ctx := barkifactTransport(t, tc)
			cs := newBridgeSessionForNouns(t, globals{}, ctx, m, []string{"barkifact"})
			name := bridgeToolName(tc.cmd)
			tool := listAllTools(t, cs)[name]
			if tool == nil || tool.Annotations == nil || tool.Annotations.ReadOnlyHint == tc.cmd.Writes {
				t.Fatalf("incorrect tool declaration for %s: %+v", name, tool)
			}
			res, err := cs.CallTool(context.Background(), &mcp.CallToolParams{Name: name, Arguments: tc.args})
			if err != nil || res.IsError {
				t.Fatalf("%s call: result %+v, error %v", name, res, err)
			}
			assertBarkifactResult(t, mcpContentText(res), tc.response)
		})
	}
}

func TestBarkifactDeleteRefusesLegacyDestructiveManifest(t *testing.T) {
	cases := barkifactCases()
	index := slices.IndexFunc(cases, func(tc barkifactCase) bool { return tc.cmd.Verb == "delete" })
	if index == -1 {
		t.Fatal("barkifact delete case is missing")
	}
	tc := cases[index]
	tc.cmd.Writes = true
	m, ctx := barkifactTransport(t, tc)
	_, _, err := execManifestCommand(globals{}, ctx, m, tc.cmd, []string{"page"})
	if err == nil {
		t.Fatal("legacy destructive delete must be refused before sending the request")
	}
}

type barkifactCase struct {
	cmd      manifest.Command
	args     map[string]any
	body     map[string]any
	query    string
	response string
	status   int
}

func barkifactCases() []barkifactCase {
	const collection = "/v1/barkifacts"
	const scope = "/w/:workspace_slug/p/:project_slug"
	prefix := scope

	command := func(verb, method, suffix string, writes bool, flagNames ...string) manifest.Command {
		var args []manifest.Arg
		if suffix != "" {
			args = []manifest.Arg{{Name: "id", Required: true, Type: "string"}}
		}
		var flags []manifest.Flag
		for _, name := range flagNames {
			typ := "string"
			switch name {
			case "file":
				typ = "file"
			case "limit":
				typ = "int"
			}
			flags = append(flags, manifest.Flag{Name: name, Type: typ})
		}
		tier := "scoped_read"
		if writes || verb == "delete" {
			tier = "scoped_write"
		}
		return manifest.Command{
			ID: "barkifact." + verb, Noun: "barkifact", Verb: verb,
			HTTP: manifest.HTTP{Method: method, PathTemplate: collection + suffix},
			Args: args, Flags: flags, Writes: writes, WritesDeclared: true, AuthTier: tier,
			ScopedPrefix: &prefix, DefaultOutput: "json",
		}
	}

	readRevision := command("read-revision", "GET", "/:id/revisions/:rev/files/:path", false)
	readRevision.Args = append(readRevision.Args,
		manifest.Arg{Name: "rev", Required: true, Type: "string"},
		manifest.Arg{Name: "path", Required: true, Type: "string"})

	return []barkifactCase{
		{command("publish", "POST", "", true, "file", "id", "ifRev", "entry"),
			map[string]any{"id": "page", "ifRev": "current", "entry": "<main>Fixture</main>"},
			map[string]any{"id": "page", "ifRev": "current", "entry": "<main>Fixture</main>"},
			"", `{"untrusted":true,"id":"page","rev":"new"}`, 200},
		{command("read", "GET", "/:id", false, "path"),
			map[string]any{"id": "page", "path": "index.html"}, nil,
			"path=index.html", `{"untrusted":true,"text":"<main>Fixture</main>"}`, 200},
		{command("list", "GET", "", false, "limit", "cursor"),
			map[string]any{"limit": 10, "cursor": "next"}, nil,
			"cursor=next&limit=10", `{"untrusted":true,"barkifacts":[],"nextCursor":null}`, 200},
		{command("versions", "GET", "/:id/versions", false),
			map[string]any{"id": "page"}, nil, "", `{"untrusted":true,"versions":[{"rev":"current"}]}`, 200},
		{command("rollback", "POST", "/:id/rollback", true, "ifRev", "toRev"),
			map[string]any{"id": "page", "ifRev": "current", "toRev": "older"},
			map[string]any{"ifRev": "current", "toRev": "older"}, "", `{"untrusted":true,"id":"page","rev":"restored"}`, 200},
		{command("delete", "DELETE", "/:id", false),
			map[string]any{"id": "page"}, nil, "",
			`{"untrusted":true,"deleted":false,"needsHuman":true,"confirmUrl":"https://example.test/studio/page/delete"}`, 202},
		// The file path goes in one escaped segment; the route takes either spelling.
		{readRevision,
			map[string]any{"id": "page", "rev": "older", "path": "src/note.txt"}, nil, "",
			`{"untrusted":true,"path":"src/note.txt","text":"old"}`, 200},
	}
}

func barkifactTransport(t *testing.T, tc barkifactCase) (*manifest.Manifest, manifest.Context) {
	t.Helper()
	m := &manifest.Manifest{Commands: []manifest.Command{tc.cmd}}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if serveDevelopmentMeta(w, req) {
			return
		}
		wantPath := "/w/work/p/project" + strings.NewReplacer(
			":id", "page", ":rev", "older", ":path", "src%2Fnote.txt",
		).Replace(tc.cmd.HTTP.PathTemplate)
		if req.Method != tc.cmd.HTTP.Method || req.URL.EscapedPath() != wantPath || req.URL.RawQuery != tc.query {
			t.Errorf("request = %s %s, want %s %s?%s", req.Method, req.URL, tc.cmd.HTTP.Method, wantPath, tc.query)
		}
		if tc.body != nil {
			var body map[string]any
			if err := json.NewDecoder(req.Body).Decode(&body); err != nil || !reflect.DeepEqual(body, tc.body) {
				t.Errorf("body = %v, error %v, want %v", body, err, tc.body)
			}
		} else if req.ContentLength != 0 {
			t.Errorf("unexpected request body (%d bytes)", req.ContentLength)
		}
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(tc.status)
		fmt.Fprint(w, tc.response)
	}))
	t.Cleanup(srv.Close)
	return m, manifest.Context{Server: srv.URL, Workspace: "work", Project: "project"}
}

func assertBarkifactResult(t *testing.T, raw, expected string) {
	t.Helper()
	var got, want map[string]any
	if err := json.Unmarshal([]byte(expected), &want); err != nil {
		t.Fatal(err)
	}
	if err := json.Unmarshal([]byte(raw), &got); err != nil || !reflect.DeepEqual(got, want) {
		t.Fatalf("result = %q, parse error %v, want %s", raw, err, expected)
	}
	if got["untrusted"] != true {
		t.Fatalf("result is missing the untrusted label: %s", raw)
	}
}
