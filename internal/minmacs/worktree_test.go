//go:build unix && !aix

package minmacs

import (
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"golang.org/x/sys/unix"
)

const fixtureNow = 1797281900

func fixtureTree(t *testing.T) (*Worktree, Owner) {
	t.Helper()
	t.Setenv("MINMACS_HOME", filepath.Join(t.TempDir(), "support"))
	w, err := NewWorktree("host_studio_01", "/Users/fixture/pilot-worktrees/topic", t.TempDir(), "1234")
	if err != nil {
		t.Fatal(err)
	}
	w.now = func() time.Time { return time.Unix(fixtureNow, 0) }
	return w, Owner{Repository: "fixture/repo", Session: "session-1", PID: 12345,
		StartTime: 1797281900000000, TargetBranch: "main", PR: 42}
}

func acquireTree(t *testing.T, w *Worktree, o Owner) (Owner, ReleaseRecord) {
	t.Helper()
	o, err := w.Acquire(o)
	if err != nil {
		t.Fatal(err)
	}
	return o, ReleaseRecord{Host: w.host, TreeID: w.TreeID(), RepoID: o.RepoID,
		Head: strings.Repeat("ab", 20), Session: o.Session, Generation: o.Generation, ExpiresAt: fixtureNow + 1}
}

func checkErr(t *testing.T, got, want error) {
	t.Helper()
	if !errors.Is(got, want) {
		t.Fatalf("got %v, want %v", got, want)
	}
}

func readBytes(t *testing.T, name string) string {
	t.Helper()
	data, err := os.ReadFile(name)
	if err != nil {
		t.Fatal(err)
	}
	return string(data)
}

func TestWorktreeIdentity(t *testing.T) {
	t.Setenv("MINMACS_HOME", "")
	t.Setenv("HOME", t.TempDir())
	w, err := NewWorktree("aa", "/Users/fixture/pilot-worktrees/./topic/\n", "/Users/fixture/repo/.git/\n", "12")
	checkErr(t, err, nil)
	if w.root != filepath.Join(os.Getenv("HOME"), "Library", "Application Support", "MinMacs") ||
		w.TreeID() != "5207eef3b47b19fef970045b1f6b8967" ||
		w.commonID != "b341502a9d1a5ff0c6a31cc86f0d8fe0146978cd7376741a02f0a284c31bb7e2" {
		t.Fatalf("wrong root or digest: %+v", w)
	}
	for _, bad := range []string{"a", "A1", "a.b", strings.Repeat("a", 33)} {
		_, err := NewWorktree(bad, "/tree", "/common", "12")
		checkErr(t, err, ErrEvidence)
	}
	for _, bad := range []string{"1", "q2", "12_", strings.Repeat("1", 33)} {
		_, err := NewWorktree("aa", "/tree", "/common", bad)
		checkErr(t, err, ErrEvidence)
	}
	for _, root := range []string{"relative", "/"} {
		t.Setenv("MINMACS_HOME", root)
		_, err := NewWorktree("aa", "/tree", "/common", "12")
		checkErr(t, err, ErrEvidence)
	}
	t.Setenv("MINMACS_HOME", "")
	_, err = NewWorktree("aa", "relative", "/common", "12")
	checkErr(t, err, ErrEvidence)
	_, err = NewWorktree("aa", "/tree", "relative", "12")
	checkErr(t, err, ErrEvidence)
}

