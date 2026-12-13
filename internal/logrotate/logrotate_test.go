package logrotate

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"
)

func readOrEmpty(t *testing.T, p string) string {
	t.Helper()
	b, err := os.ReadFile(p)
	if os.IsNotExist(err) {
		return ""
	}
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func exists(p string) bool {
	_, err := os.Stat(p)
	return err == nil
}

// Cap reached → the live file moves to .1 and a fresh one starts.
func TestWriteRotatesAtCap(t *testing.T) {
	p := filepath.Join(t.TempDir(), "server.log")
	w, err := Open(p, 10, 3)
	if err != nil {
		t.Fatal(err)
	}
	defer w.Close()

	mustWrite(t, w, "aaaaaaaa\n") // 9 bytes, fits
	mustWrite(t, w, "bbbb\n")     // 9+5 > 10 → rotate first

	if got := readOrEmpty(t, p+".1"); got != "aaaaaaaa\n" {
		t.Fatalf(".1 = %q, want the first line", got)
	}
	if got := readOrEmpty(t, p); got != "bbbb\n" {
		t.Fatalf("live = %q, want the second line", got)
	}
}

// N old files are kept and the oldest is dropped.
func TestKeepsNAndDropsOldest(t *testing.T) {
	p := filepath.Join(t.TempDir(), "server.log")
	w, err := Open(p, 4, 3)
	if err != nil {
		t.Fatal(err)
	}
	defer w.Close()

	for _, line := range []string{"001\n", "002\n", "003\n", "004\n", "005\n", "006\n"} {
		mustWrite(t, w, line) // each line fills the cap, so every next write rotates
	}

	want := map[string]string{
		p:        "006\n",
		p + ".1": "005\n",
		p + ".2": "004\n",
		p + ".3": "003\n",
	}
	for f, body := range want {
		if got := readOrEmpty(t, f); got != body {
			t.Errorf("%s = %q, want %q", filepath.Base(f), got, body)
		}
	}
	if exists(p + ".4") {
		t.Errorf("%s exists; only 3 old files should be kept", filepath.Base(p+".4"))
	}
}

// keep=0 means no history: the live file is cut and restarted.
func TestKeepZeroHasNoHistory(t *testing.T) {
	p := filepath.Join(t.TempDir(), "server.log")
	w, err := Open(p, 4, 0)
	if err != nil {
		t.Fatal(err)
	}
	defer w.Close()
	mustWrite(t, w, "aaa\n")
	mustWrite(t, w, "bbb\n")
	if got := readOrEmpty(t, p); got != "bbb\n" {
		t.Fatalf("live = %q", got)
	}
	if exists(p + ".1") {
		t.Fatal(".1 exists with keep=0")
	}
}

// A single write larger than the cap is split; no file passes the cap.
func TestOversizeWriteNeverPassesCap(t *testing.T) {
	p := filepath.Join(t.TempDir(), "server.log")
	w, err := Open(p, 4, 5)
	if err != nil {
		t.Fatal(err)
	}
	defer w.Close()
	n, err := w.Write([]byte("0123456789"))
	if err != nil || n != 10 {
		t.Fatalf("Write = %d, %v", n, err)
	}
	if got := readOrEmpty(t, p+".2") + readOrEmpty(t, p+".1") + readOrEmpty(t, p); got != "0123456789" {
		t.Fatalf("joined = %q", got)
	}
	for _, f := range []string{p, p + ".1", p + ".2"} {
		if fi, _ := os.Stat(f); fi.Size() > 4 {
			t.Errorf("%s is %d bytes, cap 4", filepath.Base(f), fi.Size())
		}
	}
}

// A restart (Open on an over-cap file) rotates before appending, so the
// bound survives restarts; an under-cap file is appended to.
func TestOpenRotatesOverCapFileOnRestart(t *testing.T) {
	dir := t.TempDir()
	p := filepath.Join(dir, "server.log")
	if err := os.WriteFile(p, bytes.Repeat([]byte("x"), 50), 0o644); err != nil {
		t.Fatal(err)
	}
	w, err := Open(p, 10, 2)
	if err != nil {
		t.Fatal(err)
	}
	mustWrite(t, w, "new\n")
	w.Close()
	if got := readOrEmpty(t, p); got != "new\n" {
		t.Fatalf("live = %q, want a fresh file", got)
	}
	if fi, _ := os.Stat(p + ".1"); fi == nil || fi.Size() != 50 {
		t.Fatalf(".1 should hold the old 50 bytes")
	}
	if fi, _ := os.Stat(p); fi.Mode().Perm() != 0o600 {
		t.Fatalf("live perms = %o, want 0600", fi.Mode().Perm())
	}

	w, err = Open(p, 10, 2)
	if err != nil {
		t.Fatal(err)
	}
	mustWrite(t, w, "more\n")
	w.Close()
	if got := readOrEmpty(t, p); got != "new\nmore\n" {
		t.Fatalf("live = %q, want an append to the under-cap file", got)
	}
}

func TestRotateIfOver(t *testing.T) {
	dir := t.TempDir()
	p := filepath.Join(dir, "phx.log")
	if err := RotateIfOver(p, 10, 2); err != nil {
		t.Fatalf("missing file: %v", err)
	}
	if err := os.WriteFile(p, []byte("small"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := RotateIfOver(p, 10, 2); err != nil || exists(p+".1") {
		t.Fatalf("under cap should not rotate (err %v)", err)
	}
	if err := os.WriteFile(p, []byte("0123456789"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := RotateIfOver(p, 10, 2); err != nil {
		t.Fatal(err)
	}
	if exists(p) || readOrEmpty(t, p+".1") != "0123456789" {
		t.Fatal("at cap should move the file to .1")
	}
}

// Concurrent writers (stdout + stderr) keep every line whole and the total
// bounded by cap × (keep+1).
func TestConcurrentWritesStayBounded(t *testing.T) {
	p := filepath.Join(t.TempDir(), "server.log")
	const max, keep = 100, 3
	w, err := Open(p, max, keep)
	if err != nil {
		t.Fatal(err)
	}
	var wg sync.WaitGroup
	for g := 0; g < 4; g++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for i := 0; i < 200; i++ {
				if _, err := w.Write([]byte("log-line\n")); err != nil {
					t.Error(err)
					return
				}
			}
		}()
	}
	wg.Wait()
	w.Close()

	var total int64
	for _, f := range []string{p, p + ".1", p + ".2", p + ".3"} {
		b := readOrEmpty(t, f)
		total += int64(len(b))
		if len(b) > max {
			t.Errorf("%s = %d bytes, cap %d", filepath.Base(f), len(b), max)
		}
		for _, l := range strings.Split(strings.TrimSuffix(b, "\n"), "\n") {
			if l != "" && l != "log-line" {
				t.Fatalf("torn line %q in %s", l, filepath.Base(f))
			}
		}
	}
	if total > max*(keep+1) {
		t.Fatalf("total %d > bound %d", total, max*(keep+1))
	}
	if exists(p + ".4") {
		t.Fatal(".4 exists")
	}
}

func TestOpenRejectsBadLimits(t *testing.T) {
	p := filepath.Join(t.TempDir(), "x.log")
	if _, err := Open(p, 0, 1); err == nil {
		t.Error("max 0 accepted")
	}
	if _, err := Open(p, 1, -1); err == nil {
		t.Error("keep -1 accepted")
	}
}

func mustWrite(t *testing.T, w *Writer, s string) {
	t.Helper()
	if _, err := w.Write([]byte(s)); err != nil {
		t.Fatal(err)
	}
}

// fakeClock makes the retry wait testable without sleeping.
type fakeClock struct{ t time.Time }

func (c *fakeClock) now() time.Time          { return c.t }
func (c *fakeClock) advance(d time.Duration) { c.t = c.t.Add(d) }

func openForFailure(t *testing.T, p string, maxBytes int64, keep int) (*Writer, *fakeClock, *bytes.Buffer) {
	t.Helper()
	w, err := Open(p, maxBytes, keep)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { w.Close() })
	clk := &fakeClock{t: time.Date(2026, 12, 11, 12, 0, 0, 0, time.UTC)}
	var notes bytes.Buffer
	w.now, w.notices = clk.now, &notes
	return w, clk, &notes
}

// writeNoFail is what os/exec's copy goroutine sees: every write must report
// the whole buffer and no error, or the server's pipe breaks.
func writeNoFail(t *testing.T, w *Writer, s string) {
	t.Helper()
	n, err := w.Write([]byte(s))
	if err != nil || n != len(s) {
		t.Fatalf("Write(%q) = %d, %v; want %d, nil", s, n, err, len(s))
	}
}

// The log folder turns read-only mid-run: the rotation it needs fails, the
// bytes are dropped without an error, and once the folder is writable again
// the next write (after the retry wait) rotates and logging resumes.
func TestWriterReadOnlyFolderDropsThenResumes(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("root ignores folder permissions")
	}
	dir := filepath.Join(t.TempDir(), "logs")
	p := filepath.Join(dir, "server.log")
	w, clk, notes := openForFailure(t, p, 100, 2)

	writeNoFail(t, w, strings.Repeat("a", 59)+"\n")
	if err := os.Chmod(dir, 0o500); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.Chmod(dir, 0o700) })

	writeNoFail(t, w, strings.Repeat("b", 59)+"\n") // needs a rotation: refused
	writeNoFail(t, w, strings.Repeat("c", 59)+"\n") // inside the retry wait: dropped untried
	clk.advance(retryEvery)
	writeNoFail(t, w, strings.Repeat("d", 59)+"\n") // retried, still refused
	if strings.Count(notes.String(), "cannot write") != 1 {
		t.Fatalf("want exactly one failure note, got:\n%s", notes)
	}

	if err := os.Chmod(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	writeNoFail(t, w, "too soon\n") // the wait from the last refusal still runs
	clk.advance(retryEvery)
	back := strings.Repeat("e", 59) + "\n" // needs the rotation that failed before
	writeNoFail(t, w, back)

	if got := readOrEmpty(t, p+".1"); got != strings.Repeat("a", 59)+"\n" {
		t.Fatalf(".1 = %q, want the line from before the failure", got)
	}
	if got := readOrEmpty(t, p); got != back {
		t.Fatalf("live = %q, want only the line after recovery", got)
	}
	if !strings.Contains(notes.String(), "writable again; 189 bytes were dropped") {
		t.Fatalf("no recovery note with the dropped count:\n%s", notes)
	}
}

