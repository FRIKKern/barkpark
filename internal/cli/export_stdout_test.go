package cli

import (
	"bytes"
	"errors"
	"io"
	"net/http/httptest"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// fullDisk is a redirected stdout on a disk with room for `room` more bytes.
// With lateErr it takes every byte and reports the loss only when synced, as a
// network drive can.
type fullDisk struct {
	got     bytes.Buffer
	room    int
	refused int
	lateErr error
}

func (d *fullDisk) Write(p []byte) (int, error) {
	if d.lateErr != nil || len(p) <= d.room {
		d.room -= len(p)
		return d.got.Write(p)
	}
	n, _ := d.got.Write(p[:d.room])
	d.room = 0
	d.refused++
	return n, syscall.ENOSPC
}

func (d *fullDisk) Sync() error { return d.lateErr }

// `bp export > backup.ndjson` on a disk that fills up stops at the first write
// that fails, says the file is not whole, and exits non-zero.
func TestRunExportStopsWhenStdoutCannotBeWritten(t *testing.T) {
	line := len(`{"_id":"a"}` + "\n")
	for name, c := range map[string]struct {
		disk *fullDisk
		args []string
		want string
	}{
		"full after one document":      {&fullDisk{room: line + 4}, nil, "stopped after 1 documents"},
		"full from the start":          {&fullDisk{}, nil, "stopped after 0 documents"},
		"full, chosen documents":       {&fullDisk{room: line + 4}, []string{"--id", "a,b,c"}, "stopped after 1 documents"},
		"reported only at the end":     {&fullDisk{lateErr: syscall.ENOSPC}, nil, "cannot flush"},
		"at the end, chosen documents": {&fullDisk{lateErr: syscall.ENOSPC}, []string{"--id", "a,b,c"}, "cannot flush"},
	} {
		t.Run(name, func(t *testing.T) {
			srv := exportServeDocs(t, "a", "b", "c")
			var se bytes.Buffer
			ctx := manifest.Context{Server: srv.URL, Dataset: "production"}

			if code := runExport(newWriter(c.disk, &se), globals{}, ctx, c.args); code != exitGeneric {
				t.Errorf("exit = %d, want %d", code, exitGeneric)
			}
			for _, want := range []string{c.want, "PARTIAL, do not restore from it", syscall.ENOSPC.Error()} {
				if !strings.Contains(se.String(), want) {
					t.Errorf("stderr = %q, want %q", se.String(), want)
				}
			}
			if strings.Contains(se.String(), "exported ") {
				t.Errorf("stderr = %q, must not claim a completed export", se.String())
			}
			if c.disk.refused > 1 {
				t.Errorf("%d writes after the disk was full, want the export to stop at the first", c.disk.refused)
			}
		})
	}
}

// brokenOut is a redirected stdout whose Write and Sync answer as a test says.
type brokenOut struct {
	writeErr error
	onSync   func() error
}

func (o *brokenOut) Write(p []byte) (int, error) {
	if o.writeErr != nil {
		return 0, &os.PathError{Op: "write", Path: "/dev/stdout", Err: o.writeErr}
	}
	return len(p), nil
}

func (o *brokenOut) Sync() error {
	if o.onSync == nil {
		return nil
	}
	return o.onSync()
}

func exportInto(t *testing.T, stdout io.Writer, srv *httptest.Server) (int, string) {
	t.Helper()
	var se bytes.Buffer
	code := runExport(newWriter(stdout, &se), globals{}, manifest.Context{Server: srv.URL, Dataset: "production"}, nil)
	return code, se.String()
}

// A drive that cannot sync has lost nothing: the copy is whole. macOS answers
// ENOTTY on some drives, and Go falls back to a plain fsync only on ENOTSUP.
func TestRunExportIsWholeOnADriveThatCannotSync(t *testing.T) {
	for _, errno := range []syscall.Errno{syscall.ENOTTY, syscall.EINVAL, syscall.ENOTSUP, syscall.ENOSYS} {
		out := &brokenOut{onSync: func() error { return &os.PathError{Op: "sync", Path: "/dev/stdout", Err: errno} }}
		code, stderr := exportInto(t, out, exportServeDocs(t, "a", "b", "c"))
		if code != exitOK || !strings.Contains(stderr, "exported 3 documents") || strings.Contains(stderr, "PARTIAL") {
			t.Errorf("sync answers %v: exit = %d, stderr = %q, want a completed export", errno, code, stderr)
		}
	}
}

// The Windows numbers count as "cannot sync" on Windows only.
func TestSyncUnsupportedKnowsTheWindowsNumbers(t *testing.T) {
	for _, c := range []struct {
		goos  string
		errno syscall.Errno
		want  bool
	}{
		{"windows", 1, true}, {"windows", 87, true},
		{"linux", 1, false}, {"darwin", 1, false}, {"linux", 87, false},
		{"windows", syscall.ENOSPC, false}, {"darwin", syscall.EIO, false}, {"linux", syscall.EIO, false},
	} {
		if got := syncUnsupported(c.goos, &os.PathError{Op: "sync", Path: "out", Err: c.errno}); got != c.want {
			t.Errorf("%s, error %d: unsupported = %v, want %v", c.goos, int(c.errno), got, c.want)
		}
	}
}

// When bp cannot tell what stdout is, it still asks for the sync. A file that
// answers nothing at all is not a whole backup.
func TestRunExportFailsWhenStdoutCannotBeExamined(t *testing.T) {
	f, err := os.Create(filepath.Join(t.TempDir(), "backup.ndjson"))
	if err != nil {
		t.Fatal(err)
	}
	f.Close()
	// No documents, so no write fails first.
	code, stderr := exportInto(t, f, exportServeDocs(t))
	if code != exitGeneric || !strings.Contains(stderr, "cannot flush") || strings.Contains(stderr, "exported ") {
		t.Errorf("exit = %d, stderr = %q, want a refusal to call the file whole", code, stderr)
	}
}

// Ctrl-C while the drive saves the last bytes stops the run there: no receipt,
// and no media after it. The documents are all in the file, and bp says so.
func TestRunExportStopsOnCtrlCDuringTheFinalSync(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("a Windows process cannot send itself Ctrl-C through os.Process.Signal")
	}
	out := &brokenOut{onSync: func() error {
		got := make(chan os.Signal, 1)
		signal.Notify(got, os.Interrupt)
		defer signal.Stop(got)
		self, err := os.FindProcess(os.Getpid())
		if err != nil {
			return err
		}
		if err := self.Signal(os.Interrupt); err != nil {
			return err
		}
		<-got
		time.Sleep(200 * time.Millisecond) // runExport hears it on a goroutine of its own
		return nil
	}}
	code, stderr := exportInto(t, out, exportServeDocs(t, "a", "b", "c"))
	if code != exitGeneric || !strings.Contains(stderr, "INTERRUPTED") || !strings.Contains(stderr, "holds all 3 documents") {
		t.Errorf("exit = %d, stderr = %q, want an interrupted run with a whole file", code, stderr)
	}
	if strings.Contains(stderr, "exported ") || strings.Contains(stderr, "PARTIAL") {
		t.Errorf("stderr = %q, want neither a receipt nor a claim that the file is cut", stderr)
	}
}