func TestWorktreeContract(t *testing.T) {
	w, session := fixtureTree(t)
	checkErr(t, w.CheckReservation(), nil)
	o, r := acquireTree(t, w, session)
	v2 := filepath.Join(os.Getenv("MINMACS_HOME"), "v2")
	owners, releases := filepath.Join(v2, "owners"), filepath.Join(v2, "releases")
	owner := filepath.Join(owners, w.TreeID()+".json")
	lock := filepath.Join(releases, w.TreeID()+".lock")
	release := filepath.Join(releases, w.TreeID()+".json")
	want := fmt.Sprintf(`{"repoId":"1234","commonId":"%s","repository":"fixture/repo","session":"session-1","generation":1,"pid":12345,"startTime":1797281900000000,"targetBranch":"main","targetOid":"","confirmedAt":0,"pr":42}`, w.commonID)
	if got := readBytes(t, owner); got != want {
		t.Fatal(got)
	}
	if got := readBytes(t, lock); got != `{"pid":12345,"startTime":1797281900000000}` {
		t.Fatal(got)
	}
	mode := func(path string, want os.FileMode) {
		t.Helper()
		info, err := os.Lstat(path)
		checkErr(t, err, nil)
		if info.Mode().Perm() != want {
			t.Fatalf("%s mode %o", path, info.Mode().Perm())
		}
	}
	for _, dir := range []string{w.root, v2, owners, releases} {
		mode(dir, 0700)
	}
	mode(owner, 0600)
	mode(lock, 0600)
	checkErr(t, w.Release(r), ErrLocked)
	checkErr(t, w.CheckReservation(), ErrLocked)
	_, err := w.Reopen(session, o.Generation)
	checkErr(t, err, ErrLocked)
	checkErr(t, w.Unlock(o), nil)
	if _, err := os.Lstat(lock); !os.IsNotExist(err) {
		t.Fatal("lock retained", err)
	}
	if got := readBytes(t, owner); got != want {
		t.Fatal("unlock changed evidence", got)
	}
	checkErr(t, w.Release(r), nil)
	mode(release, 0600)
	if got := readBytes(t, release); got != `{"host":"host_studio_01","treeId":"5207eef3b47b19fef970045b1f6b8967","repoId":"1234","head":"abababababababababababababababababababab","session":"session-1","generation":1,"expiresAt":1797281901}` {
		t.Fatal(got)
	}
	got, err := w.VerifyRelease(r.Head)
	checkErr(t, err, nil)
	if got != r {
		t.Fatal(got)
	}
	checkErr(t, os.WriteFile(lock, []byte("{}"), 0600), nil)
	_, err = w.VerifyRelease(r.Head)
	checkErr(t, err, ErrLocked)
	checkErr(t, w.Release(r), ErrLocked)
	checkErr(t, w.Reconcile(r), ErrLocked)
}

func TestReservationLifecycle(t *testing.T) {
	w, session := fixtureTree(t)
	o, r := acquireTree(t, w, session)
	checkErr(t, w.Unlock(o), nil)
	checkErr(t, w.Release(r), nil)
	checkErr(t, w.CheckReservation(), ErrReserved)
	_, err := w.Acquire(session)
	checkErr(t, err, ErrReserved)
	_, err = w.Reopen(session, 2)
	checkErr(t, err, ErrEvidence)
	_, err = w.VerifyRelease(strings.Repeat("0", 40))
	checkErr(t, err, ErrEvidence)
	wrong := *w
	wrong.host = "host_air"
	_, err = wrong.VerifyRelease(r.Head)
	checkErr(t, err, ErrEvidence)
	checkErr(t, wrong.CheckReservation(), ErrEvidence)
	session.PID++
	session.StartTime++
	next, err := w.Reopen(session, 1)
	checkErr(t, err, nil)
	lock := filepath.Join(w.root, "v2", "releases", w.treeID+".lock")
	if got := readBytes(t, lock); got != `{"pid":12346,"startTime":1797281900000001}` {
		t.Fatal("reopened lock", got)
	}
	if next.Generation != 2 {
		t.Fatal(next)
	}
	_, err = w.ReadRelease()
	checkErr(t, err, os.ErrNotExist)
	checkErr(t, w.Unlock(o), ErrEvidence)
	checkErr(t, w.CheckReservation(), ErrLocked)
	checkErr(t, w.Unlock(next), nil)
	checkErr(t, w.Release(r), ErrEvidence)
	newRelease := r
	newRelease.Generation = 2
	newRelease.Head = strings.Repeat("0", 64)
	checkErr(t, w.Release(newRelease), nil)
	checkErr(t, w.Reconcile(r), ErrEvidence)
	checkErr(t, w.CheckReservation(), ErrReserved)
	checkErr(t, w.Reconcile(newRelease), nil)
	checkErr(t, w.CheckReservation(), nil)
}

