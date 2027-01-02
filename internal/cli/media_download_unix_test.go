//go:build unix

package cli

import (
	"os"
	"path/filepath"
	"syscall"
	"testing"
)

// The creator can write through the original descriptor even when the
// resulting file is read-only. Reopening it for writing fails on Linux.
func TestMediaDownloadReadOnlyUmask(t *testing.T) {
	ctx, _ := newMediaDownloadFake(t)
	dir := t.TempDir()
	defer syscall.Umask(syscall.Umask(0o277))
	code, stdout, stderr := runDocVerb(runMediaDownload, ctx, globals{}, "a1", "--out", dir)
	if code != exitOK {
		t.Fatalf("exit %d, want a saved file\n%s%s", code, stdout, stderr)
	}
	dest := filepath.Join(dir, "evil.png")
	st, err := os.Stat(dest)
	if err != nil {
		t.Fatal(err)
	}
	if got := readDownloaded(t, dest); got != "hello" || st.Mode().Perm() != 0o400 {
		t.Errorf("got %q mode %04o, want hello mode 0400", got, st.Mode().Perm())
	}
}
