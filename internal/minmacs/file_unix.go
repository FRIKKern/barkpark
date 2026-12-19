//go:build unix && !aix

package minmacs

import (
	"crypto/rand"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"syscall"

	"golang.org/x/sys/unix"
)

const readFlags = unix.O_RDONLY | unix.O_NOFOLLOW | unix.O_NONBLOCK | unix.O_CLOEXEC

func readLocal(path string) ([]byte, error) {
	return readAt(unix.AT_FDCWD, path, false)
}

func readAt(parent int, path string, private bool) ([]byte, error) {
	fd, err := unix.Openat(parent, path, readFlags, 0)
	if err != nil {
		return nil, err
	}
	f := os.NewFile(uintptr(fd), path)
	defer f.Close()
	return readOpened(f, private)
}

func readOpened(f *os.File, private bool) ([]byte, error) {
	info, err := f.Stat()
	if err != nil {
		return nil, err
	}
	st := info.Sys().(*syscall.Stat_t)
	// A pulse may have been atomically replaced since open. Its pinned
	// descriptor still holds a complete sample even with no directory link.
	if !info.Mode().IsRegular() || info.Size() > limit || st.Nlink > 1 ||
		(private && (st.Nlink != 1 || info.Mode().Perm() != 0600 || int(st.Uid) != os.Geteuid())) {
		return nil, ErrEvidence
	}
	data, err := io.ReadAll(io.LimitReader(f, limit+1))
	if err != nil {
		return nil, err
	}
	if int64(len(data)) != info.Size() {
		return nil, ErrEvidence
	}
	return data, nil
}

type directory struct{ *os.File }

func (d directory) fd() int { return int(d.Fd()) }

func (d directory) read(name string) ([]byte, error) {
	return readAt(d.fd(), name, true)
}

// Pin each component before using it as the parent of another operation.
// The common Git directory is only opened and locked, never chmodded.
func openDir(parent int, name string, private bool) (directory, error) {
	if private {
		if err := unix.Mkdirat(parent, name, 0700); err != nil && !errors.Is(err, unix.EEXIST) {
			return directory{}, err
		}
	}
	fd, err := unix.Openat(parent, name, readFlags|unix.O_DIRECTORY, 0)
	if err != nil {
		return directory{}, err
	}
	d := directory{os.NewFile(uintptr(fd), name)}
	if private {
		info, err := d.Stat()
		if err == nil && (int(info.Sys().(*syscall.Stat_t).Uid) != os.Geteuid() || info.Mode().Perm()&0022 != 0) {
			err = ErrEvidence
		}
		if err == nil && info.Mode().Perm() != 0700 {
			err = d.Chmod(0700)
		}
		if err != nil {
			d.Close()
			return directory{}, err
		}
	}
	return d, nil
}

// An actor may keep the repository locked while waiting for Git or a
// journal repair. Let the queue retry later without blocking its worker.
func (d directory) tryLock() error {
	err := unix.Flock(d.fd(), unix.LOCK_EX|unix.LOCK_NB)
	if errors.Is(err, unix.EWOULDBLOCK) {
		return ErrBusy
	}
	return err
}

// Serialize with the MinMacs actor on the shared Git directory, then
// serialize producers on releases even if they disagree on commonId.
// The per-tree .lock is a durable session veto, not this short-lived mutex.
func (w *Worktree) withFiles(fn func(records) error) error {
	repo, err := openDir(unix.AT_FDCWD, w.commonDir, false)
	if err != nil {
		return err
	}
	defer repo.Close()
	if err := repo.tryLock(); err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(w.root), 0700); err != nil {
		return err
	}
	root, err := openDir(unix.AT_FDCWD, w.root, true)
	if err != nil {
		return err
	}
	defer root.Close()
	v2, err := openDir(root.fd(), "v2", true)
	if err != nil {
		return err
	}
	defer v2.Close()
	owners, err := openDir(v2.fd(), "owners", true)
	if err != nil {
		return err
	}
	defer owners.Close()
	releases, err := openDir(v2.fd(), "releases", true)
	if err != nil {
		return err
	}
	defer releases.Close()
	if err := releases.tryLock(); err != nil {
		return err
	}
	return fn(records{owners, releases, w.treeID + ".json", w.treeID + ".lock"})
}

func (d directory) remove(name string) error {
	if _, err := d.read(name); err != nil {
		return err
	}
	if err := unix.Unlinkat(d.fd(), name, 0); err != nil {
		return err
	}
	return d.Sync()
}

func (d directory) write(name string, record any) error {
	data, err := json.Marshal(record)
	if err != nil {
		return err
	}
	if len(data) > limit {
		return ErrEvidence
	}
	tmp := "." + name + "." + rand.Text()
	fd, err := unix.Openat(d.fd(), tmp, unix.O_CREAT|unix.O_EXCL|unix.O_WRONLY|unix.O_NOFOLLOW|unix.O_CLOEXEC, 0600)
	if err != nil {
		return err
	}
	defer unix.Unlinkat(d.fd(), tmp, 0)
	f := os.NewFile(uintptr(fd), tmp)
	if err = f.Chmod(0600); err == nil {
		_, err = f.Write(data)
	}
	if err == nil {
		err = f.Sync()
	}
	closeErr := f.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	if _, err := d.read(name); err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	if err := unix.Renameat(d.fd(), tmp, d.fd(), name); err != nil {
		return err
	}
	return d.Sync()
}
