package minmacs

import (
	"path/filepath"
	"testing"

	"golang.org/x/sys/unix"
)

func TestFailedReopenPreservesReservation(t *testing.T) {
	w, session := fixtureTree(t)
	owner, release := acquireTree(t, w, session)
	checkErr(t, w.Unlock(owner), nil)
	checkErr(t, w.Release(release), nil)
	checkErr(t, w.CheckReservation(), ErrReserved)

	// Allow preflight to read the owner but deny replacement at rename.
	path := filepath.Join(w.root, "v2", "owners", w.TreeID()+".json")
	checkErr(t, unix.Chflags(path, unix.UF_IMMUTABLE), nil)
	t.Cleanup(func() { checkErr(t, unix.Chflags(path, 0), nil) })
	_, err := w.Reopen(session, owner.Generation)
	checkErr(t, err, unix.EPERM)
	checkErr(t, unix.Chflags(path, 0), nil)

	session.Session = "session-2"
	session.PID++
	session.StartTime++
	next, err := w.Acquire(session)
	if err != ErrReserved {
		t.Fatalf("after failed Reopen, Acquire returned generation %d, error %v; want ErrReserved", next.Generation, err)
	}
}

func TestFailedReleaseRemovalRestoresOwner(t *testing.T) {
	w, session := fixtureTree(t)
	owner, release := acquireTree(t, w, session)
	checkErr(t, w.Unlock(owner), nil)
	checkErr(t, w.Release(release), nil)

	// The owner replacement succeeds, but the release cannot be unlinked.
	path := filepath.Join(w.root, "v2", "releases", w.TreeID()+".json")
	checkErr(t, unix.Chflags(path, unix.UF_IMMUTABLE), nil)
	t.Cleanup(func() { checkErr(t, unix.Chflags(path, 0), nil) })
	_, err := w.Reopen(session, owner.Generation)
	checkErr(t, err, unix.EPERM)
	checkErr(t, w.CheckReservation(), ErrReserved)
	got, err := w.ReadOwner()
	checkErr(t, err, nil)
	if got != owner {
		t.Fatalf("failed Reopen changed owner: got %+v, want %+v", got, owner)
	}
}