func TestReleaseExpiry(t *testing.T) {
	w, session := fixtureTree(t)
	o, r := acquireTree(t, w, session)
	checkErr(t, w.Unlock(o), nil)
	checkErr(t, w.Release(r), nil)
	w.now = func() time.Time { return time.Unix(int64(r.ExpiresAt), 0) }
	_, err := w.VerifyRelease(r.Head)
	checkErr(t, err, ErrExpired)
	checkErr(t, w.Release(r), ErrExpired)
	checkErr(t, w.CheckReservation(), nil)
	next, _ := acquireTree(t, w, session)
	if next.Generation != 2 {
		t.Fatal(next)
	}
	_, err = w.ReadRelease()
	checkErr(t, err, os.ErrNotExist)
}

func TestRejectInvalidEvidence(t *testing.T) {
	w, session := fixtureTree(t)
	for _, change := range []func(*Owner){
		func(o *Owner) { o.PID = 1 }, func(o *Owner) { o.StartTime = 0 },
		func(o *Owner) { o.Repository = "a/" + strings.Repeat("b", 126) },
		func(o *Owner) { o.TargetBranch = strings.Repeat("b", 128) },
		func(o *Owner) { o.Repository = "invalid" }, func(o *Owner) { o.TargetBranch = "" },
		func(o *Owner) { o.TargetOID = "abcd" }, func(o *Owner) { o.Session = "Bad" },
		func(o *Owner) { o.Session = "x" }, func(o *Owner) { o.Session = strings.Repeat("x", 33) },
	} {
		bad := session
		change(&bad)
		_, err := w.Acquire(bad)
		checkErr(t, err, ErrEvidence)
	}
	o, r := acquireTree(t, w, session)
	checkErr(t, w.Unlock(o), nil)
	for _, change := range []func(*ReleaseRecord){
		func(r *ReleaseRecord) { r.Host = "wrong" }, func(r *ReleaseRecord) { r.TreeID = "other" },
		func(r *ReleaseRecord) { r.RepoID = "5678" }, func(r *ReleaseRecord) { r.Session = "other" },
		func(r *ReleaseRecord) { r.Generation = 0 }, func(r *ReleaseRecord) { r.Generation++ },
		func(r *ReleaseRecord) { r.Head = strings.Repeat("a", 41) }, func(r *ReleaseRecord) { r.Head = strings.Repeat("A", 40) },
		func(r *ReleaseRecord) { r.Head = strings.Repeat("g", 64) }, func(r *ReleaseRecord) { r.ExpiresAt = 0 },
	} {
		bad := r
		change(&bad)
		if err := w.Release(bad); err == nil {
			t.Fatal(bad)
		}
	}
	checkErr(t, w.Release(r), nil)
	for _, dir := range []string{"owners", "releases"} {
		file := filepath.Join(w.root, "v2", dir, w.treeID+".json")
		raw := readBytes(t, file)
		for _, bad := range []string{
			raw + "{}", `{"extra":0,` + raw[1:], `{"session":"session-1",` + raw[1:],
			strings.Replace(raw, `"session"`, `"Session"`, 1),
			strings.Replace(raw, `"generation":1`, `"generation":null`, 1),
			strings.Replace(raw, `"generation":1,`, "", 1),
			strings.Replace(raw, `"generation":1`, `"generation":1.0`, 1),
		} {
			checkErr(t, os.WriteFile(file, []byte(bad), 0600), nil)
			_, err := w.VerifyRelease(r.Head)
			checkErr(t, err, ErrEvidence)
			checkErr(t, w.CheckReservation(), ErrEvidence)
		}
		checkErr(t, os.WriteFile(file, []byte(raw), 0600), nil)
	}
}