// The disk fills up on the server's incomplete marker. The file then lacks the
// line that makes `bp import` refuse it, so both faults are named.
func TestRunExportNamesAMarkerItCouldNotWrite(t *testing.T) {
	room := len(`{"_id":"a","_type":"post"}`+"\n") + len(`{"_id":"b","_type":"post"}`+"\n")
	code, stderr := exportInto(t, &fullDisk{room: room}, exportServeMarked(t))
	if code != exitGeneric {
		t.Errorf("exit = %d, want %d", code, exitGeneric)
	}
	for _, want := range []string{"the server ended the export early", syscall.ENOSPC.Error(), "PARTIAL, do not restore from it"} {
		if !strings.Contains(stderr, want) {
			t.Errorf("stderr = %q, want %q", stderr, want)
		}
	}
}

// `bp export | head` on Windows: no signal ends bp there. The write fails with
// one of these numbers, and bp reads on and ends as it does without a fault.
// The numbers are the Windows API's, so this holds the rule on every system.
func TestRunExportReadsOnWhenAWindowsReaderHasGone(t *testing.T) {
	for name, errno := range map[string]syscall.Errno{
		"ERROR_BROKEN_PIPE":        109,
		"ERROR_NO_DATA":            232,
		"ERROR_PIPE_NOT_CONNECTED": 233,
	} {
		code, stderr := exportInto(t, &brokenOut{writeErr: errno}, exportServeDocs(t, "a", "b", "c"))
		if code != exitOK || !strings.Contains(stderr, "exported 3 documents (36 bytes)") || strings.Contains(stderr, "PARTIAL") {
			t.Errorf("%s: exit = %d, stderr = %q, want the export to end as before", name, code, stderr)
		}
	}
}

// `bp export | head` on macOS and Linux: the system ends bp with SIGPIPE, so
// it says nothing.
func TestExportIntoAClosedPipeIsQuiet(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("Windows has no SIGPIPE; TestRunExportReadsOnWhenAWindowsReaderHasGone holds the rule there")
	}
	srv := exportServeDocs(t, "a", "b", "c")
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer w.Close()
	r.Close()

	home := t.TempDir()
	var se bytes.Buffer
	cmd := exec.Command(os.Args[0], "export", "--server", srv.URL)
	cmd.Dir = home
	cmd.Env = []string{"BP_TEST_AS_BP=1", "HOME=" + home, "XDG_CONFIG_HOME=" + home, "PATH=" + os.Getenv("PATH")}
	cmd.Stdout, cmd.Stderr = w, &se
	err = cmd.Run()
	var ended *exec.ExitError
	if !errors.As(err, &ended) {
		t.Fatalf("bp ended with %v, want it to start and be ended by the pipe", err)
	}
	if ws, ok := ended.Sys().(syscall.WaitStatus); !ok || !ws.Signaled() || ws.Signal() != syscall.SIGPIPE {
		t.Errorf("bp ended with %v, want SIGPIPE", err)
	}
	if se.Len() != 0 {
		t.Errorf("stderr = %q, want nothing", se.String())
	}
}
