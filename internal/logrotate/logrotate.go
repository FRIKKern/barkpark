// Package logrotate is a size-capped log file: when the live file would pass
// its cap it is renamed to <path>.1, older copies shift up to <path>.<keep>,
// and the oldest is deleted. Disk use is at most cap × (keep+1).
//
// It exists because launchd's StandardOutPath has no rotation: launchd holds
// the file open for the life of the job, so renaming it (newsyslog without
// root, or by hand) frees nothing, and the file only ever grows. bp instead
// owns the pipe from the server and writes through a Writer.
package logrotate

import (
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strconv"
	"sync"
	"time"
)

// Defaults for bp's local server log: 20 MB live + 5 old files = 120 MB at most.
const (
	DefaultMaxBytes int64 = 20 << 20
	DefaultKeep           = 5
)

// Writer appends to path, rotating before a write that would pass maxBytes.
// It is safe for concurrent use.
//
// Write never fails. A Writer sits on the server's stdout pipe: an error from
// Write makes os/exec stop reading, and the server's next write dies of
// SIGPIPE. So when the disk is full, the folder is read-only, or a rename
// fails, the bytes are dropped, counted, and noted once on stderr; the next
// write at least retryEvery later tries to reopen or rotate again, and
// logging resumes by itself once the disk recovers.
type Writer struct {
	path     string
	maxBytes int64
	keep     int

	mu       sync.Mutex
	f        *os.File
	size     int64
	closed   bool
	failing  bool      // the last open, rotate or write failed
	retryAt  time.Time // while failing, writes before this are dropped untried
	dropped  int64     // bytes dropped since the last note
	noted    bool      // this failure has been noted on notices
	lastNote time.Time

	now     func() time.Time
	notices io.Writer
}

// retryEvery spaces out reopen/rotate attempts while the log cannot be
// written, so a full disk does not cost a syscall storm per write.
const retryEvery = time.Second

// noteEvery is the least time between two "dropping output" notes.
const noteEvery = time.Minute

// errBackoff marks a write dropped untried, inside the retry wait.
var errBackoff = errors.New("logrotate: waiting to retry")

// Open opens (or creates) path for append, owner-only (dir 0700, file 0600).
// A file already at or past the cap is rotated first, so a restart never
// resumes an over-size file. Open itself does fail: at start there is no
// pipe to break, and the caller should say the log cannot be written.
func Open(path string, maxBytes int64, keep int) (*Writer, error) {
	if maxBytes <= 0 {
		return nil, fmt.Errorf("logrotate: max bytes must be > 0, got %d", maxBytes)
	}
	if keep < 0 {
		return nil, fmt.Errorf("logrotate: keep must be >= 0, got %d", keep)
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return nil, err
	}
	if err := RotateIfOver(path, maxBytes, keep); err != nil {
		return nil, err
	}
	w := &Writer{path: path, maxBytes: maxBytes, keep: keep, now: time.Now, notices: os.Stderr}
	if err := w.open(); err != nil {
		return nil, err
	}
	return w, nil
}

func (w *Writer) open() error {
	f, err := os.OpenFile(w.path, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		return err
	}
	if err := f.Chmod(0o600); err != nil {
		f.Close()
		return err
	}
	fi, err := f.Stat()
	if err != nil {
		f.Close()
		return err
	}
	w.f, w.size = f, fi.Size()
	return nil
}

// Write appends p and always reports len(p), nil (see Writer). A write that
// does not fit in what is left of the cap goes to a fresh file; a write
// larger than the cap is cut into cap-sized pieces. No file ever passes
// maxBytes. Writes are pipe reads, not lines, so a line that straddles two
// reads can be split across two files.
func (w *Writer) Write(p []byte) (int, error) {
	w.mu.Lock()
	defer w.mu.Unlock()
	total := len(p)
	for len(p) > 0 {
		if err := w.readyLocked(len(p)); err != nil {
			w.dropLocked(err, len(p))
			return total, nil
		}
		chunk := p
		if room := w.maxBytes - w.size; int64(len(chunk)) > room {
			chunk = chunk[:room]
		}
		n, err := w.f.Write(chunk)
		w.size += int64(n)
		p = p[n:]
		if err != nil {
			w.closeLiveLocked()
			w.dropLocked(err, len(p))
			return total, nil
		}
	}
	return total, nil
}