func TestConcurrentAcquire(t *testing.T) {
	w, session := fixtureTree(t)
	results := make(chan error, 8)
	for range cap(results) {
		go func() {
			_, err := w.Acquire(session)
			results <- err
		}()
	}
	wins := 0
	for range cap(results) {
		if err := <-results; err == nil {
			wins++
		} else if !errors.Is(err, ErrBusy) {
			checkErr(t, err, ErrLocked)
		}
	}
	if wins != 1 {
		t.Fatalf("%d winners", wins)
	}
}

func TestAtomicOwnerReplacement(t *testing.T) {
	w, session := fixtureTree(t)
	o, _ := acquireTree(t, w, session)
	dir := filepath.Join(w.root, "v2", "owners")
	name := filepath.Join(dir, w.treeID+".json")
	old, err := os.Open(name)
	checkErr(t, err, nil)
	defer old.Close()
	checkErr(t, w.Unlock(o), nil)
	next, _ := acquireTree(t, w, session)
	var before Owner
	checkErr(t, json.NewDecoder(old).Decode(&before), nil)
	after, err := w.ReadOwner()
	checkErr(t, err, nil)
	if before != o || after != next || before.Generation == after.Generation {
		t.Fatalf("old or new owner changed: %+v %+v", before, after)
	}
	files, err := os.ReadDir(dir)
	checkErr(t, err, nil)
	if len(files) != 1 {
		t.Fatal("temporary file retained", files)
	}
}

func TestRejectLinkedDirectories(t *testing.T) {
	for _, part := range []string{".", "v2", "v2/owners", "v2/releases"} {
		t.Run(part, func(t *testing.T) {
			w, session := fixtureTree(t)
			link := filepath.Join(w.root, part)
			checkErr(t, os.MkdirAll(filepath.Dir(link), 0700), nil)
			outside := t.TempDir()
			checkErr(t, os.Symlink(outside, link), nil)
			if _, err := w.Acquire(session); err == nil {
				t.Fatal("followed directory link")
			}
			files, err := os.ReadDir(outside)
			checkErr(t, err, nil)
			if len(files) != 0 {
				t.Fatal("wrote through link", files)
			}
		})
	}
}

func TestRejectLinkedFiles(t *testing.T) {
	for _, kind := range []string{"owner", "release", "lock"} {
		for _, link := range []struct {
			name string
			make func(string, string) error
		}{{"symlink", os.Symlink}, {"hardlink", os.Link}} {
			t.Run(kind+"/"+link.name, func(t *testing.T) {
				w, session := fixtureTree(t)
				o, r := acquireTree(t, w, session)
				dir, ext := "releases", ".json"
				if kind == "lock" {
					ext = ".lock"
				} else {
					checkErr(t, w.Unlock(o), nil)
					checkErr(t, w.Release(r), nil)
					if kind == "owner" {
						dir = "owners"
					}
				}
				path := filepath.Join(w.root, "v2", dir, w.treeID+ext)
				outside := filepath.Join(t.TempDir(), "evidence")
				before := readBytes(t, path)
				checkErr(t, os.Rename(path, outside), nil)
				checkErr(t, link.make(outside, path), nil)
				if _, err := w.VerifyRelease(r.Head); err == nil {
					t.Fatal("verified linked evidence")
				}
				if _, err := w.Reopen(session, 1); err == nil {
					t.Fatal("reopened linked evidence")
				}
				if w.Release(r) == nil || w.CheckReservation() == nil {
					t.Fatal("accepted linked evidence")
				}
				if kind == "lock" && w.Unlock(o) == nil {
					t.Fatal("removed linked lock")
				}
				if readBytes(t, outside) != before || readBytes(t, path) != before {
					t.Fatal("changed linked evidence")
				}
			})
		}
	}
}

func TestGenerationOverflowPreservesReservation(t *testing.T) {
	w, session := fixtureTree(t)
	o, r := acquireTree(t, w, session)
	checkErr(t, w.Unlock(o), nil)
	o.Generation = ^uint64(0)
	r.Generation = o.Generation
	data, err := json.Marshal(o)
	checkErr(t, err, nil)
	checkErr(t, os.WriteFile(filepath.Join(w.root, "v2", "owners", r.TreeID+".json"), data, 0600), nil)
	checkErr(t, w.Release(r), nil)
	_, err = w.Reopen(session, o.Generation)
	checkErr(t, err, ErrEvidence)
	checkErr(t, w.CheckReservation(), ErrReserved)
	got, err := w.VerifyRelease(r.Head)
	checkErr(t, err, nil)
	if got != r {
		t.Fatal("changed reservation", got)
	}
}

