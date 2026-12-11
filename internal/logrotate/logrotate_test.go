package logrotate

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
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
