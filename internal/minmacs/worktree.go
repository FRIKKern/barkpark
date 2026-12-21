package minmacs

import (
	"bytes"
	"encoding/json"
	"errors"
	"math"
	"os"
	"path/filepath"
	"time"
)

var (
	// ErrBusy means a directory lock was contended. Retry the operation later.
	ErrBusy     = errors.New("MinMacs repository or release directory is busy")
	ErrLocked   = errors.New("an active worktree lock vetoes release or reuse")
	ErrReserved = errors.New("worktree reserved by an unexpired release")
	ErrExpired  = errors.New("worktree release expired")
)

// Worktree binds all operations to one enrolled host, checkout and shared
// Git directory. The host and decimal GitHub database ID come from the
// caller's trusted configuration, never from a release being verified.
type Worktree struct {
	root, commonDir                string
	host, treeID, commonID, repoID string
	now                            func() time.Time
}

func NewWorktree(host, checkout, commonDir, repoID string) (*Worktree, error) {
	if !id.MatchString(host) || !repoNumber.MatchString(repoID) ||
		!filepath.IsAbs(checkout) || !filepath.IsAbs(commonDir) {
		return nil, ErrEvidence
	}
	root := os.Getenv("MINMACS_HOME")
	if root == "" {
		home, err := os.UserHomeDir()
		if err != nil {
			return nil, err
		}
		root = filepath.Join(home, "Library", "Application Support", "MinMacs")
	}
	root = filepath.Clean(root)
	if !filepath.IsAbs(root) || root == "/" {
		return nil, ErrEvidence
	}
	return &Worktree{
		root: root, commonDir: cleanPath(commonDir), host: host, repoID: repoID,
		treeID: pathDigest(checkout)[:32], commonID: pathDigest(commonDir), now: time.Now,
	}, nil
}

func (w *Worktree) TreeID() string { return w.treeID }

type records struct {
	owners, releases directory
	json, lock       string
}

func (w *Worktree) owner(f records) (Owner, error) {
	data, err := f.owners.read(f.json)
	if err != nil {
		return Owner{}, err
	}
	var o Owner
	if decodeRecord(data, &o, "repoId", "commonId", "repository", "session", "generation",
		"pid", "startTime", "targetBranch", "targetOid", "confirmedAt", "pr") != nil || !w.validOwner(o) {
		return Owner{}, ErrEvidence
	}
	return o, nil
}

func (w *Worktree) releaseRecord(f records) (ReleaseRecord, error) {
	data, err := f.releases.read(f.json)
	if err != nil {
		return ReleaseRecord{}, err
	}
	var r ReleaseRecord
	if decodeRecord(data, &r, "host", "treeId", "repoId", "head", "session", "generation", "expiresAt") != nil ||
		!w.validRelease(r) {
		return ReleaseRecord{}, ErrEvidence
	}
	return r, nil
}

func (w *Worktree) release(f records, o Owner) (ReleaseRecord, error) {
	r, err := w.releaseRecord(f)
	if err == nil && !r.matches(o) {
		return ReleaseRecord{}, ErrEvidence
	}
	return r, err
}

func (f records) unlocked() error {
	_, err := f.releases.read(f.lock)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	return ErrLocked
}

func (w *Worktree) expired(r ReleaseRecord) bool {
	now := w.now().Unix()
	return now < 0 || r.ExpiresAt <= uint64(now)
}

// available checks the reservation inside the same critical section used
// to acquire it. Only acquisition can retire an interrupted reopen.
func (w *Worktree) available(f records, reopen uint64) (Owner, *ReleaseRecord, error) {
	if err := f.unlocked(); err != nil {
		return Owner{}, nil, err
	}
	old, err := w.owner(f)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return Owner{}, nil, err
	}
	if reopen != 0 && reopen != old.Generation {
		return Owner{}, nil, ErrEvidence
	}
	r, err := w.releaseRecord(f)
	if errors.Is(err, os.ErrNotExist) {
		return old, nil, nil
	}
	if err != nil {
		return Owner{}, nil, err
	}
	// A crash after replacing the owner can leave the previous session's
	// release. Even an explicit reopen must respect it until expiry.
	interrupted := !r.matches(old)
	if interrupted && (old.Generation == 0 || r.Generation != old.Generation-1) {
		return Owner{}, nil, ErrEvidence
	}
	if (interrupted || reopen == 0) && !w.expired(r) {
		return Owner{}, nil, ErrReserved
	}
	return old, &r, nil
}

// CheckReservation returns nil if the queue can attempt Acquire. Only
// Acquire claims the tree, so callers must still handle contention there.
func (w *Worktree) CheckReservation() error {
	return w.withFiles(func(f records) error {
		_, _, err := w.available(f, 0)
		return err
	})
}

// Acquire assigns RepoID, CommonID and Generation. Supply the session's
// PID and kernel start time (ProcessStart on macOS). Defer Unlock with the
// returned owner on every exit path.
func (w *Worktree) Acquire(session Owner) (Owner, error) {
	return w.acquire(session, 0)
}

// Reopen explicitly supersedes the observed generation, even during a
// reservation. It can never override a session lock.
func (w *Worktree) Reopen(session Owner, generation uint64) (Owner, error) {
	if generation == 0 {
		return Owner{}, ErrEvidence
	}
	return w.acquire(session, generation)
}

