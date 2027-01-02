package cli

import (
	"encoding/json"
	"maps"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// Asset ids and file names of a length that leaves little room in 255 bytes.
var (
	uuidAsset  = "0b1c2d3e-4f50-4617-8283-94a5b6c7d8e9"
	idOf200    = strings.Repeat("i", 200)
	idOf199    = strings.Repeat("j", 199)
	longNFC    = strings.Repeat("\u00e5", 65) + ".png"  // 134 bytes
	longNFD    = strings.Repeat("a\u030a", 65) + ".png" // 199 bytes
	longLetter = strings.Repeat("b", 100)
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
		"up": "Logo.png", "low": "logo.png", "same": "logo.png", "pre": "low-LOGO.png",
		"nfc": "bl\u00e5b\u00e6r.png", "nfd": "bla\u030ab\u00e6r.png", "sz": "stra\u00dfe.png", "ss": "STRASSE.png",
		"part": "logo.png.partial", "part2": "low-logo.png.partial",
		"long1": longNFC, "long2": uuidAsset + "-" + longNFC, uuidAsset: longNFD,
		"cap1": strings.ToUpper(longLetter) + ".png", idOf200: longLetter + ".png",
		"cap2": "A." + strings.ToUpper(longLetter), idOf199: "a." + longLetter,
	} { // each of these files holds its own id
		assets[id] = map[string]any{"id": id, "originalName": name, "path": "2026/" + id + ".png", "size": len(id)}
		files["2026/"+id+".png"] = id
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

// Names that differ only in upper and lower case, or in how å is encoded, are
// one file on a Mac. The later asset gets its id in front, as one of an equal
// name does, on every system: the printed names are compared, so the test does
// not depend on the disk it runs on.
func TestMediaDownloadKeepsBothFilesOfOneName(t *testing.T) {
	ctx, _ := newMediaDownloadFake(t)
	run := func(t *testing.T, ids, want string, flags ...string) {
		dir := t.TempDir()
		code, stdout, stderr := runDocVerb(runMediaDownload, ctx, globals{}, append([]string{ids, "--out", dir}, flags...)...)
		names, lines := strings.Split(want, ","), ""
		for i, id := range strings.Split(ids, ",") {
			lines += "saved   " + filepath.Join(dir, names[i]) + "  " + id + "\n"
		}
		if lines += strconv.Itoa(len(names)) + " saved, 0 failed\n"; code != exitOK || stdout != lines {
			t.Errorf("exit %d, printed:\n%swant:\n%s%s", code, stdout, lines, stderr)
		}
		for i, id := range strings.Split(ids, ",") {
			if got, err := os.ReadFile(filepath.Join(dir, names[i])); err != nil || string(got) != id {
				t.Errorf("%s holds %q (%v), want the file of %s", names[i], got, err, id)
			}
		}
	}
	for _, c := range []struct{ name, ids, want string }{
		{"equal names", "low,same", "logo.png,same-logo.png"},
		{"upper and lower case", "up,low,same", "Logo.png,low-logo.png,same-logo.png"},
		{"the name with the id is taken too", "up,pre,low", "Logo.png,low-LOGO.png,low-2.png"},
		{"a long name with the id is taken too", "long1,long2," + uuidAsset, longNFC + "," + uuidAsset + "-" + longNFC + "," + uuidAsset + "-2.png"},
		{"no room for the id", "cap1," + idOf200, strings.ToUpper(longLetter) + ".png," + idOf200 + "-2.png"},
		{"no room for the ending", "cap2," + idOf199, "A." + strings.ToUpper(longLetter) + "," + idOf199 + "-2"},
		{"one asset twice after a name like its own", "up,low,low", "Logo.png,low-logo.png,low-2.png"},
		{"å in two encodings", "nfc,nfd", "bl\u00e5b\u00e6r.png,nfd-bla\u030ab\u00e6r.png"},
		{"ß and SS", "sz,ss", "stra\u00dfe.png,ss-STRASSE.png"},
		{"other names", "up,nfc,sz", "Logo.png,bl\u00e5b\u00e6r.png,stra\u00dfe.png"},
	} {
		t.Run(c.name, func(t *testing.T) { run(t, c.ids, c.want) })
		t.Run(c.name+" with --force", func(t *testing.T) { run(t, c.ids, c.want, "--force") })
	}
	// One asset listed many times is still saved under two names at most.
	t.Run("one asset three times with --force", func(t *testing.T) {
		run(t, "low,low,low", "logo.png,low-logo.png,low-logo.png", "--force")
		run(t, "same,low,low", "logo.png,low-logo.png,low-logo.png", "--force")
	})
	t.Run("one asset three times", func(t *testing.T) {
		for _, ids := range []string{"low,low,low", "same,low,low", "up,low,low,low"} {
			code, stdout, stderr := runDocVerb(runMediaDownload, ctx, globals{}, ids, "--out", t.TempDir())
			if code != exitGeneric || !strings.Contains(stdout, " saved, 1 failed") || !strings.Contains(stdout, "already exists") {
				t.Errorf("%s: exit %d, want only the last to fail:\n%s%s", ids, code, stdout, stderr)
			}
		}
	})
}

// A file is written under another name until it is whole. That name is never
// one another asset of the call has, or one that was in the folder before.
func TestMediaDownloadLeavesPartialNamesAlone(t *testing.T) {
	ctx, _ := newMediaDownloadFake(t)
	for _, c := range []struct {
		ids, before string // before is a file that was in the folder
		want        map[string]string
	}{
		{"part,low", "", map[string]string{"logo.png.partial": "part", "logo.png": "low"}},
		{"up,part2,low", "", map[string]string{"Logo.png": "up", "low-logo.png.partial": "part2", "low-logo.png": "low"}},
		{"low", "logo.png.partial", map[string]string{"logo.png.partial": "mine", "logo.png": "low"}},
		{"bad", "bad.png.partial", map[string]string{"bad.png.partial": "mine"}},
	} {
		for _, flags := range [][]string{nil, {"--force"}} {
			t.Run(strings.Join(append([]string{c.ids}, flags...), " "), func(t *testing.T) {
				dir := t.TempDir()
				if c.before != "" {
					if err := os.WriteFile(filepath.Join(dir, c.before), []byte("mine"), 0o644); err != nil {
						t.Fatal(err)
					}
				}
				code, stdout, stderr := runDocVerb(runMediaDownload, ctx, globals{}, append([]string{c.ids, "--out", dir}, flags...)...)
				if (code == exitOK) != (c.ids != "bad") {
					t.Errorf("exit %d\n%s%s", code, stdout, stderr)
				}
				got := map[string]string{}
				entries, _ := os.ReadDir(dir)
				for _, e := range entries {
					got[e.Name()] = readDownloaded(t, filepath.Join(dir, e.Name()))
				}
				if !maps.Equal(got, c.want) {
					t.Errorf("the folder holds %v, want %v\n%s%s", got, c.want, stdout, stderr)
				}
			})
		}
	}
}

// A disk can hold one file for two names that the letter rules do not know, as
// Windows does for "a.png." and "a.png". A link stands in for that here: a name
// is taken when a file of the call is under it, not when an older file is.
func TestMediaDownloadNameOfASavedFileIsTaken(t *testing.T) {
	dir := t.TempDir()
	for _, name := range []string{"saved.png", "older.png"} {
		if err := os.WriteFile(filepath.Join(dir, name), []byte(name), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Link(filepath.Join(dir, "saved.png"), filepath.Join(dir, "other.png")); err != nil {
		t.Fatal(err)
	}
	st, err := os.Lstat(filepath.Join(dir, "saved.png"))
	if err != nil {
		t.Fatal(err)
	}
	names := mediaDownloadNames{asked: map[string]bool{}, given: map[string]string{}, taken: map[string]bool{}, saved: []os.FileInfo{st}}
	for name, want := range map[string]string{"other.png": "id1-other.png", "older.png": "older.png"} {
		if got := names.pick(dir, "id1", name); got != want {
			t.Errorf("%s is saved as %s, want %s", name, got, want)
		}
	}
}

// The second fetch of low failed. A disk that ignores a final dot can then
// save another asset under the name chosen for that failed fetch. A hard link
// makes two spellings refer to one file here too, even on Linux.
func TestMediaDownloadChecksNameAgainAfterFailure(t *testing.T) {
	dir := t.TempDir()
	names := mediaDownloadNames{asked: map[string]bool{}, given: map[string]string{}, taken: map[string]bool{}}
	names.pick(dir, "up", "Logo.png")
	names.pick(dir, "low", "logo.png")
	if got := names.pick(dir, "low", "logo.png"); got != "low-2.png" {
		t.Fatalf("second fetch chose %q, want low-2.png", got)
	}
	other := filepath.Join(dir, names.pick(dir, "c", "other.png"))
	if err := os.WriteFile(other, []byte("c"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Link(other, filepath.Join(dir, "low-2.png")); err != nil {
		t.Fatal(err)
	}
	st, err := os.Lstat(other)
	if err != nil {
		t.Fatal(err)
	}
	names.saved = append(names.saved, st)
	if got := names.pick(dir, "low", "logo.png"); got != "low-3.png" {
		t.Fatalf("retry chose %q, want low-3.png to keep c with --force", got)
	}
}

// Another download can finish after the first check but before this one.
func TestMediaDownloadKeepsFileCreatedDuringFetch(t *testing.T) {
	dir := t.TempDir()
	dest := filepath.Join(dir, "logo.png")
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasSuffix(r.URL.Path, "/logo.png") {
			if err := os.WriteFile(dest, []byte("mine"), 0o644); err != nil {
				t.Error(err)
			}
			_, _ = w.Write([]byte("new"))
			return
		}
		_, _ = w.Write([]byte(`{"result":{"id":"one","originalName":"logo.png","path":"2026/logo.png","size":3}}`))
	}))
	defer srv.Close()
	ctx := manifest.Context{Server: srv.URL}
	code, stdout, stderr := runDocVerb(runMediaDownload, ctx, globals{}, "one", "--out", dir)
	if got := readDownloaded(t, dest); code != exitGeneric || got != "mine" ||
		!strings.Contains(stdout, "already exists") || !strings.Contains(stdout, "0 saved, 1 failed") {
		t.Fatalf("exit %d, file %q, want a refusal and the original file\n%s%s", code, got, stdout, stderr)
	}
	if entries, err := os.ReadDir(dir); err != nil || len(entries) != 1 {
		t.Errorf("want only the original file, got %v (%v)", entries, err)
	}
}

// A failed rename must release its claim, but not a competing download's file.
func TestMediaDownloadRenameFailure(t *testing.T) {
	dir := t.TempDir()
	dest := filepath.Join(dir, "logo.png")
	missing := filepath.Join(dir, "missing")
	if err := mediaDownloadRename(missing, dest); err == nil {
		t.Fatal("rename of a missing file succeeded")
	}
	if _, err := os.Lstat(dest); !os.IsNotExist(err) {
		t.Fatalf("reservation left behind: %v", err)
	}
	if err := os.WriteFile(dest, []byte("first"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := mediaDownloadRename(missing, dest); !os.IsExist(err) || readDownloaded(t, dest) != "first" {
		t.Fatalf("expected the competing file to be kept: %v", err)
	}
}
