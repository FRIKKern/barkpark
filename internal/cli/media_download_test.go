package cli

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// newMediaDownloadFake serves asset metadata, a two-page collection and the
// files. "bad" sends fewer bytes than it lists, "long" more; "gone" is a 404.
func newMediaDownloadFake(t *testing.T) (manifest.Context, func() string) {
	oldSleep := mediaSleep
	mediaSleep = func(time.Duration) {}
	t.Cleanup(func() { mediaSleep = oldSleep })
	assets := map[string]map[string]any{
		"a1":   {"id": "a1", "originalName": "../../evil.png", "path": "2026/a1.png", "size": 5},
		"a3":   {"id": "a3", "originalName": ".profile", "path": "2026/a3.png", "size": 2},
		"bad":  {"id": "bad", "originalName": "bad.png", "path": "2026/bad.png", "size": 100},
		"long": {"id": "long", "originalName": "long.png", "path": "2026/long.png", "size": 3},
	}
	files := map[string]string{"2026/a1.png": "hello", "2026/a3.png": "hi", "2026/bad.png": "xx", "2026/long.png": "too long"}
	for id, name := range map[string]string{
		"a": "Logo.png", "b": "logo.png", "c": "LOGO.PNG",
		"d": "B-Logo.png", "e": "2-B-LOGO.PNG",
		"f": "Σ.png", "g": "ς.png",
		"h": "B-logo.png.PARTIAL",
		"i": "BAD.PNG",
	} {
		path := "2026/" + id + ".png"
		assets[id] = map[string]any{"id": id, "originalName": name, "path": path, "size": len(id)}
		files[path] = id
	}
	var mu sync.Mutex
	var lastQuery string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		p := strings.TrimPrefix(r.URL.Path, "/w/ws/p/proj")
		switch {
		case strings.HasPrefix(p, "/media/files/"):
			mu.Lock()
			lastQuery = r.URL.RawQuery
			mu.Unlock()
			if r.URL.Query().Get("fm") == "webp" {
				_, _ = w.Write([]byte("WEBP"))
				return
			}
			_, _ = w.Write([]byte(files[strings.TrimPrefix(p, "/media/files/")]))
		case p == "/v1/media/production/collections/c1/assets":
			page := map[string]any{"hits": []any{assets["a1"]}, "hasMore": true, "nextOffset": 1}
			if r.URL.Query().Get("offset") == "1" {
				page = map[string]any{"hits": []any{assets["a3"]}, "hasMore": false}
			}
			_ = json.NewEncoder(w).Encode(map[string]any{"result": page})
		case assets[strings.TrimPrefix(p, "/v1/media/production/")] != nil:
			_ = json.NewEncoder(w).Encode(map[string]any{"result": assets[strings.TrimPrefix(p, "/v1/media/production/")]})
		default:
			w.WriteHeader(http.StatusNotFound)
			_, _ = w.Write([]byte(`{"error":{"code":"not_found","message":"no such asset"}}`))
		}
	}))
	t.Cleanup(srv.Close)
	ctx := manifest.Context{Server: srv.URL, Workspace: "ws", Project: "proj", Dataset: "production"}
	return ctx, func() string { mu.Lock(); defer mu.Unlock(); return lastQuery }
}

func readDownloaded(t *testing.T, path string) string {
	t.Helper()
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read %s: %v", path, err)
	}
	return string(b)
}

// The server's file name is untrusted: only its base name is kept, and a
// hidden, dotted or control-character name falls back to the asset id.
func TestMediaDownloadFileNames(t *testing.T) {
	for _, c := range []struct{ original, fm, want string }{
		{"photo.jpg", "", "photo.jpg"},
		{"../../etc/passwd", "", "passwd"},
		{`dir\sub\b.png`, "", "b.png"},
		{".bashrc", "", "id1"},
		{"", "", "id1"},
		{"a/..", "", "id1"},
		{"x..y.png", "", "id1"},
		{"a\x01b.png", "", "id1"},
		{"photo.jpg", "webp", "photo.webp"},
		{"photo.png", "pjpg", "photo.jpg"},
		{"photo.png", "../x", "photo.png"},
	} {
		if got := mediaDownloadName(c.original, "id1", c.fm); got != c.want {
			t.Errorf("mediaDownloadName(%q, fm=%q) = %q, want %q", c.original, c.fm, got, c.want)
		}
	}
	if _, err := parseMediaDownloadArgs(strings.Fields(strings.Repeat("x,", mediaDownloadMaxAssets) + " y")); err == nil {
		t.Error("over 1000 ids must be refused")
	}
}

