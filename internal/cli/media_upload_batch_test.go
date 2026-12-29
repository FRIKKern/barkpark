package cli

import (
	"crypto/sha1"
	"encoding/hex"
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

// mediaBatchFake stands in for the media list and upload routes. It keeps the
// SHA-1 of what it stored, refuses bad.png, and records the peak in flight.
type mediaBatchFake struct {
	mu                sync.Mutex
	held              []mediaCopyAsset
	uploaded          []string
	inFlight, maxSeen int
	ctx               manifest.Context
}

func newMediaBatchFake(t *testing.T) *mediaBatchFake {
	s := &mediaBatchFake{}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if serveDevelopmentMeta(w, r) {
			return
		}
		path := strings.TrimPrefix(r.URL.Path, "/w/ws/p/proj")
		if r.Method == http.MethodGet && path == "/v1/media/production" {
			s.mu.Lock()
			defer s.mu.Unlock()
			_ = json.NewEncoder(w).Encode(map[string]any{"result": map[string]any{"assets": s.held}})
			return
		}
		f, hdr, err := r.FormFile("file")
		if r.Method != http.MethodPost || path != "/v1/media/production/upload" || err != nil {
			w.WriteHeader(http.StatusNotFound)
			return
		}
		data, _ := io.ReadAll(f)
		s.mu.Lock()
		s.inFlight++
		s.maxSeen = max(s.maxSeen, s.inFlight)
		s.mu.Unlock()
		time.Sleep(30 * time.Millisecond)
		s.mu.Lock()
		defer s.mu.Unlock()
		s.inFlight--
		if hdr.Filename == "bad.png" {
			w.WriteHeader(http.StatusUnprocessableEntity)
			_, _ = w.Write([]byte(`{"error":{"code":"invalid_media","message":"not an image"}}`))
			return
		}
		sum := sha1.Sum(data)
		id := "m-" + hdr.Filename
		s.held = append(s.held, mediaCopyAsset{ID: id, SHA1: hex.EncodeToString(sum[:])})
		s.uploaded = append(s.uploaded, hdr.Filename)
		w.WriteHeader(http.StatusCreated)
		_, _ = w.Write([]byte(`{"result":{"id":"` + id + `"}}`))
	}))
	t.Cleanup(srv.Close)
	s.ctx = manifest.Context{Server: srv.URL, Workspace: "ws", Project: "proj", Dataset: "production"}
	return s
}

func (s *mediaBatchFake) uploads() string {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := append([]string(nil), s.uploaded...)
	sort.Strings(out)
	return strings.Join(out, ",")
}

func mediaBatchDir(t *testing.T, files ...string) string {
	dir := t.TempDir()
	for _, name := range files {
		p := filepath.Join(dir, name)
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, []byte("bytes of "+name), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	return dir
}

// A folder gives its own non-hidden files; --recursive adds sub-folders; a
// named file is taken as is. Several paths or a folder reach the batch, one
// plain file stays on the manifest verb.
func TestMediaUploadBatchWalksFoldersAndGates(t *testing.T) {
	dir := mediaBatchDir(t, "a.jpg", "b.png", ".DS_Store", ".hidden/c.png", "sub/d.png")
	names := func(recursive bool, paths ...string) string {
		files, _ := collectMediaBatchFiles(paths, recursive)
		for i := range files {
			files[i] = filepath.Base(files[i])
		}
		return strings.Join(files, ",")
	}
	if got := names(false, dir); got != "a.jpg,b.png" {
		t.Errorf("walk = %s, want a.jpg,b.png", got)
	}
	if got := names(true, dir, filepath.Join(dir, ".DS_Store")); got != "a.jpg,b.png,d.png,.DS_Store" {
		t.Errorf("--recursive walk + a named file = %s", got)
	}
	one := filepath.Join(dir, "a.jpg")
	for tail, want := range map[string]bool{one: false, one + " " + one: true, dir: true, one + " --skip-existing": true} {
		if _, ok := lookupNounBuiltin("media", "upload", globals{}, strings.Fields(tail)); ok != want {
			t.Errorf("dispatch %q to the batch = %v, want %v", tail, ok, want)
		}
	}
	if _, err := parseMediaBatchArgs([]string{"--concurrency", "17", dir}); err == nil {
		t.Error("--concurrency 17 is over the cap and must be refused")
	}
}

// Every file is sent, never more than --concurrency at once; a refused file
// does not stop the others, and the exit is non-zero and names it.
func TestMediaUploadBatchCapsConcurrencyAndReportsAFailure(t *testing.T) {
	s := newMediaBatchFake(t)
	dir := mediaBatchDir(t, "1.png", "2.png", "3.png", "4.png", "5.png", "bad.png")
	code, stdout, stderr := runDocVerb(runMediaUploadBatch, s.ctx, globals{}, dir, "--concurrency", "2")
	if code == exitOK || s.uploads() != "1.png,2.png,3.png,4.png,5.png" {
		t.Fatalf("exit %d, uploaded %s; want every file but bad.png and a non-zero exit", code, s.uploads())
	}
	s.mu.Lock()
	peak := s.maxSeen
	s.mu.Unlock()
	if peak != 2 {
		t.Errorf("uploads in flight peaked at %d, want 2", peak)
	}
	bad := filepath.Join(dir, "bad.png")
	if strings.Count(stdout, "uploaded  ") != 5 || !strings.Contains(stdout, "failed    "+bad) || !strings.Contains(stdout, "5 uploaded, 0 skipped, 1 failed") {
		t.Errorf("want one line per file and the count:\n%s", stdout)
	}
	if !strings.Contains(stderr, "1 file(s) failed: "+bad) {
		t.Errorf("the error must name the failed file:\n%s", stderr)
	}
}

// --dry-run sends nothing; a second run with --skip-existing uploads nothing.
func TestMediaUploadBatchSkipExisting(t *testing.T) {
	s := newMediaBatchFake(t)
	dir := mediaBatchDir(t, "a.jpg", "b.png")
	if code, _, _ := runDocVerb(runMediaUploadBatch, s.ctx, globals{dryRun: true}, dir); code != exitOK || s.uploads() != "" {
		t.Fatalf("--dry-run: exit %d, uploaded %s", code, s.uploads())
	}
	for run, want := range []string{"2 uploaded, 0 skipped", "0 uploaded, 2 skipped"} {
		code, stdout, stderr := runDocVerb(runMediaUploadBatch, s.ctx, globals{}, dir, "--skip-existing")
		if code != exitOK || s.uploads() != "a.jpg,b.png" || !strings.Contains(stdout, want) {
			t.Fatalf("run %d: exit %d, uploaded %s, want %q\n%s%s", run+1, code, s.uploads(), want, stdout, stderr)
		}
	}
}
