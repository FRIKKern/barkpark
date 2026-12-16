package cli

import (
	"bufio"
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"sort"
)

// importJournalSuffix names the resume journal beside the imported file
// (task-c3c095c3969e25d2). Each line is one event for one batch: "sent" before
// the request goes out, "rejected" when the server answered 4xx and applied
// nothing, and "done" once the server confirmed it. Events replay in order, so
// a row sent again after a rejection is "sent" once more. Lines are appended
// and synced, so a run that is killed mid-import leaves at most one torn line:
// the reader skips it, and the next writer cuts it off before appending.
//
// The key ties the events to one file content, one server and one scope, so a
// journal never skips rows for an edited file or another target. A finished
// import removes its own entries.
const importJournalSuffix = ".import-journal.ndjson"

type importJournalEntry struct {
	Key   string `json:"key"`
	Event string `json:"event"` // sent | rejected | done
	Lines []int  `json:"lines"`
}

type importJournal struct {
	path     string
	key      string
	noResume bool

	done map[int]bool // lines a run confirmed
	sent map[int]bool // lines a run sent with no definitive answer

	f        *os.File
	disabled bool
	warning  string
}

// openImportJournal reads the journal beside path for the content of src
// (the file the rows are read from) on server and scope. It writes nothing:
// the file is created by the first record, so a dry run leaves no journal.
func openImportJournal(path, src, server, scope string, noResume bool) (*importJournal, error) {
	sum, err := importFileSHA256(src)
	if err != nil {
		return nil, err
	}
	j := &importJournal{
		path: path + importJournalSuffix, key: sum + " " + server + " " + scope, noResume: noResume,
		done: map[int]bool{}, sent: map[int]bool{},
	}
	if noResume {
		return j, nil
	}
	entries, err := readImportJournal(j.path)
	if err != nil {
		return nil, err
	}
	for _, e := range entries {
		if e.Key != j.key {
			continue
		}
		for _, l := range e.Lines {
			switch e.Event {
			case "sent":
				j.sent[l] = true
			case "rejected":
				delete(j.sent, l)
			case "done":
				j.done[l] = true
			}
		}
	}
	return j, nil
}

func importFileSHA256(p string) (string, error) {
	f, err := os.Open(p)
	if err != nil {
		return "", err
	}
	defer f.Close()
	h := sha256.New()
	if _, err := io.Copy(h, f); err != nil {
		return "", err
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

// readImportJournal reads every entry. A line that does not parse is the torn
// tail of a killed run and is skipped.
func readImportJournal(p string) ([]importJournalEntry, error) {
	f, err := os.Open(p)
	if os.IsNotExist(err) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	defer f.Close()
	var entries []importJournalEntry
	r := bufio.NewReader(f)
	for {
		line, rerr := r.ReadBytes('\n')
		var e importJournalEntry
		if len(line) > 0 && json.Unmarshal(line, &e) == nil && e.Key != "" {
			entries = append(entries, e)
		}
		if rerr == io.EOF {
			return entries, nil
		}
		if rerr != nil {
			return nil, rerr
		}
	}
}

// apply marks the rows an earlier run confirmed as skipped and the rows it
// sent without an answer as inflight. It returns how many rows it skipped.
func (j *importJournal) apply(rows []*importRow) int {
	n := 0
	for _, r := range rows {
		if r.Action == "skip" {
			continue
		}
		if j.done[r.Line] {
			r.Action = "skip"
			n++
		} else if j.sent[r.Line] {
			r.inflight = true
		}
	}
	return n
}

func (j *importJournal) active() bool { return j != nil && j.f != nil && !j.disabled }

// takeWarning returns, once, why the journal could not be written.
func (j *importJournal) takeWarning() string {
	w := j.warning
	j.warning = ""
	return w
}

// record appends one event for rows. A journal that cannot be created is
// turned off with a warning: the import still runs, and --from-line still
// resumes it.
func (j *importJournal) record(event string, rows []*importRow) error {
	if j.disabled {
		return nil
	}
	if j.f == nil {
		if j.noResume {
			if err := j.purge(); err != nil {
				return err
			}
		}
		if err := cutTornTail(j.path); err != nil {
			return err
		}
		f, err := os.OpenFile(j.path, os.O_WRONLY|os.O_APPEND|os.O_CREATE, 0o644)
		if err != nil {
			j.disabled = true
			j.warning = fmt.Sprintf("cannot write the resume journal %s: %v; a stopped run resumes with --from-line only", j.path, err)
			return nil
		}
		j.f = f
	}
	lines := make([]int, 0, len(rows))
	for _, r := range rows {
		lines = append(lines, r.Line)
	}
	sort.Ints(lines)
	raw, err := json.Marshal(importJournalEntry{Key: j.key, Event: event, Lines: lines})
	if err != nil {
		return err
	}
	if _, err := j.f.Write(append(raw, '\n')); err != nil {
		return err
	}
	return j.f.Sync()
}

// finish closes the journal and removes this import's entries, and the file
// when no other import's entries are left in it.
func (j *importJournal) finish() error {
	if j.f != nil {
		if err := j.f.Close(); err != nil {
			return err
		}
		j.f = nil
	}
	return j.purge()
}

// purge removes this key's entries from the file.
func (j *importJournal) purge() error {
	entries, err := readImportJournal(j.path)
	if err != nil || entries == nil {
		return err
	}
	var keep []byte
	for _, e := range entries {
		if e.Key == j.key {
			continue
		}
		raw, err := json.Marshal(e)
		if err != nil {
			return err
		}
		keep = append(append(keep, raw...), '\n')
	}
	if len(keep) == 0 {
		return os.Remove(j.path)
	}
	tmp := j.path + ".tmp"
	if err := os.WriteFile(tmp, keep, 0o644); err != nil {
		return err
	}
	return os.Rename(tmp, j.path)
}

// cutTornTail truncates the journal back to its last newline. A run killed in
// the middle of a write leaves an unterminated fragment, and a record appended
// after it would be glued onto it and lost to the reader.
func cutTornTail(p string) error {
	raw, err := os.ReadFile(p)
	if os.IsNotExist(err) || len(raw) == 0 {
		return nil
	}
	if err != nil {
		return err
	}
	if raw[len(raw)-1] == '\n' {
		return nil
	}
	return os.Truncate(p, int64(bytes.LastIndexByte(raw, '\n')+1))
}
