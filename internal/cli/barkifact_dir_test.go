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
	"strings"
	"testing"

	"github.com/FRIKKern/barkpark/internal/manifest"
	"github.com/modelcontextprotocol/go-sdk/mcp"
)

var barkifactPNG = []byte{0x89, 'P', 'N', 'G', 0, 1, 2}

// writeBarkifactSite lays out a synthetic site with the files a real folder
// carries next to its page: a stylesheet, a nested script, an image, and
// hidden entries that must never be uploaded.
func writeBarkifactSite(t *testing.T) string {
	t.Helper()
	dir := t.TempDir()
	files := map[string][]byte{
		"index.html":    []byte(`<!doctype html><title>Fixture</title><link rel="stylesheet" href="site.css"><main>Ready</main>`),
		"site.css":      []byte("main{color:navy}"),
		"js/app.js":     []byte("console.log('ø')"),
		"img/logo.png":  barkifactPNG,
		".env":          []byte("NOT_A_SECRET=fixture"),
		".git/config":   []byte("[core]"),
		"img/.DS_Store": {0, 0, 0},
	}
	for name, data := range files {
		path := filepath.Join(dir, filepath.FromSlash(name))
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, data, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	return dir
}

func barkifactPublishCommand() manifest.Command {
	prefix := "/w/:workspace_slug/p/:project_slug"
	flags := []manifest.Flag{{Name: "file", Type: "file"}, {Name: "dir", Type: "dir"}}
	for _, name := range []string{"id", "ifRev", "entry", "title", "description"} {
		flags = append(flags, manifest.Flag{Name: name, Type: "string"})
	}
	flags = append(flags, manifest.Flag{Name: "set", Type: "string", Repeatable: true})
	return manifest.Command{
		ID: barkifactPublishID, Noun: "barkifact", Verb: "publish",
		HTTP:  manifest.HTTP{Method: "POST", PathTemplate: "/v1/barkifacts"},
		Flags: flags, Writes: true, WritesDeclared: true, AuthTier: "scoped_write",
		ScopedPrefix: &prefix, DefaultOutput: "json",
	}
}

// barkifactDirServer records the one publish request it receives.
func barkifactDirServer(t *testing.T, ambient bool) (*manifest.Manifest, manifest.Context, *map[string]any, *string) {
	t.Helper()
	var body map[string]any
	var query string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if serveDevelopmentMeta(w, req) {
			return
		}
		query = req.URL.RawQuery
		if req.Method != "POST" || req.URL.Path != "/w/work/p/project/v1/barkifacts" {
			t.Errorf("request = %s %s", req.Method, req.URL)
		}
		if err := json.NewDecoder(req.Body).Decode(&body); err != nil {
			t.Errorf("decode body: %v", err)
		}
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusCreated)
		fmt.Fprint(w, `{"untrusted":true,"id":"page","rev":"one"}`)
	}))
	t.Cleanup(srv.Close)
	m := &manifest.Manifest{Commands: []manifest.Command{barkifactPublishCommand()}}
	ctx := manifest.Context{Server: srv.URL, Workspace: "work", Project: "project", AmbientCredentialsOK: ambient}
	return m, ctx, &body, &query
}

func wantBarkifactSiteFiles() []any {
	return []any{
		map[string]any{"path": "img/logo.png", "contentType": "image/png", "size": float64(len(barkifactPNG)), "base64": "iVBORwABAg=="},
		map[string]any{"path": "js/app.js", "contentType": "text/javascript", "size": float64(len("console.log('ø')")), "text": "console.log('ø')"},
		map[string]any{"path": "site.css", "contentType": "text/css", "size": float64(16), "text": "main{color:navy}"},
	}
}

func TestBarkifactPublishDirBuildsTheBody(t *testing.T) {
	dir := writeBarkifactSite(t)
	m, ctx, body, query := barkifactDirServer(t, true)
	var stdout, stderr bytes.Buffer
	tail := []string{"--dir", dir, "--id", "page", "--ifRev", "current", "--title", "Status"}
	if code := runCommand(newWriter(&stdout, &stderr), globals{}, ctx, m, barkifactPublishCommand(), tail); code != 0 {
		t.Fatalf("exit %d, stdout %s, stderr %s", code, &stdout, &stderr)
	}
	if *query != "" {
		t.Errorf("--dir leaked into the query string: %q", *query)
	}
	got := *body
	if !strings.Contains(got["entry"].(string), "<main>Ready</main>") {
		t.Errorf("entry = %v", got["entry"])
	}
	want := map[string]any{"id": "page", "ifRev": "current", "title": "Status", "replaceFiles": true}
	for key, value := range want {
		if got[key] != value {
			t.Errorf("%s = %v, want %v", key, got[key], value)
		}
	}
	if !reflect.DeepEqual(got["files"], wantBarkifactSiteFiles()) {
		t.Errorf("files = %v\nwant %v", got["files"], wantBarkifactSiteFiles())
	}
	if raw, _ := json.Marshal(got); strings.Contains(string(raw), "NOT_A_SECRET") || strings.Contains(string(raw), "[core]") {
		t.Errorf("a hidden file was uploaded: %s", raw)
	}
}

