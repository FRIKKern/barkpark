package cli

import (
	"bytes"
	"os"
	"os/exec"
	"strings"
	"syscall"
	"testing"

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

// `bp export | head`: the reader has gone. That is no fault to explain, so bp
// ends without a word, as it always has.
func TestExportIntoAClosedPipeIsQuiet(t *testing.T) {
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
	if err == nil {
		t.Error("exit = 0, want bp to end with the pipe")
	}
	t.Logf("bp ended with: %v", err)
	if se.Len() != 0 {
		t.Errorf("stderr = %q, want nothing", se.String())
	}
}
