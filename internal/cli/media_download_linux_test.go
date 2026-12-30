package cli

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"

	"golang.org/x/sys/unix"
)

// Watch writes throughout the save. Checking only the bytes after it returns
// would also pass if the fallback copied into the final name a piece at a time.
func TestMediaDownloadNoLinkNeverWritesToFinalName(t *testing.T) {
	ctx, _ := newMediaDownloadFake(t)
	dir := t.TempDir()
	dest := filepath.Join(dir, "logo.png")
	fd, err := unix.InotifyInit1(unix.IN_NONBLOCK | unix.IN_CLOEXEC)
	if err != nil {
		t.Fatal(err)
	}
	defer unix.Close(fd)
	if _, err := unix.InotifyAddWatch(fd, dir, unix.IN_MODIFY); err != nil {
		t.Fatal(err)
	}

	var complete os.FileInfo
	link := func(part, _ string) error {
		if got := readDownloaded(t, part); got != "hello" {
			t.Fatalf("before publication, part holds %q", got)
		}
		complete, err = os.Stat(part)
		if err != nil {
			t.Fatal(err)
		}
		return unix.EOPNOTSUPP
	}
	ref := mediaBlobRef{project: "proj", path: "2026/a1.png", size: 5, sizeKnown: true}
	if err, _ := mediaDownloadSave(newTransferClient(), newMediaPacer(defaultMediaRatePerMinute), ctx, "ws", ref, dest, false, link); err != nil {
		t.Fatal(err)
	}

	// Only two names in this private directory. Each event includes the
	// zero-terminated name, even if the write finished before we read it.
	var events [4096]byte
	n, err := unix.Read(fd, events[:])
	if err != nil || complete == nil || !bytes.Contains(events[:n], []byte(complete.Name()+"\x00")) {
		t.Fatalf("did not observe the write to the part file: %v", err)
	}
	if bytes.Contains(events[:n], []byte("logo.png\x00")) {
		t.Error("observed a write to logo.png during publication; interruption can leave a partial file")
	}
	st, err := os.Stat(dest)
	if err != nil || !os.SameFile(complete, st) || readDownloaded(t, dest) != "hello" {
		t.Fatalf("expected the completed part file under the final name: %v", err)
	}
}