// A rename that fails during rotation leaves the live file open (not nil, not
// closed); the write is dropped, and the next attempt after the wait rotates.
func TestWriterFailedRenameRecovers(t *testing.T) {
	p := filepath.Join(t.TempDir(), "server.log")
	w, clk, notes := openForFailure(t, p, 10, 2)
	writeNoFail(t, w, "aaaaaaaa\n")

	fail := true
	rename = func(from, to string) error {
		if fail {
			return &os.LinkError{Op: "rename", Old: from, New: to, Err: syscall.EIO}
		}
		return os.Rename(from, to)
	}
	t.Cleanup(func() { rename = os.Rename })

	writeNoFail(t, w, "bbbb\n")
	if w.f == nil {
		t.Fatal("live file left closed after a failed rotation")
	}
	if got := readOrEmpty(t, p); got != "aaaaaaaa\n" {
		t.Fatalf("live = %q; the dropped write must not push it past the cap", got)
	}

	fail = false
	clk.advance(retryEvery)
	writeNoFail(t, w, "cccc\n")
	if got := readOrEmpty(t, p+".1"); got != "aaaaaaaa\n" {
		t.Fatalf(".1 = %q", got)
	}
	if got := readOrEmpty(t, p); got != "cccc\n" {
		t.Fatalf("live = %q, want the write after recovery", got)
	}
	if !strings.Contains(notes.String(), "input/output error") || !strings.Contains(notes.String(), "writable again; 5 bytes") {
		t.Fatalf("notes:\n%s", notes)
	}
}

