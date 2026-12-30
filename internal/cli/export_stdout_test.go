package cli

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net/http"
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
// It is an ordinary file unless mode says otherwise.
type brokenOut struct {
	mode     fs.FileMode
	writeErr error
	writes   int
	onSync   func() error
}

func (o *brokenOut) Write(p []byte) (int, error) {
	o.writes++
	if o.writeErr != nil {
		return 0, &os.PathError{Op: "write", Path: "/dev/stdout", Err: o.writeErr}
	}
	return len(p), nil
}

func (o *brokenOut) Stat() (os.FileInfo, error) { return modeInfo{mode: o.mode}, nil }

type modeInfo struct {
	os.FileInfo
	mode fs.FileMode
}

func (i modeInfo) Mode() fs.FileMode { return i.mode }

// onSystem runs the rest of the test under another system's export rules.
func onSystem(t *testing.T, goos string) {
	t.Helper()
	was := exportGOOS
	exportGOOS = goos
	t.Cleanup(func() { exportGOOS = was })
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

// A Windows drive without FlushFileBuffers has lost nothing: the copy is whole.
func TestRunExportIsWholeOnAWindowsDriveThatCannotSync(t *testing.T) {
	onSystem(t, "windows")
	for _, errno := range []syscall.Errno{1, 87, syscall.ENOTSUP} {
		out := &brokenOut{onSync: func() error { return &os.PathError{Op: "sync", Path: "/dev/stdout", Err: errno} }}
		code, stderr := exportInto(t, out, exportServeDocs(t, "a", "b", "c"))
		if code != exitOK || !strings.Contains(stderr, "exported 3 documents") || strings.Contains(stderr, "PARTIAL") {
			t.Errorf("sync answers %d: exit = %d, stderr = %q, want a completed export", int(errno), code, stderr)
		}
	}
}

// On macOS and Linux no error from the sync is waved through, whatever its
// number. The bytes may all be there, so bp says "may be".
func TestRunExportIsNeverDoneAfterAFailedSyncOnMacOSAndLinux(t *testing.T) {
	for _, goos := range []string{"darwin", "linux"} {
		for _, errno := range []syscall.Errno{syscall.ENOTTY, syscall.EINVAL, syscall.ENOTSUP, syscall.ENOSYS, syscall.EIO, 1, 87, 109, 232, 233} {
			t.Run(fmt.Sprintf("%s/%d", goos, int(errno)), func(t *testing.T) {
				onSystem(t, goos)
				out := &brokenOut{onSync: func() error { return &os.PathError{Op: "sync", Path: "/dev/stdout", Err: errno} }}
				code, stderr := exportInto(t, out, exportServeDocs(t, "a", "b", "c"))
				if code != exitGeneric || !strings.Contains(stderr, "may be PARTIAL, do not restore from it") || strings.Contains(stderr, "exported ") {
					t.Errorf("exit = %d, stderr = %q, want a refusal to call the file whole", code, stderr)
				}
			})
		}
	}
}

// noFullSync is a real file on a Mac drive without F_FULLFSYNC, macFUSE for
// one. Go tries a plain fsync itself only after ENOTSUP.
type noFullSync struct {
	*os.File
	errno syscall.Errno
}

func (f noFullSync) Sync() error { return &os.PathError{Op: "sync", Path: f.Name(), Err: f.errno} }

// A plain fsync that succeeds is a real answer: the export is done. One that
// fails is a failure.
func TestRunExportAsksAMacDriveForAPlainFsync(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("Windows has no plain fsync")
	}
	onSystem(t, "darwin")
	for _, errno := range []syscall.Errno{syscall.ENOTTY, syscall.EINVAL} {
		f, err := os.Create(filepath.Join(t.TempDir(), "backup.ndjson"))
		if err != nil {
			t.Fatal(err)
		}
		code, stderr := exportInto(t, noFullSync{f, errno}, exportServeDocs(t, "a", "b", "c"))
		if code != exitOK || !strings.Contains(stderr, "exported 3 documents") {
			t.Errorf("%v, then a good fsync: exit = %d, stderr = %q, want a completed export", errno, code, stderr)
		}
		f.Close()
		// No documents, so no write fails first.
		code, stderr = exportInto(t, noFullSync{f, errno}, exportServeDocs(t))
		if code != exitGeneric || strings.Contains(stderr, "exported ") {
			t.Errorf("%v, then a bad fsync: exit = %d, stderr = %q, want a failure", errno, code, stderr)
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
		{"linux", syscall.ENOTSUP, false}, {"darwin", syscall.ENOTSUP, false},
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
// The same numbers from a file, or on macOS and Linux, are a failed write like
// any other: the export stops at the first one and does not call the file whole.
func TestRunExportReadsOnOnlyWhenAWindowsPipeHasNoReader(t *testing.T) {
	const pipe, file = fs.ModeNamedPipe, fs.FileMode(0)
	for _, c := range []struct {
		goos    string
		mode    fs.FileMode
		readsOn bool
	}{
		{"windows", pipe, true},
		{"windows", file, false},
		{"linux", pipe, false},
		{"linux", file, false},
		{"darwin", pipe, false},
		{"darwin", file, false},
	} {
		// ERROR_BROKEN_PIPE, ERROR_NO_DATA, ERROR_PIPE_NOT_CONNECTED
		for _, errno := range []syscall.Errno{109, 232, 233} {
			t.Run(fmt.Sprintf("%s/%v/%d", c.goos, c.mode, int(errno)), func(t *testing.T) {
				onSystem(t, c.goos)
				out := &brokenOut{mode: c.mode, writeErr: errno}
				code, stderr := exportInto(t, out, exportServeDocs(t, "a", "b", "c"))
				if c.readsOn {
					if code != exitOK || !strings.Contains(stderr, "exported 3 documents (36 bytes)") || strings.Contains(stderr, "PARTIAL") {
						t.Errorf("exit = %d, stderr = %q, want the export to end as before", code, stderr)
					}
					return
				}
				if code != exitGeneric || !strings.Contains(stderr, "stopped after 0 documents") || !strings.Contains(stderr, "PARTIAL") || strings.Contains(stderr, "exported ") {
					t.Errorf("exit = %d, stderr = %q, want a refusal to call the file whole", code, stderr)
				}
				if out.writes != 1 {
					t.Errorf("%d writes, want the export to stop at the first one that fails", out.writes)
				}
			})
		}
	}
}

// `bp export | head` on macOS and Linux: the system ends bp with SIGPIPE, so
// it says nothing.
func TestExportIntoAClosedPipeIsQuiet(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("Windows has no SIGPIPE; TestRunExportReadsOnOnlyWhenAWindowsPipeHasNoReader holds the rule there")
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

// --out can fail on the first line, on the buffered tail, or while flushing
// the server's incomplete marker. Report the disk error even in the last case.
func TestRunExportOutReportsPartialWrites(t *testing.T) {
	if runtime.GOOS != "linux" {
		t.Skip("needs /dev/full")
	}
	for name, srv := range map[string]*httptest.Server{
		"first":    exportServeDocs(t, strings.Repeat("x", 8192)),
		"buffered": exportServeDocs(t, "a"),
		"marker":   exportServeMarked(t),
	} {
		t.Run(name, func(t *testing.T) {
			path := filepath.Join(t.TempDir(), "backup.ndjson")
			if err := os.Symlink("/dev/full", path+exportPartialSuffix); err != nil {
				t.Fatal(err)
			}
			var se bytes.Buffer
			ctx := manifest.Context{Server: srv.URL, Dataset: "production"}
			code := runExport(newWriter(io.Discard, &se), globals{}, ctx, []string{"--out", path})
			if code != exitGeneric || !strings.Contains(se.String(), "PARTIAL") || !strings.Contains(se.String(), syscall.ENOSPC.Error()) {
				t.Errorf("exit = %d, stderr = %q, want a partial export and the disk error", code, se.String())
			}
			if name == "marker" && !strings.Contains(se.String(), "the server ended the export early") {
				t.Errorf("stderr = %q, want the server error too", se.String())
			}
		})
	}
}

func TestRunExportMarkerBeforeFirstDocumentIsPartial(t *testing.T) {
	const marker = `{"_barkpark_export":"incomplete","_delivered":0}`
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		fmt.Fprintln(w, marker)
	}))
	defer srv.Close()
	var stdout bytes.Buffer
	code, stderr := exportInto(t, &stdout, srv)
	if code != exitGeneric || stdout.String() != marker+"\n" || !strings.Contains(stderr, "PARTIAL") {
		t.Errorf("exit = %d, stdout = %q, stderr = %q, want the marker and a partial export", code, stdout.String(), stderr)
	}
}