// One id is saved under its base name and the line says where; a second run
// keeps the file unless --force.
func TestMediaDownloadSavesAndRefusesOverwrite(t *testing.T) {
	ctx, _ := newMediaDownloadFake(t)
	dir := t.TempDir()
	dest := filepath.Join(dir, "evil.png")
	code, stdout, stderr := runDocVerb(runMediaDownload, ctx, globals{}, "a1", "--out", dir)
	if code != exitOK || readDownloaded(t, dest) != "hello" || !strings.Contains(stdout, "saved   "+dest+"  a1") {
		t.Fatalf("exit %d, want %s saved:\n%s%s", code, dest, stdout, stderr)
	}
	if err := os.WriteFile(dest, []byte("mine"), 0o644); err != nil {
		t.Fatal(err)
	}
	code, _, stderr = runDocVerb(runMediaDownload, ctx, globals{}, "a1", "--out", dir)
	if code == exitOK || readDownloaded(t, dest) != "mine" || !strings.Contains(stderr, "1 file(s) failed: a1") {
		t.Fatalf("without --force: exit %d, file %q; want a non-zero exit and the file kept\n%s", code, readDownloaded(t, dest), stderr)
	}
	if code, _, stderr = runDocVerb(runMediaDownload, ctx, globals{}, "a1", "--out", dir, "--force"); code != exitOK || readDownloaded(t, dest) != "hello" {
		t.Fatalf("--force: exit %d, file %q\n%s", code, readDownloaded(t, dest), stderr)
	}
}

func TestMediaDownloadNamesDifferOnlyByCase(t *testing.T) {
	ctx, _ := newMediaDownloadFake(t)
	for _, tc := range []struct {
		ids  string
		want []string
	}{
		{"a,b", []string{"Logo.png", "b-logo.png"}},
		{"b,a,c", []string{"logo.png", "a-Logo.png", "c-LOGO.PNG"}},
		{"a,d,e,b", []string{"Logo.png", "B-Logo.png", "2-B-LOGO.PNG", "3-b-logo.png"}},
		{"a,h,b", []string{"Logo.png", "B-logo.png.PARTIAL", "2-b-logo.png"}},
		{"a,a,a", []string{"Logo.png", "a-Logo.png", "2-a-Logo.png"}},
		{"f,g", []string{"Σ.png", "g-ς.png"}},
	} {
		for _, force := range []bool{false, true} {
			t.Run(fmt.Sprintf("%s/force=%t", tc.ids, force), func(t *testing.T) {
				dir := t.TempDir()
				args := []string{tc.ids, "--out", dir}
				if force {
					args = append(args, "--force")
				}
				code, stdout, stderr := runDocVerb(runMediaDownload, ctx, globals{}, args...)
				summary := fmt.Sprintf("%d saved, 0 failed", len(tc.want))
				if code != exitOK || !strings.Contains(stdout, summary) {
					t.Fatalf("exit %d, want %q:\n%s%s", code, summary, stdout, stderr)
				}
				entries, err := os.ReadDir(dir)
				if err != nil || len(entries) != len(tc.want) {
					t.Fatalf("want %d files, got %v (error %v)", len(tc.want), entries, err)
				}
				for _, entry := range entries {
					if !slices.Contains(tc.want, entry.Name()) {
						t.Errorf("unexpected name %q, want one of %v", entry.Name(), tc.want)
					}
				}
				for i, id := range strings.Split(tc.ids, ",") {
					dest := filepath.Join(dir, tc.want[i])
					if got := readDownloaded(t, dest); got != id || !strings.Contains(stdout, "saved   "+dest+"  "+id) {
						t.Errorf("want %s in %s, got %q:\n%s", id, dest, got, stdout)
					}
				}
			})
		}
	}
}

