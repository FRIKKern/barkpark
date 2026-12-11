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
	"io/fs"
	"os"
	"path/filepath"
	"strconv"
	"sync"
)

// Defaults for bp's local server log: 20 MB live + 5 old files = 120 MB at most.
const (
	DefaultMaxBytes int64 = 20 << 20
	DefaultKeep           = 5
)

// Writer appends to path, rotating before a write that would pass maxBytes.
// It is safe for concurrent use (a child's stdout and stderr share one).
type Writer struct {
	path     string
	maxBytes int64
	keep     int

	mu   sync.Mutex
	f    *os.File
	size int64
}

// Open opens (or creates) path for append, owner-only (dir 0700, file 0600).
// A file already at or past the cap is rotated first, so a restart never
// resumes an over-size file.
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
	w := &Writer{path: path, maxBytes: maxBytes, keep: keep}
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

// Write appends p. A write that does not fit in what is left of the cap goes
// to a fresh file, so lines stay whole; only a single write larger than the
// cap is split across files. No file ever passes maxBytes.
func (w *Writer) Write(p []byte) (int, error) {
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.f == nil {
		return 0, fs.ErrClosed
	}
	written := 0
	for len(p) > 0 {
		if w.size > 0 && w.size+int64(len(p)) > w.maxBytes {
			if err := w.rotateLocked(); err != nil {
				return written, err
			}
		}
		chunk := p
		if int64(len(chunk)) > w.maxBytes-w.size {
			chunk = chunk[:w.maxBytes-w.size]
		}
		n, err := w.f.Write(chunk)
		written += n
		w.size += int64(n)
		if err != nil {
			return written, err
		}
		p = p[n:]
	}
	return written, nil
}

// Rotate forces a rotation now.
func (w *Writer) Rotate() error {
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.f == nil {
		return fs.ErrClosed
	}
	return w.rotateLocked()
}

func (w *Writer) rotateLocked() error {
	if err := w.f.Close(); err != nil {
		return err
	}
	w.f = nil
	if err := shift(w.path, w.keep); err != nil {
		return err
	}
	return w.open()
}

// Close closes the live file.
func (w *Writer) Close() error {
	w.mu.Lock()
	defer w.mu.Unlock()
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

func numbered(path string, i int) string { return path + "." + strconv.Itoa(i) }

func removeIfExists(p string) error {
	if err := os.Remove(p); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	return nil
}

func renameIfExists(from, to string) error {
	if err := os.Rename(from, to); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	return nil
}
