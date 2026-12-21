package cli

import (
	"archive/tar"
	"bytes"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// #36382: Barkifact files have no media_files row, so the bundle lists them
// in the manifest's `blobs` key. `export --with-blobs` must fetch each from
// the workspace blob route into the sidecar, and `import --with-blobs` must
// push it back to the same key.
func TestCloudWorkspaceKeyedBlobsTravelThroughTheSidecar(t *testing.T) {
	workspaceEnvIsolate(t)
	key := "barkifact/0b9c1c55-8b0e-4d5c-9a43-0d1f6f0f8a11/0123456789abcdef0123456789abcdef"
	body := "PNG\x00\xffBARKIFACT"

	manifest := `{"format":"bp-export-v1","workspace_slug":"acme","tables":[],` +
		`"blobs":[{"key":"` + key + `","size":` + fmt.Sprint(len(body)) + `}]}`
	var buf bytes.Buffer
	tw := tar.NewWriter(&buf)
	if err := tw.WriteHeader(&tar.Header{Name: "manifest.json", Mode: 0o644, Size: int64(len(manifest))}); err != nil {
		t.Fatal(err)
	}
	if _, err := tw.Write([]byte(manifest)); err != nil {
		t.Fatal(err)
	}
	if err := tw.Close(); err != nil {
		t.Fatal(err)
	}
	bundle := buf.Bytes()

	route := "/api/workspaces/acme/media/blob/" + key
	pushed := map[string]string{}
	var fetched []string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.Method == http.MethodGet && r.URL.Path == route:
			fetched = append(fetched, r.URL.Path)
			_, _ = w.Write([]byte(body))
		case r.Method == http.MethodPut && strings.HasPrefix(r.URL.Path, "/api/workspaces/acme/media/blob/"):
			got, _ := io.ReadAll(r.Body)
			pushed[r.URL.Path] = string(got)
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"written":"ok","bytes":` + fmt.Sprint(len(got)) + `}`))
		case r.Method == http.MethodPost:
			_, _ = io.Copy(io.Discard, r.Body)
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"tables":{"documents":1},"total_rows":1}`))
		default:
			w.Header().Set("Content-Type", "application/x-tar")
			_, _ = w.Write(bundle)
		}
	}))
	t.Cleanup(srv.Close)

	outFile := filepath.Join(t.TempDir(), "acme.tar")
	g := globals{server: srv.URL, token: "admin-tok", yes: true}
	stdout, stderr, code := runWorkspace(t, g, "table", "export", "acme", "--file", outFile, "--with-blobs")
	if code != exitOK {
		t.Fatalf("export exit = %d\nstdout:%s\nstderr:%s", code, stdout, stderr)
	}
	if len(fetched) != 1 {
		t.Fatalf("fetched %v, want the one keyed blob from %s", fetched, route)
	}
	got, err := os.ReadFile(filepath.Join(outFile+".blobs", filepath.FromSlash(key)))
	if err != nil || string(got) != body {
		t.Fatalf("sidecar holds %q (%v), want %q", got, err, body)
	}
	if !strings.Contains(stdout, "1 size-verified") {
		t.Fatalf("the declared size must be checked:\n%s", stdout)
	}

	stdout, stderr, code = runWorkspace(t, g, "table", "import", "acme", "--file", outFile, "--with-blobs")
	if code != exitOK {
		t.Fatalf("import exit = %d\nstdout:%s\nstderr:%s", code, stdout, stderr)
	}
	if pushed[route] != body {
		t.Fatalf("pushed %#v, want the bytes at %s", pushed, route)
	}
}

// A keyed blob is read from the workspace blob route, never a delivery route.
func TestCloudWorkspaceKeyedBlobURL(t *testing.T) {
	ref := mediaBlobRef{path: "barkifact/ds/ab", workspaceBlob: true, project: "web"}
	if got := blobFetchURL("http://src", "acme", ref); got != "http://src/api/workspaces/acme/media/blob/barkifact/ds/ab" {
		t.Fatalf("keyed blob URL = %q", got)
	}
}