func TestReleaseCannotReplaceLiveReservation(t *testing.T) {
	w, session := fixtureTree(t)
	o, r := acquireTree(t, w, session)
	checkErr(t, w.Unlock(o), nil)
	checkErr(t, w.Release(r), nil)
	checkErr(t, w.Release(r), nil)
	changed := r
	changed.ExpiresAt++
	checkErr(t, w.Release(changed), ErrReserved)
	got, err := w.ReadRelease()
	checkErr(t, err, nil)
	if got != r {
		t.Fatal("changed reservation", got)
	}
}

func TestOwnerBounds(t *testing.T) {
	w, session := fixtureTree(t)
	if math.MaxInt > math.MaxInt32 {
		session.PID = math.MaxInt32
		session.PID++
		_, err := w.Acquire(session)
		checkErr(t, err, ErrEvidence)
	}
	session.PID = math.MaxInt32
	session.Repository = "a/" + strings.Repeat("b", 125)
	session.TargetBranch = strings.Repeat("b", 127)
	session.TargetOID = strings.Repeat("af", 32)
	o, _ := acquireTree(t, w, session)
	got, err := w.ReadOwner()
	checkErr(t, err, nil)
	if got != o || got.TargetOID != session.TargetOID {
		t.Fatal(got)
	}
}

func TestInsecureEvidenceModes(t *testing.T) {
	w, session := fixtureTree(t)
	o, r := acquireTree(t, w, session)
	checkErr(t, w.Unlock(o), nil)
	checkErr(t, w.Release(r), nil)
	for _, kind := range []string{"owners", "releases"} {
		dir := filepath.Join(w.root, "v2", kind)
		path := filepath.Join(dir, w.treeID+".json")
		checkErr(t, os.Chmod(path, 0644), nil)
		_, err := w.VerifyRelease(r.Head)
		checkErr(t, err, ErrEvidence)
		checkErr(t, os.Chmod(path, 0600), nil)
		checkErr(t, os.Chmod(dir, 0720), nil)
		checkErr(t, w.CheckReservation(), ErrEvidence)
		checkErr(t, os.Chmod(dir, 0700), nil)
	}
	checkErr(t, w.CheckReservation(), ErrReserved)
}

func TestFailedReopenPreservesReservation(t *testing.T) {
	w, session := fixtureTree(t)
	// Fill the owner record to its byte limit. Reopening on a longer branch
	// can still write the small session lock, but cannot write the new owner.
	session.RepoID, session.Generation = w.repoID, 1
	data, err := json.Marshal(session)
	checkErr(t, err, nil)
	w.commonID = strings.Repeat("a", limit-len(data))
	owner, release := acquireTree(t, w, session)
	checkErr(t, w.Unlock(owner), nil)
	checkErr(t, w.Release(release), nil)
	checkErr(t, w.CheckReservation(), ErrReserved)

	session.TargetBranch += "-longer"
	_, err = w.Reopen(session, owner.Generation)
	checkErr(t, err, ErrEvidence)

	session.TargetBranch = owner.TargetBranch
	session.Session = "session-2"
	session.PID++
	session.StartTime++
	next, err := w.Acquire(session)
	if err != ErrReserved {
		t.Fatalf("after failed Reopen, Acquire returned generation %d, error %v; want ErrReserved", next.Generation, err)
	}
}