func TestBarkifactPublishDirRefusals(t *testing.T) {
	cases := map[string]struct {
		setup func(t *testing.T, dir string)
		extra []string
		want  string
	}{
		"symlink": {func(t *testing.T, dir string) {
			if err := os.Symlink("/etc/hosts", filepath.Join(dir, "hosts.txt")); err != nil {
				t.Fatal(err)
			}
		}, nil, "hosts.txt is a symlink"},
		"unserved type": {func(t *testing.T, dir string) {
			writeBarkifactFile(t, filepath.Join(dir, "report.pdf"), "%PDF")
		}, nil, "report.pdf: the page frame does not serve this file type"},
		"no index": {func(t *testing.T, dir string) {
			if err := os.Remove(filepath.Join(dir, "index.html")); err != nil {
				t.Fatal(err)
			}
		}, nil, "needs an index.html"},
		"entry too": {func(*testing.T, string) {}, []string{"--entry", "<p>x</p>"}, "--dir and --entry both give the page"},
		// The caps are checked before a file is read: sparse files cost no disk.
		"text too large": {func(t *testing.T, dir string) {
			sparseBarkifactFile(t, filepath.Join(dir, "log.txt"), barkifactTextBytes+1)
		}, nil, "log.txt is too large: text files may hold at most 16 MB"},
		"binary too large": {func(t *testing.T, dir string) {
			sparseBarkifactFile(t, filepath.Join(dir, "clip.mp4"), barkifactBinBytes+1)
		}, nil, "clip.mp4 is too large: binary files may hold at most 15 MB"},
		"body too large": {func(t *testing.T, dir string) {
			for i := range 5 {
				sparseBarkifactFile(t, filepath.Join(dir, fmt.Sprintf("clip%d.mp4", i)), barkifactBinBytes)
			}
		}, nil, "one publish carries at most 100 MB"},
		"too many files": {func(t *testing.T, dir string) {
			for i := range barkifactMaxFiles - 2 {
				writeBarkifactFile(t, filepath.Join(dir, fmt.Sprintf("n%03d.txt", i)), "n")
			}
		}, nil, "more than 255 files besides index.html"},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			dir := writeBarkifactSite(t)
			tc.setup(t, dir)
			m, ctx, body, _ := barkifactDirServer(t, true)
			_, _, err := execManifestCommand(globals{}, ctx, m, barkifactPublishCommand(), append([]string{"--dir", dir}, tc.extra...))
			if err == nil || !strings.Contains(err.Error(), tc.want) {
				t.Fatalf("error = %v, want it to contain %q", err, tc.want)
			}
			if *body != nil {
				t.Fatalf("a refused folder still sent a request: %v", *body)
			}
		})
	}
}

func TestBarkifactPublishDirMCP(t *testing.T) {
	dir := writeBarkifactSite(t)
	for _, ambient := range []bool{true, false} {
		t.Run(fmt.Sprintf("operator-local=%v", ambient), func(t *testing.T) {
			m, ctx, body, _ := barkifactDirServer(t, ambient)
			cs := newBridgeSessionForNouns(t, globals{}, ctx, m, []string{"barkifact"})
			res, err := cs.CallTool(context.Background(), &mcp.CallToolParams{
				Name: "bp_barkifact_publish", Arguments: map[string]any{"dir": dir},
			})
			if err != nil {
				t.Fatal(err)
			}
			if !ambient {
				if !res.IsError || !strings.Contains(mcpContentText(res), "cannot name a file on the serving host") || *body != nil {
					t.Fatalf("a remote caller read a folder on the serving host: %s, body %v", mcpContentText(res), *body)
				}
				return
			}
			if res.IsError || !reflect.DeepEqual((*body)["files"], wantBarkifactSiteFiles()) {
				t.Fatalf("result %s, body %v", mcpContentText(res), *body)
			}
		})
	}
}

func writeBarkifactFile(t *testing.T, path, text string) {
	t.Helper()
	if err := os.WriteFile(path, []byte(text), 0o600); err != nil {
		t.Fatal(err)
	}
}

func sparseBarkifactFile(t *testing.T, path string, size int64) {
	t.Helper()
	writeBarkifactFile(t, path, "")
	if err := os.Truncate(path, size); err != nil {
		t.Fatal(err)
	}
}