// A write error on the open file (a full disk looks like this) drops the
// rest, closes the file, and a later write reopens it.
func TestWriterWriteErrorReopens(t *testing.T) {
	p := filepath.Join(t.TempDir(), "server.log")
	w, clk, _ := openForFailure(t, p, 1000, 1)
	writeNoFail(t, w, "one\n")
	w.f.Close() // the next f.Write fails, as with ENOSPC
	writeNoFail(t, w, "lost\n")
	if w.f != nil {
		t.Fatal("failed file not let go")
	}
	clk.advance(retryEvery)
	writeNoFail(t, w, "two\n")
	if got := readOrEmpty(t, p); got != "one\ntwo\n" {
		t.Fatalf("live = %q", got)
	}
}

// Notes are rate-limited: a failure that flaps within noteEvery is noted once.
func TestWriterNotesAtMostOncePerMinute(t *testing.T) {
	p := filepath.Join(t.TempDir(), "server.log")
	w, clk, notes := openForFailure(t, p, 1000, 1)
	for i := 0; i < 5; i++ {
		w.f.Close()
		writeNoFail(t, w, "x\n") // fails
		clk.advance(retryEvery)
		writeNoFail(t, w, "y\n") // recovers
	}
	if n := strings.Count(notes.String(), "cannot write"); n != 1 {
		t.Fatalf("%d failure notes in 5 s, want 1:\n%s", n, notes)
	}
}

// After Close, a straggling write (a watcher still on the pipe) is dropped
// without an error.
func TestWriterWriteAfterCloseIsQuiet(t *testing.T) {
	p := filepath.Join(t.TempDir(), "server.log")
	w, _, notes := openForFailure(t, p, 1000, 1)
	w.Close()
	writeNoFail(t, w, "late\n")
	if notes.Len() != 0 || readOrEmpty(t, p) != "" {
		t.Fatalf("closed writer wrote or noted: %q / %q", readOrEmpty(t, p), notes)
	}
}