func TestInterruptedReopenRecoversAtExpiry(t *testing.T) {
	w, session := fixtureTree(t)
	owner, release := acquireTree(t, w, session)
	checkErr(t, w.Unlock(owner), nil)
	checkErr(t, w.Release(release), nil)

	// Stop publish after the new owner is durable, before the release unlink.
	next := owner
	next.Session = "session-2"
	next.PID++
	next.StartTime++
	next.Generation++
	checkErr(t, w.withFiles(func(f records) error {
		if err := f.releases.write(f.lock, sessionLock{next.PID, next.StartTime}); err != nil {
			return err
		}
		return f.owners.write(f.json, next)
	}), nil)
	checkErr(t, w.CheckReservation(), ErrLocked)
	checkErr(t, w.Unlock(next), nil)
	checkErr(t, w.CheckReservation(), ErrReserved)

	if _, err := w.Acquire(session); !errors.Is(err, ErrReserved) {
		t.Errorf("before expiry, Acquire returned %v, want ErrReserved", err)
	}
	if _, err := w.Reopen(session, next.Generation); !errors.Is(err, ErrReserved) {
		t.Errorf("before expiry, Reopen returned %v, want ErrReserved", err)
	}
	// The predecessor still reserves the tree but cannot prove a release
	// for the new owner.
	_, err := w.VerifyRelease(release.Head)
	checkErr(t, err, ErrEvidence)
	w.now = func() time.Time { return time.Unix(int64(release.ExpiresAt), 0) }
	if err := w.CheckReservation(); err != nil {
		t.Errorf("at expiry, CheckReservation returned %v", err)
	}
	got, err := w.Acquire(session)
	if err != nil || got.Generation != next.Generation+1 {
		t.Fatalf("at expiry, Acquire returned generation %d, error %v, want generation %d", got.Generation, err, next.Generation+1)
	}
	_, err = w.ReadRelease()
	checkErr(t, err, os.ErrNotExist)
	checkErr(t, w.Unlock(got), nil)
	checkErr(t, w.CheckReservation(), nil)
}

func TestInterruptedReopenRejectsUnrelatedEvidence(t *testing.T) {
	w, session := fixtureTree(t)
	owner, release := acquireTree(t, w, session)
	checkErr(t, w.Unlock(owner), nil)
	owner.Generation = 3
	owner.Session = "session-2"
	checkErr(t, w.withFiles(func(f records) error {
		return f.owners.write(f.json, owner)
	}), nil)
	release.Generation = 2
	w.now = func() time.Time { return time.Unix(int64(release.ExpiresAt), 0) }
	for _, change := range []func(*ReleaseRecord){
		func(r *ReleaseRecord) { r.Generation-- },
		func(r *ReleaseRecord) { r.Generation++ }, // Same generation, different session.
		func(r *ReleaseRecord) { r.Generation = 4 },
		func(r *ReleaseRecord) { r.Host = "host_air" },
		func(r *ReleaseRecord) { r.TreeID = "other" },
		func(r *ReleaseRecord) { r.RepoID = "5678" },
		func(r *ReleaseRecord) { r.Session = "Bad" },
		func(r *ReleaseRecord) { r.Head = "abcd" },
		func(r *ReleaseRecord) { r.ExpiresAt = 0 },
	} {
		bad := release
		change(&bad)
		checkErr(t, w.withFiles(func(f records) error {
			return f.releases.write(f.json, bad)
		}), nil)
		if _, err := w.Acquire(session); !errors.Is(err, ErrEvidence) {
			t.Fatalf("Acquire with %+v returned %v, want ErrEvidence", bad, err)
		}
	}
}

func TestAcquireRollback(t *testing.T) {
	for _, fail := range []string{"remove release", "write owner"} {
		t.Run(fail, func(t *testing.T) {
			w, session := fixtureTree(t)
			o, r := acquireTree(t, w, session)
			checkErr(t, w.Unlock(o), nil)
			if fail == "remove release" {
				checkErr(t, w.Release(r), nil)
			}
			// Change permissions after preflight so the next operation
			// after lock publication fails, even when testing as root.
			err := w.withFiles(func(f records) error {
				old, release, err := w.available(f, o.Generation)
				if err != nil {
					return err
				}
				dir := "owners"
				if release != nil {
					dir = "releases"
				}
				path := filepath.Join(w.root, "v2", dir, f.json)
				checkErr(t, os.Chmod(path, 0644), nil)
				old.Generation++
				err = f.publish(old, release != nil)
				checkErr(t, os.Chmod(path, 0600), nil)
				return err
			})
			checkErr(t, err, ErrEvidence)
			_, err = os.Lstat(filepath.Join(w.root, "v2", "releases", w.treeID+".lock"))
			checkErr(t, err, os.ErrNotExist)
			next, err := w.Reopen(session, o.Generation)
			checkErr(t, err, nil)
			checkErr(t, w.Unlock(next), nil)
		})
	}
}