// readyLocked leaves w.f open with room for at least the first byte of an
// n-byte write, reopening or rotating as needed. While failing it tries at
// most once per retryEvery.
func (w *Writer) readyLocked(n int) error {
	if w.closed {
		return fs.ErrClosed
	}
	if w.failing && w.now().Before(w.retryAt) {
		return errBackoff
	}
	if w.f == nil {
		if err := w.open(); err != nil {
			return err
		}
	}
	if w.size > 0 && w.size+int64(n) > w.maxBytes {
		if err := w.rotateLocked(); err != nil {
			return err
		}
	}
	if w.failing {
		w.failing = false
		if w.noted {
			fmt.Fprintf(w.notices, "%s logrotate: %s is writable again; %d bytes were dropped\n", stamp(w.now()), w.path, w.dropped)
			w.dropped, w.noted = 0, false
		}
	}
	return nil
}

// dropLocked counts n dropped bytes. A real failure (not the retry wait or a
// closed writer) starts a new retry wait and is noted at most once per
// noteEvery.
func (w *Writer) dropLocked(err error, n int) {
	w.dropped += int64(n)
	if w.closed || errors.Is(err, errBackoff) {
		return
	}
	now := w.now()
	w.failing = true
	w.retryAt = now.Add(retryEvery)
	if !w.noted && (w.lastNote.IsZero() || now.Sub(w.lastNote) >= noteEvery) {
		fmt.Fprintf(w.notices, "%s logrotate: cannot write %s: %v; dropping server output until it can (retrying every %s)\n",
			stamp(now), w.path, err, retryEvery)
		w.noted, w.lastNote = true, now
	}
}

func (w *Writer) closeLiveLocked() {
	if w.f != nil {
		_ = w.f.Close()
		w.f = nil
	}
}

func stamp(t time.Time) string { return t.UTC().Format(time.RFC3339) }

// Rotate forces a rotation now.
func (w *Writer) Rotate() error {
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.closed {
		return fs.ErrClosed
	}
	return w.rotateLocked()
}

// rotateLocked shifts the files and reopens the live path. When the shift
// fails (a rename refused, a read-only folder) the live file is still
// reopened, so the Writer is never left without one it could use; the error
// tells Write to drop rather than push the full file past its cap.
func (w *Writer) rotateLocked() error {
	w.closeLiveLocked()
	serr := shift(w.path, w.keep)
	if oerr := w.open(); oerr != nil {
		return errors.Join(serr, oerr)
	}
	return serr
}

// Close closes the live file.
func (w *Writer) Close() error {
	w.mu.Lock()
	defer w.mu.Unlock()
	w.closed = true
	if w.f == nil {
		return nil
	}
	err := w.f.Close()
	w.f = nil
	return err
}

// RotateIfOver rotates path when it exists and is at or past maxBytes. It is
// for a log some other process writes (bp setup --local's detached server):
// calling it before each start keeps the old files bounded.
func RotateIfOver(path string, maxBytes int64, keep int) error {
	fi, err := os.Stat(path)
	if errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	if fi.Size() < maxBytes {
		return nil
	}
	return shift(path, keep)
}

// shift drops <path>.<keep>, moves <path>.i to <path>.i+1, and moves path to
// <path>.1. With keep == 0 the live file is simply removed.
func shift(path string, keep int) error {
	if keep == 0 {
		return removeIfExists(path)
	}
	if err := removeIfExists(numbered(path, keep)); err != nil {
		return err
	}
	for i := keep - 1; i >= 1; i-- {
		if err := renameIfExists(numbered(path, i), numbered(path, i+1)); err != nil {
			return err
		}
	}
	return renameIfExists(path, numbered(path, 1))
}

// rename is os.Rename; tests swap it to make a rotation fail.
var rename = os.Rename

func numbered(path string, i int) string { return path + "." + strconv.Itoa(i) }

func removeIfExists(p string) error {
	if err := os.Remove(p); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	return nil
}

func renameIfExists(from, to string) error {
	if err := rename(from, to); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	return nil
}