func (w *Worktree) acquire(o Owner, reopen uint64) (Owner, error) {
	err := w.withFiles(func(f records) error {
		old, release, err := w.available(f, reopen)
		if err != nil {
			return err
		}
		o.RepoID, o.CommonID, o.Generation = w.repoID, w.commonID, old.Generation+1
		if !w.validOwner(o) {
			return ErrEvidence
		}
		// Retire the expired predecessor first so another crash cannot
		// leave a release two generations behind the owner.
		if release != nil && !release.matches(old) {
			if err := f.releases.remove(f.json); err != nil {
				return err
			}
			release = nil
		}
		return f.publish(o, release != nil)
	})
	if err != nil {
		return Owner{}, err
	}
	return o, nil
}

// Keep the reservation until the replacement owner is durable. Both
// directory locks exclude other producers while we publish or roll back.
func (f records) publish(o Owner, released bool) error {
	var owner, release json.RawMessage
	if released {
		var err error
		if owner, err = f.owners.read(f.json); err != nil {
			return err
		}
		if release, err = f.releases.read(f.json); err != nil {
			return err
		}
	}

	lock := sessionLock{o.PID, o.StartTime}
	err := f.releases.write(f.lock, lock)
	if err == nil {
		err = f.owners.write(f.json, o)
		if err == nil && released {
			err = f.releases.remove(f.json)
		}
		if err != nil && released {
			// Directory sync can fail after rename or unlink. Keep the
			// veto if we cannot restore the previous pair.
			if rollback := f.restore(owner, release); rollback != nil {
				return errors.Join(err, rollback)
			}
		}
	}
	if err != nil {
		// Even the lock write can fail after rename, during directory sync.
		if cleanup := f.removeLock(lock); cleanup != nil && !errors.Is(cleanup, os.ErrNotExist) {
			return errors.Join(err, cleanup)
		}
	}
	return err
}

func (f records) restore(owner, release json.RawMessage) error {
	if _, err := f.releases.read(f.json); errors.Is(err, os.ErrNotExist) {
		if err := f.releases.write(f.json, release); err != nil {
			return err
		}
	} else if err != nil {
		return err
	}
	// A failed rename may have left an immutable owner in place.
	current, err := f.owners.read(f.json)
	if err != nil || bytes.Equal(current, owner) {
		return err
	}
	return f.owners.write(f.json, owner)
}

func (f records) removeLock(want sessionLock) error {
	data, err := f.releases.read(f.lock)
	if err != nil {
		return err
	}
	var lock sessionLock
	if decodeRecord(data, &lock, "pid", "startTime") != nil || lock != want ||
		lock.PID <= 1 || lock.PID > math.MaxInt32 || lock.StartTime == 0 {
		return ErrEvidence
	}
	return f.releases.remove(f.lock)
}

// Unlock retains the owner evidence. If acquisition stopped before publishing
// the owner, the matching PID and kernel start time can recover the lock.
func (w *Worktree) Unlock(session Owner) error {
	return w.withFiles(func(f records) error {
		o, err := w.owner(f)
		if err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
		// A process can reopen the same tree. Never let an exit callback
		// for its previous generation remove the current session's lock.
		if o.PID == session.PID && o.StartTime == session.StartTime && o != session {
			return ErrEvidence
		}
		return f.removeLock(sessionLock{session.PID, session.StartTime})
	})
}

// Release reserves the tree until expiry or explicit reconciliation.
func (w *Worktree) Release(r ReleaseRecord) error {
	return w.withFiles(func(f records) error {
		if err := f.unlocked(); err != nil {
			return err
		}
		o, err := w.owner(f)
		if err != nil {
			return err
		}
		if !w.validRelease(r) || !r.matches(o) {
			return ErrEvidence
		}
		if w.expired(r) {
			return ErrExpired
		}
		current, err := w.release(f, o)
		if err == nil && !w.expired(current) {
			if current == r {
				return nil
			}
			return ErrReserved
		}
		if err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
		return f.releases.write(f.json, r)
	})
}

// Reconcile drops only the exact reservation observed by the queue.
func (w *Worktree) Reconcile(observed ReleaseRecord) error {
	return w.withFiles(func(f records) error {
		if err := f.unlocked(); err != nil {
			return err
		}
		o, err := w.owner(f)
		if err != nil {
			return err
		}
		r, err := w.release(f, o)
		if err != nil {
			return err
		}
		if r != observed {
			return ErrEvidence
		}
		return f.releases.remove(f.json)
	})
}

func (w *Worktree) ReadOwner() (o Owner, err error) {
	err = w.withFiles(func(f records) error {
		o, err = w.owner(f)
		return err
	})
	return
}

// ReadRelease includes expired or vetoed evidence for diagnostics.
func (w *Worktree) ReadRelease() (ReleaseRecord, error) {
	return w.readRelease("", false)
}

// VerifyRelease checks current HEAD, identity, generation, lock and expiry.
// The MinMacs probe separately checks process exit and merge proof.
func (w *Worktree) VerifyRelease(head string) (ReleaseRecord, error) {
	return w.readRelease(head, true)
}

func (w *Worktree) readRelease(head string, verify bool) (ReleaseRecord, error) {
	var r ReleaseRecord
	err := w.withFiles(func(f records) error {
		if verify {
			if err := f.unlocked(); err != nil {
				return err
			}
		}
		o, err := w.owner(f)
		if err != nil {
			return err
		}
		r, err = w.release(f, o)
		if err != nil || !verify {
			return err
		}
		if r.Head != head {
			return ErrEvidence
		}
		if w.expired(r) {
			return ErrExpired
		}
		return nil
	})
	if err != nil {
		return ReleaseRecord{}, err
	}
	return r, nil
}