func TestUnlockInterruptedAcquire(t *testing.T) {
	for _, state := range []string{"missing owner", "previous owner"} {
		t.Run(state, func(t *testing.T) {
			w, session := fixtureTree(t)
			var previous Owner
			if state == "previous owner" {
				o, r := acquireTree(t, w, session)
				checkErr(t, w.Unlock(o), nil)
				checkErr(t, w.Release(r), nil)
				previous = o
			}
			session.Session = "session-2"
			session.StartTime++ // PID reused by a new process.
			checkErr(t, w.withFiles(func(f records) error {
				return f.releases.write(f.lock, sessionLock{session.PID, session.StartTime})
			}), nil)
			wrong := session
			wrong.PID++
			checkErr(t, w.Unlock(wrong), ErrEvidence)
			wrong = session
			wrong.StartTime--
			checkErr(t, w.Unlock(wrong), ErrEvidence)
			checkErr(t, w.CheckReservation(), ErrLocked)
			checkErr(t, w.Unlock(session), nil)
			if previous.Generation != 0 {
				checkErr(t, w.CheckReservation(), ErrReserved)
				got, err := w.ReadOwner()
				checkErr(t, err, nil)
				if got != previous {
					t.Fatal("recovery changed owner", got)
				}
			} else {
				checkErr(t, w.CheckReservation(), nil)
			}
		})
	}
}

func TestStaleUnlockSameProcess(t *testing.T) {
	w, session := fixtureTree(t)
	o, _ := acquireTree(t, w, session)
	checkErr(t, w.Unlock(o), nil)
	next, err := w.Reopen(session, o.Generation)
	checkErr(t, err, nil)
	checkErr(t, w.Unlock(o), ErrEvidence)
	checkErr(t, w.CheckReservation(), ErrLocked)
	checkErr(t, w.Unlock(next), nil)
}

func TestDirectoryLockContention(t *testing.T) {
	w, _ := fixtureTree(t)
	checkErr(t, w.CheckReservation(), nil)
	for _, path := range []string{w.commonDir, filepath.Join(w.root, "v2", "releases")} {
		t.Run(filepath.Base(path), func(t *testing.T) {
			dir, err := os.Open(path)
			checkErr(t, err, nil)
			defer dir.Close()
			checkErr(t, unix.Flock(int(dir.Fd()), unix.LOCK_EX|unix.LOCK_NB), nil)
			done := make(chan error, 1)
			go func() { done <- w.CheckReservation() }()
			select {
			case err := <-done:
				checkErr(t, err, ErrBusy)
			case <-time.After(2 * time.Second):
				t.Fatal("queue blocked on directory lock")
			}
		})
	}
}

func TestPulseReplacedAfterOpen(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "pulse")
	sample := golden(t)
	checkErr(t, os.WriteFile(path, []byte(sample), 0600), nil)
	f, err := os.Open(path)
	checkErr(t, err, nil)
	defer f.Close()
	next := filepath.Join(dir, "next")
	checkErr(t, os.WriteFile(next, []byte("next"), 0600), nil)
	checkErr(t, os.Rename(next, path), nil)
	got, err := readOpened(f, false)
	checkErr(t, err, nil)
	if string(got) != sample {
		t.Fatal("lost sample on atomic replacement")
	}
	_, err = f.Seek(0, 0)
	checkErr(t, err, nil)
	_, err = readOpened(f, true)
	checkErr(t, err, ErrEvidence)
	checkErr(t, os.Link(path, next), nil)
	_, err = readLocal(path)
	checkErr(t, err, ErrEvidence)
}