func TestMediaDownloadKeepsExistingPartial(t *testing.T) {
	ctx, _ := newMediaDownloadFake(t)
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "b-logo.png.partial"), []byte("mine"), 0o644); err != nil {
		t.Fatal(err)
	}
	code, stdout, stderr := runDocVerb(runMediaDownload, ctx, globals{}, "a,b", "--out", dir)
	if code != exitOK || !strings.Contains(stdout, "2 saved, 0 failed") {
		t.Fatalf("exit %d, want both downloads saved:\n%s%s", code, stdout, stderr)
	}
	want := map[string]string{"Logo.png": "a", "b-logo.png": "b", "b-logo.png.partial": "mine"}
	entries, err := os.ReadDir(dir)
	if err != nil || len(entries) != len(want) {
		t.Fatalf("want both downloads and the original file, got %v (error %v)", entries, err)
	}
	for name, contents := range want {
		if got := readDownloaded(t, filepath.Join(dir, name)); got != contents {
			t.Errorf("%s contains %q, want %q", name, got, contents)
		}
	}
}

func TestMediaDownloadFailedTransferReservesName(t *testing.T) {
	ctx, _ := newMediaDownloadFake(t)
	dir := t.TempDir()
	partial := filepath.Join(dir, "bad.png.partial")
	if err := os.WriteFile(partial, []byte("mine"), 0o644); err != nil {
		t.Fatal(err)
	}
	code, stdout, stderr := runDocVerb(runMediaDownload, ctx, globals{}, "bad,i", "--out", dir)
	if code == exitOK || !strings.Contains(stderr, "1 file(s) failed: bad") || !strings.Contains(stdout, "1 saved, 1 failed") {
		t.Fatalf("exit %d, want only bad to fail:\n%s%s", code, stdout, stderr)
	}
	entries, err := os.ReadDir(dir)
	if err != nil || len(entries) != 2 || entries[0].Name() != "bad.png.partial" || entries[1].Name() != "i-BAD.PNG" {
		t.Fatalf("want the original file and i-BAD.PNG after the short read, got %v (error %v)", entries, err)
	}
	if got := readDownloaded(t, partial); got != "mine" {
		t.Errorf("bad.png.partial contains %q, want mine", got)
	}
	if got := readDownloaded(t, filepath.Join(dir, "i-BAD.PNG")); got != "i" {
		t.Errorf("i-BAD.PNG contains %q, want i", got)
	}
}

// A short body, a body past the listed size and a 404 each fail by name; no
// bytes stay under the final name or as a .partial, and the good file lands.
func TestMediaDownloadFailureLeavesNoPartialFile(t *testing.T) {
	ctx, _ := newMediaDownloadFake(t)
	dir := t.TempDir()
	code, stdout, stderr := runDocVerb(runMediaDownload, ctx, globals{}, "a1,bad", "long", "gone", "--out", dir)
	if code == exitOK {
		t.Fatalf("three failures must exit non-zero:\n%s%s", stdout, stderr)
	}
	if !strings.Contains(stderr, "3 file(s) failed: gone, bad, long") || !strings.Contains(stdout, "1 saved, 3 failed") {
		t.Errorf("the count and the failed ids must be named:\n%s%s", stdout, stderr)
	}
	entries, _ := os.ReadDir(dir)
	if len(entries) != 1 || entries[0].Name() != "evil.png" {
		var names []string
		for _, e := range entries {
			names = append(names, e.Name())
		}
		t.Errorf("want only evil.png in the folder, got %v", names)
	}
}

// --collection reads every page; --transform fetches and names the rendition.
func TestMediaDownloadCollectionAndTransform(t *testing.T) {
	ctx, lastQuery := newMediaDownloadFake(t)
	dir := t.TempDir()
	code, stdout, stderr := runDocVerb(runMediaDownload, ctx, globals{}, "--collection", "c1", "--out", dir)
	if code != exitOK || readDownloaded(t, filepath.Join(dir, "evil.png")) != "hello" || readDownloaded(t, filepath.Join(dir, "a3")) != "hi" {
		t.Fatalf("--collection: exit %d\n%s%s", code, stdout, stderr)
	}
	code, stdout, stderr = runDocVerb(runMediaDownload, ctx, globals{}, "a1", "--transform", "w=200&fm=webp", "--out", dir)
	if code != exitOK || readDownloaded(t, filepath.Join(dir, "evil.webp")) != "WEBP" || lastQuery() != "w=200&fm=webp" {
		t.Fatalf("--transform: exit %d, query %q\n%s%s", code, lastQuery(), stdout, stderr)
	}
}
