package minmacs

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"math"
	"path/filepath"
	"regexp"
	"strings"
)

// Owner is retained after Unlock. The probe independently checks whether
// PID still has this Unix-microsecond start time before allowing removal.
type Owner struct {
	RepoID       string `json:"repoId"`
	CommonID     string `json:"commonId"`
	Repository   string `json:"repository"`
	Session      string `json:"session"`
	Generation   uint64 `json:"generation"`
	PID          int    `json:"pid"`
	StartTime    uint64 `json:"startTime"`
	TargetBranch string `json:"targetBranch"`
	TargetOID    string `json:"targetOid"`
	ConfirmedAt  uint64 `json:"confirmedAt"`
	PR           uint64 `json:"pr"`
}

type ReleaseRecord struct {
	Host       string `json:"host"`
	TreeID     string `json:"treeId"`
	RepoID     string `json:"repoId"`
	Head       string `json:"head"`
	Session    string `json:"session"`
	Generation uint64 `json:"generation"`
	ExpiresAt  uint64 `json:"expiresAt"`
}

type sessionLock struct {
	PID       int    `json:"pid"`
	StartTime uint64 `json:"startTime"`
}

func cleanPath(path string) string { return filepath.Clean(strings.TrimRight(path, "\r\n")) }

func pathDigest(path string) string {
	sum := sha256.Sum256([]byte(cleanPath(path)))
	return hex.EncodeToString(sum[:])
}

// Keep the literal string alphabet and buffer limits of the MinMacs probe
// (Sources/Probe/MMFields.c and MMGit.c) as well as release.v1.json.
var (
	ErrEvidence = errors.New("invalid MinMacs worktree evidence")
	repoNumber  = regexp.MustCompile(`^[0-9]{2,32}$`)
	repository  = regexp.MustCompile(`^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$`)
	target      = regexp.MustCompile(`^[A-Za-z0-9_./-]{1,127}$`)
	oid         = regexp.MustCompile(`^[0-9a-f]{40}([0-9a-f]{24})?$`)
)

func (w *Worktree) validOwner(o Owner) bool {
	return o.RepoID == w.repoID && o.CommonID == w.commonID &&
		len(o.Repository) < 128 && repository.MatchString(o.Repository) &&
		id.MatchString(o.Session) && o.Generation > 0 && o.PID > 1 && o.PID <= math.MaxInt32 &&
		o.StartTime > 0 && target.MatchString(o.TargetBranch) &&
		(o.TargetOID == "" || oid.MatchString(o.TargetOID))
}

func (w *Worktree) validRelease(r ReleaseRecord) bool {
	return r.Host == w.host && r.TreeID == w.treeID && r.RepoID == w.repoID &&
		id.MatchString(r.Session) && r.Generation > 0 &&
		oid.MatchString(r.Head) && r.ExpiresAt > 0
}

func (r ReleaseRecord) matches(o Owner) bool {
	return r.RepoID == o.RepoID && r.Session == o.Session && r.Generation == o.Generation
}

// value rejects duplicate keys. Check exact spelling, presence and nulls
// before unmarshaling, since encoding/json accepts folded names and null.
func decodeRecord(data []byte, out any, keys ...string) error {
	if bytes.ContainsRune(data, '\\') {
		return ErrEvidence
	}
	d := json.NewDecoder(bytes.NewReader(data))
	d.UseNumber()
	v, err := value(d, 0)
	m, ok := v.(object)
	if err != nil || !ok || len(m) != len(keys) {
		return ErrEvidence
	}
	for _, key := range keys {
		if m[key] == nil {
			return ErrEvidence
		}
	}
	if _, err := d.Token(); err != io.EOF || json.Unmarshal(data, out) != nil {
		return ErrEvidence
	}
	return nil
}
