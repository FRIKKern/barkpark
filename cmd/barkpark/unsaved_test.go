package main

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"
	"unicode"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/FRIKKern/barkpark/internal/apiclient"
)

// Unsaved edits in the desk TUI. Every way out of a document with unsaved
// edits is walked with real keys against a small server, and the tests judge
// what the SERVER was sent, not only what the model remembers:
//
//   - nothing typed in document A is ever written to document B
//   - q, ctrl+c and every switch ask first, and the edits survive the question
//   - esc never confirms, and neither does a press that was already queued
//   - edits are dropped only once the switch has worked
//   - a refresh never closes a document with unsaved edits or an open field

// deskServer answers the reads and writes the desk makes. rows holds each
// type's documents in list order.
type deskServer struct {
	*httptest.Server
	mu           sync.Mutex
	rows         map[string][]string
	docs         map[string]string // GET doc by id, in the perspective asked for
	docStatus    int               // answers every GET doc when set
	hits         []string
	nextID       string // id a create answers with
	refuseWrites bool
	refuseReads  bool
	schemaLoads  int
	writes       []map[string]map[string]any // one entry per mutation
	onPatch      func(s *deskServer, id string)
	onQuery      func()
}

func newDeskServer(t *testing.T) *deskServer {
	t.Helper()
	s := &deskServer{rows: map[string][]string{}, docs: map[string]string{}}
	s.Server = httptest.NewServer(http.HandlerFunc(s.serve))
	t.Cleanup(s.Close)
	return s
}

func (s *deskServer) serve(w http.ResponseWriter, r *http.Request) {
	s.mu.Lock()
	defer s.mu.Unlock()
	path := r.URL.Path
	last := path[strings.LastIndex(path, "/")+1:]
	switch {
	case path == "/v1/tasks/task-1/claim":
		s.rows["task"][1] = claimedTaskDocJSON
		_, _ = w.Write([]byte(`{"ok":true,"doc":{"claim":{"epoch":7}}}`))
	case path == "/v1/tasks/task-1/close":
		_, _ = w.Write([]byte(`{"ok":true}`))
	case strings.Contains(path, "/v1/data/mutate/"):
		body, _ := io.ReadAll(r.Body)
		if s.refuseWrites {
			w.WriteHeader(http.StatusForbidden)
			_, _ = w.Write([]byte(`{"error":"no write access"}`))
			return
		}
		var in struct {
			Mutations []map[string]map[string]any `json:"mutations"`
		}
		_ = json.Unmarshal(body, &in)
		s.writes = append(s.writes, in.Mutations...)
		for _, m := range in.Mutations {
			if p, ok := m["patch"]; ok {
				id := fmt.Sprint(p["id"])
				if s.onPatch != nil {
					s.onPatch(s, id)
				}
				_, _ = fmt.Fprintf(w, `{"transactionId":"t","results":[{"id":%q,"operation":"update"}]}`, id)
				return
			}
		}
		_, _ = fmt.Fprintf(w, `{"transactionId":"t","results":[{"id":%q}]}`, s.nextID)
	case strings.Contains(path, "/v1/schemas/"):
		s.schemaLoads++
		if s.refuseReads {
			w.WriteHeader(http.StatusForbidden)
			return
		}
		_, _ = w.Write([]byte(`{"schemas":[{"name":"post","title":"Posts","fields":[{"name":"title","title":"Title","type":"string"}]}]}`))
	case strings.Contains(path, "/v1/data/search/"):
		_, _ = fmt.Fprintf(w, `{"documents":[%s]}`, strings.Join(s.hits, ","))
	case strings.Contains(path, "/v1/data/query/"):
		if s.onQuery != nil {
			s.onQuery()
		}
		if s.refuseReads {
			w.WriteHeader(http.StatusForbidden)
			return
		}
		_, _ = fmt.Fprintf(w, `{"result":{"documents":[%s]}}`, strings.Join(s.rows[last], ","))
	case strings.Contains(path, "/v1/data/doc/"):
		if s.docStatus != 0 {
			w.WriteHeader(s.docStatus)
			return
		}
		// The order the real route tries the two rows in.
		ids, draft := []string{last}, "drafts."+strings.TrimPrefix(last, "drafts.")
		switch r.URL.Query().Get("perspective") {
		case "drafts":
			ids = []string{draft, last}
		case "raw":
			ids = []string{last, draft}
		}
		for _, id := range ids {
			if doc, ok := s.docs[id]; ok {
				_, _ = fmt.Fprintf(w, `{"result":%s}`, doc)
				return
			}
		}
		w.WriteHeader(http.StatusNotFound)
	case strings.Contains(path, "/v1/data/history/"):
		_, _ = w.Write([]byte(`{"revisions":[{"id":"r1","action":"update","title":"Older","status":"draft","timestamp":"2026-06-09T10:00:00Z"}]}`))
	case strings.Contains(path, "/v1/data/revision/"):
		_, _ = w.Write([]byte(`{"revision":{"id":"r1","doc_id":"a","title":"Older","status":"draft","content":{}}}`))
	default:
		w.WriteHeader(http.StatusNotFound)
	}
}

// deskDoc is one document as the server sends it.
func deskDoc(typ, id, title string, extra ...string) string {
	return fmt.Sprintf(`{"_id":%q,"_type":%q,"_draft":%v,"title":%q%s,"_updatedAt":"2026-06-09T10:00:00Z"}`,
		id, typ, strings.HasPrefix(id, "drafts."), title, strings.Join(extra, ""))
}

// deskRun drives the TUI with keys. Presses are ten milliseconds apart, as keys
// waiting in a queue are; wait makes the next one a deliberate press.
type deskRun struct {
	t    *testing.T
	srv  *deskServer
	m    model
	now  time.Time
	quit bool
}

// newDesk opens the post list: drafts.a "A" and drafts.b "B", focus on the
// list, cursor on A. "Pages" is a second list and "Site" a single document.
func newDesk(t *testing.T) *deskRun {
	t.Helper()
	prevSchemas, prevRoot, prevClock := schemas, rootStructure, keyClock
	t.Cleanup(func() { schemas, rootStructure, keyClock = prevSchemas, prevRoot, prevClock })

	fields := []Field{
		{Name: "title", Title: "Title", Type: FieldString},
		{Name: "body", Title: "Body", Type: FieldText},
		{Name: "featured", Title: "Featured", Type: FieldBoolean},
		{Name: "author", Title: "Author", Type: FieldReference, RefType: "person"},
		{Name: "tags", Title: "Tags", Type: FieldArray},
	}
	schemas = []Schema{
		{Name: "post", Title: "Posts", Fields: fields},
		{Name: "page", Title: "Pages", Fields: fields},
		{Name: "paper", Title: "Papers", Fields: fields[:1]},
		{Name: "site", Title: "Site", Visibility: "private", Fields: fields},
	}
	initRootStructure()

	srv := newDeskServer(t)
	srv.rows["post"] = []string{
		deskDoc("post", "drafts.a", "A", `,"body":"a body","featured":true,"tags":["one","two"]`),
		deskDoc("post", "drafts.b", "B", `,"body":"b body"`),
	}
	srv.rows["page"] = []string{deskDoc("page", "drafts.p", "P")}
	srv.rows["site"] = []string{deskDoc("site", "drafts.site", "Site title")}
	srv.rows["person"] = []string{deskDoc("person", "drafts.ann", "Ann")}

	d := &deskRun{t: t, srv: srv, now: time.Date(2026, 12, 25, 8, 0, 0, 0, time.UTC)}
	keyClock = func() time.Time { return d.now }
	d.m = model{
		ds:       apiclient.New(apiclient.Config{BaseURL: srv.URL, Token: "t"}),
		width:    120,
		height:   40,
		path:     []string{"post"},
		workerID: "w-test",
	}
	d.m.rebuildPanes()
	if len(d.m.panes) != 2 || len(d.m.panes[1].Items) != 2 {
		t.Fatalf("setup: want the two posts listed, got %d panes", len(d.m.panes))
	}
	d.m.focus = focusState{Target: FocusPane, PaneIndex: 1}
	return d
}

func deskKey(key string) tea.KeyMsg {
	switch key {
	case "esc":
		return tea.KeyMsg{Type: tea.KeyEsc}
	case "enter":
		return tea.KeyMsg{Type: tea.KeyEnter}
	case "left":
		return tea.KeyMsg{Type: tea.KeyLeft}
	case "right":
		return tea.KeyMsg{Type: tea.KeyRight}
	case "backspace":
		return tea.KeyMsg{Type: tea.KeyBackspace}
	case "space":
		return tea.KeyMsg{Type: tea.KeySpace, Runes: []rune(" ")}
	case "ctrl+c":
		return tea.KeyMsg{Type: tea.KeyCtrlC}
	case "ctrl+p":
		return tea.KeyMsg{Type: tea.KeyCtrlP}
	case "ctrl+s":
		return tea.KeyMsg{Type: tea.KeyCtrlS}
	}
	return tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune(key)}
}

func (d *deskRun) press(keys ...string) *deskRun {
	d.t.Helper()
	for _, key := range keys {
		if d.quit {
			d.t.Fatalf("bp had already quit when %q was pressed", key)
		}
		d.now = d.now.Add(10 * time.Millisecond)
		d.send(key, deskKey(key))
	}
	return d
}

func (d *deskRun) send(what string, msg tea.Msg) {
	d.t.Helper()
	defer func() {
		if r := recover(); r != nil {
			d.t.Fatalf("bp crashed on %s: %v", what, r)
		}
	}()
	mm, cmd := d.m.Update(msg)
	d.m = mm.(model)
	if key, ok := msg.(tea.KeyMsg); ok && cmd != nil && (key.String() == "q" || key.String() == "ctrl+c") {
		if _, ok := cmd().(tea.QuitMsg); ok {
			d.quit = true
		}
	}
}

func (d *deskRun) wait() *deskRun {
	d.now = d.now.Add(2 * time.Second)
	return d
}

// refresh is somebody else saving something.
func (d *deskRun) refresh() *deskRun {
	d.t.Helper()
	d.send("refresh", DataStoreRefreshMsg{})
	return d
}

// slowRefresh is a refresh from a server that takes two seconds or more to
// answer.
func (d *deskRun) slowRefresh() *deskRun {
	d.t.Helper()
	before := d.now
	d.srv.onQuery = func() { d.now = d.now.Add(2 * time.Second) }
	d.refresh()
	d.srv.onQuery = nil
	if d.now.Sub(before) < 2*time.Second {
		d.t.Fatal("setup: want the refresh to read from the server")
	}
	return d
}

// editA opens A and changes its title to "A!", without saving. The editor has
// the focus.
func (d *deskRun) editA() *deskRun {
	d.t.Helper()
	d.press("enter", "enter", "!", "enter")
	if d.m.editing || d.m.getFieldValue("title") != "A!" {
		d.t.Fatalf("setup: want the title A! committed, got editing=%v title=%q", d.m.editing, d.m.getFieldValue("title"))
	}
	return d
}

// openID is the document in the editor, "" when none is open.
func (d *deskRun) openID() string {
	if !d.m.showEditor || d.m.selectedDoc == nil {
		return ""
	}
	return d.m.selectedDoc.ID
}

func (d *deskRun) wantOpen(id string) {
	d.t.Helper()
	if got := d.openID(); got != id {
		d.t.Fatalf("open document = %q, want %q (status %q)", got, id, d.m.status)
	}
}

func (d *deskRun) wantAsked() {
	d.t.Helper()
	if d.quit {
		d.t.Fatal("bp quit without asking")
	}
	if !strings.Contains(d.m.status, "unsaved") {
		d.t.Fatalf("want a question about the unsaved edits, got %q", d.m.status)
	}
}

func (d *deskRun) patches() []map[string]any {
	d.srv.mu.Lock()
	defer d.srv.mu.Unlock()
	var out []map[string]any
	for _, w := range d.srv.writes {
		if p, ok := w["patch"]; ok {
			out = append(out, p)
		}
	}
	return out
}

func (d *deskRun) wrote(verb string) int {
	d.srv.mu.Lock()
	defer d.srv.mu.Unlock()
	n := 0
	for _, w := range d.srv.writes {
		if _, ok := w[verb]; ok {
			n++
		}
	}
	return n
}

// wantSavedToA presses ctrl+s and wants exactly one write: A's own title.
func (d *deskRun) wantSavedToA() {
	d.t.Helper()
	d.press("ctrl+s")
	ps := d.patches()
	if len(ps) != 1 {
		d.t.Fatalf("server got %d patches, want the one for A: %v (status %q)", len(ps), ps, d.m.status)
	}
	set, _ := ps[0]["set"].(map[string]any)
	if ps[0]["id"] != "drafts.a" || ps[0]["type"] != "post" || len(set) != 1 || set["title"] != "A!" {
		d.t.Fatalf("server got %v, want A's title on drafts.a", ps[0])
	}
}

// wantNothingToSave presses ctrl+s and wants the server to hear nothing.
func (d *deskRun) wantNothingToSave() {
	d.t.Helper()
	d.press("ctrl+s")
	if ps := d.patches(); len(ps) != 0 {
		d.t.Fatalf("server got %v, want nothing written", ps)
	}
}

func TestUnsavedQuitAsksFirst(t *testing.T) {
	for _, key := range []string{"q", "ctrl+c"} {
		for _, from := range []string{"editor", "list"} {
			t.Run(key+" from the "+from, func(t *testing.T) {
				start := func(t *testing.T) *deskRun {
					d := newDesk(t).editA()
					if from == "list" {
						d.press("esc")
					}
					return d
				}

				d := start(t).press(key)
				d.wantAsked()
				if !strings.Contains(d.m.status, key+" again") {
					t.Errorf("the question must name the key, got %q", d.m.status)
				}
				d.wantSavedToA()

				d = start(t).press(key, "esc")
				if d.quit {
					t.Fatal("esc must stay")
				}
				d.wantOpen("drafts.a")
				d.wantSavedToA()

				d = start(t).press(key).wait().press(key)
				if !d.quit {
					t.Fatalf("the second press must quit, status %q", d.m.status)
				}
			})
		}
	}

	// q and ctrl+c are one question.
	d := newDesk(t).editA().press("q").wait().press("ctrl+c")
	if !d.quit {
		t.Error("ctrl+c must confirm the question q asked")
	}
	// Another key takes the question back.
	d = newDesk(t).editA().press("q").wait().press("j").wait().press("q")
	d.wantAsked()
}

func TestUnsavedQuitIsDirectWithoutEdits(t *testing.T) {
	for _, keys := range [][]string{
		{"q"},
		{"enter", "q"},
		{"enter", "enter", "!", "esc", "q"}, // the field was cancelled
		{"enter", "enter", "!", "enter", "ctrl+s", "q"}, // the edit was saved
	} {
		if d := newDesk(t).press(keys...); !d.quit {
			t.Errorf("%v must quit at once, status %q", keys, d.m.status)
		}
	}
	// In a text field q is a letter.
	d := newDesk(t).press("enter", "enter", "q", "enter")
	if got := d.m.getFieldValue("title"); got != "Aq" {
		t.Errorf("title = %q, want the typed q in it", got)
	}
}

// Keys pressed while a save blocks the screen are handled right after it. They
// answered nothing the user could see, so they do not confirm.
func TestUnsavedQueuedPressDoesNotConfirm(t *testing.T) {
	d := newDesk(t).editA().press("q", "q", "q", "q")
	d.wantAsked()
	if d.wait().press("q"); !d.quit {
		t.Fatal("a deliberate press must quit")
	}

	d = newDesk(t).editA()
	d.srv.refuseWrites = true
	d.press("ctrl+s", "q", "q")
	if d.quit {
		t.Fatal("ctrl+s, q, q quit past a save that failed")
	}
	if !strings.Contains(d.m.status, "save failed") {
		t.Errorf("the question must say that the save failed, got %q", d.m.status)
	}
	d.press("esc")
	d.srv.refuseWrites = false
	d.wantSavedToA()

	// Not locked in: a server that never accepts the edits can still be left.
	d = newDesk(t).editA()
	d.srv.refuseWrites = true
	d.press("ctrl+s", "q").wait().press("q")
	if !d.quit {
		t.Fatal("q, a pause, q must always leave")
	}
}

func TestTaskKeysKeepHighlightedRow(t *testing.T) {
	s := newDeskServer(t)
	s.rows["task"] = []string{deskDoc("task", "other", "Other"), taskDocJSON}
	m := press(t, listModel(t, s.URL, "task"), "j")
	for _, key := range []string{"c", "x"} {
		m = press(t, m, key)
		if m.statusErr || m.panes[1].Cursor != 1 {
			t.Fatalf("after %s: cursor = %d, want 1, status = %q", key, m.panes[1].Cursor, m.status)
		}
	}
	if m.status != "closed" {
		t.Fatalf("want task-1 closed, got %q", m.status)
	}
}

func TestRefreshKeepsPaneCursors(t *testing.T) {
	d := newDesk(t).editA().press("esc")
	rows := d.srv.rows["post"]
	for i := 2; i < 40; i++ {
		rows = append(rows, deskDoc("post", fmt.Sprint(i), "Post"))
	}
	d.srv.rows["post"] = rows
	d.refresh()
	d.m.movePaneCursor(&d.m.panes[0], 1)
	parent := d.m.panes[0].Cursor
	d.m.movePaneCursor(&d.m.panes[1], 39)
	scroll := d.m.panes[1].Scroll
	d.refresh()
	if p := d.m.panes[1]; p.Cursor != 39 || p.Scroll != scroll {
		t.Errorf("cursor/scroll = %d/%d, want 39/%d", p.Cursor, p.Scroll, scroll)
	}
	if got := d.m.panes[0].Cursor; got != parent {
		t.Errorf("parent cursor = %d, want %d", got, parent)
	}
	d.srv.rows["post"] = rows[:3]
	d.refresh()
	if got := d.m.panes[1].Cursor; got != 2 {
		t.Errorf("cursor after list shrank = %d, want last row 2", got)
	}
	d.wantOpen("drafts.a")
	d.wantSavedToA()
}

func TestRefreshFollowsDocument(t *testing.T) {
	for _, tc := range []struct {
		name string
		from string
		ids  []string
		want int
	}{
		{"moved", "drafts.b", []string{"c", "drafts.a", "drafts.b"}, 2},
		{"published", "drafts.b", []string{"c", "drafts.a", "b"}, 2},
		{"new draft", "b", []string{"c", "drafts.a", "drafts.b"}, 2},
		{"both versions", "drafts.b", []string{"b", "drafts.a", "drafts.b"}, 2},
		{"gone", "drafts.b", []string{"drafts.a", "c", "d"}, 1},
		{"empty", "drafts.b", nil, 0},
	} {
		t.Run(tc.name, func(t *testing.T) {
			d := newDesk(t)
			d.srv.rows["post"][1] = deskDoc("post", tc.from, "B")
			d.refresh().press("j")
			var rows []string
			for _, id := range tc.ids {
				rows = append(rows, deskDoc("post", id, "Post"))
			}
			d.srv.rows["post"] = rows
			d.refresh()
			if got := d.m.panes[1].Cursor; got != tc.want {
				t.Fatalf("cursor = %d, want %d in %v", got, tc.want, tc.ids)
			}
		})
	}
}

// A refresh reads the lists while the keys wait, so a press queued behind it is
// handled long after the question without being an answer to it.
func TestUnsavedRefreshTimeDoesNotCount(t *testing.T) {
	t.Run("q after a failed save", func(t *testing.T) {
		d := newDesk(t).editA()
		d.srv.refuseWrites = true
		d.press("ctrl+s", "q").slowRefresh().slowRefresh().press("q")
		if d.quit {
			t.Fatal("ctrl+s, q, refresh, q quit past a save that failed")
		}
		d.wantAsked()
		d.press("esc")
		d.srv.refuseWrites = false
		d.wantSavedToA()
	})
	t.Run("enter on another row", func(t *testing.T) {
		d := newDesk(t).editA().press("esc", "j", "enter")
		// Somebody saved B. The cursor should follow it to the first row.
		rows := d.srv.rows["post"]
		d.srv.rows["post"] = []string{rows[1], rows[0]}
		d.slowRefresh().press("enter")
		d.wantAsked()
		d.wantOpen("drafts.a")
		d.wantSavedToA()
	})
	t.Run("X", func(t *testing.T) {
		d := newDesk(t).editA().press("esc", "esc").slowRefresh().press("X")
		d.wantAsked()
		d.wantOpen("drafts.a")
		d.wantSavedToA()
	})
	t.Run("R R", func(t *testing.T) {
		d := newDesk(t)
		d.srv.docs["a"] = deskDoc("post", "a", "A published")
		d.editA().press("R").slowRefresh().press("R")
		if n := d.wrote("discardDraft"); n != 0 {
			t.Fatal("a queued R discarded the draft and the unsaved edits")
		}
		d.wantAsked()
		d.wantOpen("drafts.a")
		d.press("esc")
		d.wantSavedToA()
	})
	// The wait before the refresh still counts, or a busy server would lock the
	// door.
	t.Run("a pause before the refresh counts", func(t *testing.T) {
		if d := newDesk(t).editA().press("q").wait().slowRefresh().press("q"); !d.quit {
			t.Fatal("q, a pause, refresh, q must quit")
		}
		d := newDesk(t)
		d.srv.docs["a"] = deskDoc("post", "a", "A published")
		d.editA().press("R").wait().slowRefresh().press("R")
		if n := d.wrote("discardDraft"); n != 1 {
			t.Fatalf("%d drafts discarded, want A's", n)
		}
	})
}

// The ways to open another document. The first press of the last key asks; the
// edits stay on A until the second.
func TestUnsavedEditsNeverReachAnotherDocument(t *testing.T) {
	for name, way := range map[string]struct {
		keys []string
		last string
	}{
		"enter on another row": {[]string{"esc", "j"}, "enter"},
		"l on another row":     {[]string{"esc", "j"}, "l"},
		"right on another row": {[]string{"esc", "j"}, "right"},
		"a search hit":         {[]string{"esc", "/", "b", "enter"}, "enter"},
	} {
		t.Run(name, func(t *testing.T) {
			start := func(t *testing.T) *deskRun {
				d := newDesk(t)
				d.srv.hits = []string{deskDoc("post", "drafts.b", "B")}
				return d.editA().press(way.keys...).press(way.last)
			}

			d := start(t)
			d.wantAsked()
			d.wantOpen("drafts.a")
			d.wantSavedToA()

			// Confirmed: B opens clean, and only B's own words go to B.
			d = start(t).wait().press(way.last)
			d.wantOpen("drafts.b")
			if got := d.m.getFieldValue("title"); got != "B" {
				t.Fatalf("B shows the title %q", got)
			}
			d.wantNothingToSave()
			d.press("enter", "?", "enter", "ctrl+s")
			ps := d.patches()
			if len(ps) != 1 || ps[0]["id"] != "drafts.b" || ps[0]["set"].(map[string]any)["title"] != "B?" {
				t.Fatalf("server got %v, want B's own title on drafts.b", ps)
			}

			// Back to A: the stored words, not the dropped ones.
			d.press("esc", "k", "enter")
			d.wantOpen("drafts.a")
			if got := d.m.getFieldValue("title"); got != "A" {
				t.Errorf("A shows %q after its edits were dropped, want the stored title", got)
			}
		})
	}
}

// Dropping restores every shape of value, with no read from the server.
func TestUnsavedDroppedEditsRestoreEveryField(t *testing.T) {
	d := newDesk(t).editA()
	d.press("j", "enter", "ctrl+c", " more", "ctrl+s") // body (ctrl+c does nothing in a field)
	d.press("j", "space")                              // featured
	d.press("j", "j", "enter", "x", "ctrl+s")          // tags
	if n := len(d.m.dirtyValues); n != 4 {
		t.Fatalf("setup: want four unsaved fields, got %v", d.m.dirtyValues)
	}
	d.press("esc", "j", "enter").wait().press("enter", "esc", "k", "enter")
	d.wantOpen("drafts.a")
	for field, want := range map[string]string{"title": "A", "body": "a body", "featured": "true"} {
		if got := d.m.getFieldValue(field); got != want {
			t.Errorf("%s = %q after the drop, want %q", field, got, want)
		}
	}
	if got := string(d.m.selectedDoc.Extra["tags"]); got != `["one","two"]` {
		t.Errorf("tags = %s after the drop, want the stored list", got)
	}
	d.wantNothingToSave()
}

func TestUnsavedSameDocumentIsNotASwitch(t *testing.T) {
	d := newDesk(t).editA().press("esc", "enter")
	d.wantOpen("drafts.a")
	if d.m.focus.Target != FocusEditor {
		t.Fatalf("enter on the open document must go back into it, status %q", d.m.status)
	}
	d.wantSavedToA()

	// From the structure column, on the list A was opened from.
	d = newDesk(t).editA().press("esc", "h", "enter")
	d.wantOpen("drafts.a")
	d.wantSavedToA()
}

func TestUnsavedStructureRowAsks(t *testing.T) {
	// The row under Posts is Pages.
	keys := []string{"esc", "h", "j"}
	d := newDesk(t).editA().press(keys...).press("enter")
	d.wantAsked()
	d.wantOpen("drafts.a")
	d.wantSavedToA()

	d = newDesk(t).editA().press(keys...).press("l").wait().press("l")
	if len(d.m.path) != 1 || d.m.path[0] != "page" {
		t.Fatalf("path = %v, want the Pages list", d.m.path)
	}
	d.press("enter")
	d.wantOpen("drafts.p")
	d.wantNothingToSave()

	// The list cannot be read: A is still there, with its edits.
	d = newDesk(t).editA().press(keys...).press("enter")
	d.srv.refuseReads = true
	d.wait().press("enter")
	d.wantOpen("drafts.a")
	d.srv.refuseReads = false
	d.wantSavedToA()
}

func TestUnsavedSingleDocument(t *testing.T) {
	open := func(t *testing.T) *deskRun {
		d := newDesk(t)
		d.m.path = []string{"settings"}
		d.m.rebuildPanes()
		d.m.focus = focusState{Target: FocusPane, PaneIndex: 1}
		d.press("enter")
		d.wantOpen("drafts.site")
		return d.press("enter", "!", "enter")
	}
	d := open(t).press("esc", "enter", "ctrl+s")
	if ps := d.patches(); len(ps) != 1 || ps[0]["id"] != "drafts.site" {
		t.Fatalf("server got %v, want the one patch for drafts.site", ps)
	}

	d = open(t)
	d.srv.refuseReads = true
	d.refresh()
	d.wantOpen("drafts.site")
	if d.press("ctrl+s"); len(d.patches()) != 1 {
		t.Fatalf("server got %v, want the edit after a failed read", d.patches())
	}
}

func TestUnsavedNewAndCopyAsk(t *testing.T) {
	for _, key := range []string{"n", "y"} {
		t.Run(key, func(t *testing.T) {
			finish := func(d *deskRun) *deskRun {
				if key == "n" {
					return d.press("New", "enter")
				}
				return d
			}
			start := func(t *testing.T) *deskRun {
				d := newDesk(t)
				d.srv.nextID = "drafts.c"
				d.srv.docs["drafts.a"] = d.srv.rows["post"][0]
				return d.editA().press("esc", key)
			}

			d := start(t)
			d.wantAsked()
			if n := d.wrote("create"); n != 0 {
				t.Fatalf("%d documents were created before the answer", n)
			}
			d.wantSavedToA()

			// The create fails: A is still open, with its edits.
			d = start(t)
			d.srv.refuseWrites = true
			finish(d.wait().press(key))
			d.wantOpen("drafts.a")
			d.srv.refuseWrites = false
			d.wantSavedToA()

			// It works, but the new document is not in the list yet.
			d = start(t)
			finish(d.wait().press(key))
			if n := d.wrote("create"); n != 1 {
				t.Fatalf("%d documents created, want one", n)
			}
			d.wantOpen("drafts.a")
			d.wantSavedToA()

			// It works: the new document opens clean.
			d = start(t)
			d.srv.rows["post"] = append(d.srv.rows["post"], deskDoc("post", "drafts.c", "C"))
			finish(d.wait().press(key))
			d.wantOpen("drafts.c")
			if got := d.m.getFieldValue("title"); got != "C" {
				t.Errorf("the new document shows %q", got)
			}
			d.wantNothingToSave()
		})
	}

	// esc in the title prompt changes nothing.
	d := newDesk(t).editA().press("esc", "n").wait().press("n", "New", "esc")
	d.wantOpen("drafts.a")
	d.wantSavedToA()
}

// The second y is a yes to the document the first one asked about. A refresh
// between them can put the cursor on another row.
func TestUnsavedCopyIsForTheDocumentAskedAbout(t *testing.T) {
	// start presses keys and then y, with C in the list for a copy to open as.
	start := func(t *testing.T, keys ...string) *deskRun {
		d := newDesk(t)
		d.srv.nextID = "drafts.c"
		d.srv.docs["drafts.a"] = d.srv.rows["post"][0]
		d.srv.docs["drafts.b"] = d.srv.rows["post"][1]
		d.srv.docs["b"] = deskDoc("post", "b", "B published")
		d.srv.rows["post"] = append(d.srv.rows["post"], deskDoc("post", "drafts.c", "C"))
		d.refresh().editA().press(keys...).press("y")
		d.wantAsked()
		return d
	}
	// copied is what the server was asked to create, as "type title".
	copied := func(d *deskRun) string {
		d.srv.mu.Lock()
		defer d.srv.mu.Unlock()
		var out []string
		for _, w := range d.srv.writes {
			if c, ok := w["create"]; ok {
				out = append(out, fmt.Sprint(c["_type"], " ", c["title"]))
			}
		}
		return strings.Join(out, ", ")
	}

	for name, tc := range map[string]struct {
		keys []string         // to the row of the first y
		move func(d *deskRun) // puts another document under the cursor
		want string           // what a yes to the new question copies
	}{
		"another row": {
			keys: []string{"esc", "j"},
			move: func(d *deskRun) {
				rows := d.srv.rows["post"]
				d.srv.rows["post"] = []string{rows[2], rows[0]} // B gone, A in its place
			},
			want: "post A (copy)",
		},
		"the published row of the same document": {
			keys: []string{"esc", "j"},
			move: func(d *deskRun) {
				d.srv.rows["post"][1] = d.srv.docs["b"]
			},
			want: "post B published (copy)",
		},
		"the same id in another type": {
			keys: []string{"esc"},
			move: func(d *deskRun) {
				d.srv.rows["page"] = []string{deskDoc("page", "drafts.a", "A page")}
				d.m.path = []string{"page"}
			},
			want: "page A (copy)", // the test server finds a document by id alone
		},
	} {
		t.Run(name, func(t *testing.T) {
			again := func(t *testing.T) *deskRun {
				d := start(t, tc.keys...)
				tc.move(d)
				d.refresh().wait().press("y")
				if got := copied(d); got != "" {
					t.Fatalf("y copied %q, which it never asked about", got)
				}
				d.wantAsked()
				d.wantOpen("drafts.a")
				return d
			}
			again(t).wantSavedToA()

			d := again(t).wait().press("y")
			if got := copied(d); got != tc.want {
				t.Fatalf("copied %q, want %q after its own question", got, tc.want)
			}
		})
	}

	// The document asked about is still under the cursor: a refresh alone does
	// not take the question back.
	d := start(t, "esc", "j")
	rows := d.srv.rows["post"]
	d.srv.rows["post"] = []string{rows[1], rows[0], rows[2]}
	d.refresh().wait().press("y")
	if got := copied(d); got != "post B (copy)" {
		t.Fatalf("copied %q, want B", got)
	}
	d.wantOpen("drafts.c")
	d.wantNothingToSave()
}

// The question says which document y would copy, so a new target can be seen.
func TestUnsavedCopyQuestionNamesTheDocument(t *testing.T) {
	// ask presses y on B, whose title is given as the inside of a JSON string.
	ask := func(t *testing.T, title string) *deskRun {
		d := newDesk(t)
		d.srv.rows["post"][1] = strings.Replace(deskDoc("post", "drafts.b", "TITLE"), "TITLE", title, 1)
		d.refresh().editA().press("esc", "j", "y")
		d.wantAsked()
		return d
	}
	wantNamed := func(t *testing.T, d *deskRun, name string) {
		t.Helper()
		if want := "y again copies " + name + " without them"; !strings.Contains(d.m.status, want) {
			t.Fatalf("the question is %q, want %q in it", d.m.status, want)
		}
	}

	for name, tc := range map[string]struct{ title, want string }{
		"its title":        {"B", `"B"`},
		"a long title":     {strings.Repeat("ord ", 20), `"ord ord ord ord ord ord…"`},
		"no title":         {"  ", `"drafts.b"`},
		"after a failure":  {"B", `"B"`},
		"Norwegian titles": {"Blåbærøl", `"Blåbærøl"`},
	} {
		t.Run(name, func(t *testing.T) {
			d := ask(t, tc.title)
			if name == "after a failure" {
				d.srv.refuseWrites = true
				d.press("ctrl+s", "y")
				if !strings.Contains(d.m.status, "save failed") {
					t.Fatalf("setup: want the failed save in the question, got %q", d.m.status)
				}
			}
			wantNamed(t, d, tc.want)
		})
	}

	t.Run("nothing in a title steers the terminal", func(t *testing.T) {
		// Clear the screen, set the window title, new lines, right to left.
		d := ask(t, `B\u001b[2J\u001b]0;x\u0007\r\n\u009b2J\u202eC`)
		for _, r := range d.m.status {
			if !unicode.IsPrint(r) {
				t.Fatalf("the question holds %U: %q", r, d.m.status)
			}
		}
		if !strings.Contains(d.m.status, `copies "B`) {
			t.Errorf("the question must still name B, got %q", d.m.status)
		}
	})

	t.Run("a new target has a new name", func(t *testing.T) {
		d := ask(t, "B")
		wantNamed(t, d, `"B"`)
		d.srv.rows["post"] = d.srv.rows["post"][:1] // B gone, only A remains
		d.refresh().wait().press("y")
		wantNamed(t, d, `"A!"`)
		if n := d.wrote("create"); n != 0 {
			t.Fatalf("%d documents created before the answer", n)
		}
	})
}

func TestUnsavedDiscardDraft(t *testing.T) {
	start := func(t *testing.T) *deskRun {
		d := newDesk(t)
		d.srv.docs["a"] = deskDoc("post", "a", "A published")
		d.srv.docs["b"] = deskDoc("post", "b", "B published")
		return d.editA()
	}

	// B's draft goes; A stays open with its edits.
	d := start(t).press("esc", "j", "R")
	d.srv.rows["post"][1] = deskDoc("post", "b", "B published")
	d.wait().press("R")
	if n := d.wrote("discardDraft"); n != 1 {
		t.Fatalf("%d drafts discarded, want B's", n)
	}
	d.wantOpen("drafts.a")
	d.wantSavedToA()

	// A's own draft: the question names the unsaved edits, a queued press does
	// not confirm, and the published version opens without them.
	d = start(t).press("R")
	d.wantAsked()
	d.press("R")
	if n := d.wrote("discardDraft"); n != 0 {
		t.Fatal("a queued R discarded the draft and the unsaved edits")
	}
	d.srv.rows["post"][0] = deskDoc("post", "a", "A published")
	d.wait().press("R")
	d.wantOpen("a")
	if got := d.m.getFieldValue("title"); got != "A published" {
		t.Errorf("title = %q, want the published one", got)
	}
	d.wantNothingToSave()
}

func TestUnsavedDeleteOfAnotherKeepsTheEdits(t *testing.T) {
	d := newDesk(t).editA().press("esc", "j", "D")
	d.srv.rows["post"] = d.srv.rows["post"][:1]
	d.press("D")
	d.wantOpen("drafts.a")
	d.wantSavedToA()
}

// esc walks back towards the list, and one more would close the document. It
// asks there, but it never answers: another key does.
func TestUnsavedEscNeverConfirms(t *testing.T) {
	for _, back := range []string{"esc", "backspace", "h", "left"} {
		d := newDesk(t).editA()
		for i := 0; i < 4; i++ {
			d.press(back)
		}
		for i := 0; i < 4; i++ {
			d.wait().press(back)
		}
		d.wantOpen("drafts.a")
		d.wantSavedToA()
	}

	d := newDesk(t).editA().press("esc", "esc")
	d.wantAsked()
	if !strings.Contains(d.m.status, "X ") {
		t.Fatalf("the question must name the key that leaves, got %q", d.m.status)
	}
	d.press("X")
	d.wantOpen("drafts.a")
	d.wait().press("X")
	d.wantOpen("")
	if len(d.m.path) != 0 {
		t.Errorf("path = %v, want the root", d.m.path)
	}
	d.wantNothingToSave()
}

// ctrl+s in the scope selector switches project. It asks, and only enter
// answers: a second ctrl+s is a hand trying to save.
func TestUnsavedScopeSwitchAsks(t *testing.T) {
	start := func(t *testing.T) *deskRun {
		d := newDesk(t).editA().press("s")
		if !d.m.selector.active || d.m.selector.stage != stageManual {
			t.Fatalf("setup: want manual entry, got stage %v", d.m.selector.stage)
		}
		d.m.focusSelectorField(selFieldDataset)
		return d.press("-two")
	}
	for _, key := range []string{"enter", "ctrl+s"} {
		d := start(t).press(key)
		if !strings.Contains(d.m.selector.err, "unsaved") || strings.Contains(d.m.selector.err, "ctrl+s saves") {
			t.Fatalf("%s: the selector must ask, and not promise that ctrl+s saves: %q", key, d.m.selector.err)
		}
		d.wait().press("ctrl+s")
		if d.m.ds.Dataset != "production" || d.srv.schemaLoads != 0 {
			t.Fatalf("%s, ctrl+s switched to %q", key, d.m.ds.Dataset)
		}
		d.press("esc")
		d.wantOpen("drafts.a")
		d.wantSavedToA()

		d = start(t).press(key).wait().press("enter")
		if d.m.ds.Dataset != "production-two" || d.m.selector.active {
			t.Fatalf("%s, enter must switch: dataset %q, error %q", key, d.m.ds.Dataset, d.m.selector.err)
		}
		d.wantNothingToSave()
	}

	// The project cannot be loaded: nothing is dropped.
	d := start(t).press("enter")
	d.srv.refuseReads = true
	d.wait().press("enter")
	if !strings.Contains(d.m.selector.err, "load failed") {
		t.Fatalf("want the load error, got %q", d.m.selector.err)
	}
	d.press("esc")
	d.wantOpen("drafts.a")
	d.wantSavedToA()
}

func TestUnsavedMarkedDocumentIsNotPublished(t *testing.T) {
	d := newDesk(t).editA().press("esc", "space", "ctrl+p")
	if n := d.wrote("publish"); n != 0 {
		t.Fatal("A was published without its unsaved edits")
	}
	if !strings.Contains(d.m.status, "save first") || len(d.m.marked) != 1 {
		t.Errorf("want a refusal that keeps the mark, got %q and %v", d.m.status, d.m.marked)
	}
	// Marking only B is fine.
	d = newDesk(t).editA().press("esc", "j", "space", "ctrl+p")
	if n := d.wrote("publish"); n != 1 {
		t.Fatalf("%d documents published, want B", n)
	}
	d.wantOpen("drafts.a")
	d.wantSavedToA()
}

// A paper with blocks is read-only, and its q is an exit of its own. Its form
// can hold an edit from before the blocks arrived.
func TestUnsavedPaperViewAsks(t *testing.T) {
	start := func(t *testing.T) *deskRun {
		d := newDesk(t)
		d.srv.rows["paper"] = []string{deskDoc("paper", "drafts.r", "R")}
		d.m.path = []string{"paper"}
		d.m.rebuildPanes()
		d.press("enter", "enter", "!", "enter")
		d.srv.rows["paper"] = []string{deskDoc("paper", "drafts.r", "R",
			`,"blocks":[{"type":"paragraph","id":"p1","text":"Hello"}]`)}
		d.refresh()
		if !d.m.isCurrentPaper() {
			t.Fatal("setup: want the paper view")
		}
		return d
	}
	d := start(t).press("q")
	d.wantAsked()
	d.press("ctrl+s")
	if ps := d.patches(); len(ps) != 1 || ps[0]["id"] != "drafts.r" {
		t.Fatalf("server got %v, want the paper's own title", ps)
	}
	if d = start(t).press("ctrl+c").wait().press("ctrl+c"); !d.quit {
		t.Fatal("the second press must quit")
	}
}

// "Unsaved" means that something would be lost.
func TestUnsavedMeansChanged(t *testing.T) {
	long := strings.Repeat("ord ", 200)
	for name, keys := range map[string][]string{
		"space on a text field":        {"enter", "space"},
		"enter without a change":       {"enter", "enter", "enter"},
		"a long value left alone":      {"enter", "j", "enter", "ctrl+s"},
		"a list left alone":            {"enter", "j", "j", "j", "j", "enter", "ctrl+s"},
		"a choice switched there back": {"enter", "j", "j", "space", "space"},
		"a word typed and removed":     {"enter", "enter", "!", "enter", "enter", "backspace", "enter"},
	} {
		t.Run(name, func(t *testing.T) {
			d := newDesk(t)
			d.srv.rows["post"][0] = deskDoc("post", "drafts.a", "A",
				fmt.Sprintf(`,"body":%q,"featured":true,"tags":["one","two"]`, long))
			d.refresh().press(keys...)
			if d.m.editing {
				t.Fatal("setup: the field is still open")
			}
			d.wantNothingToSave()
			if d.press("q"); !d.quit {
				t.Errorf("q must not ask when nothing changed, got %q", d.m.status)
			}
		})
	}
}

// Somebody else saves while A has unsaved edits or an open field.
func TestUnsavedRefreshKeepsTheDocumentOpen(t *testing.T) {
	t.Run("A has left the list", func(t *testing.T) {
		d := newDesk(t).editA()
		d.srv.rows["post"] = d.srv.rows["post"][1:]
		d.refresh()
		d.wantOpen("drafts.a")
		d.wantSavedToA()
	})
	t.Run("the list cannot be read", func(t *testing.T) {
		d := newDesk(t).editA()
		d.srv.refuseReads = true
		d.refresh()
		d.wantOpen("drafts.a")
		d.wantSavedToA()
	})
	// A is in no open list.
	t.Run("a half typed word in a search hit", func(t *testing.T) {
		d := newDesk(t)
		d.m.path = nil
		d.m.rebuildPanes()
		d.m.focus = focusState{Target: FocusPane, PaneIndex: 0}
		d.srv.hits = []string{deskDoc("post", "drafts.a", "A")}
		d.press("/", "a", "enter", "enter", "enter").refresh().press("!", "enter")
		d.wantOpen("drafts.a")
		d.wantSavedToA()
	})
	t.Run("the reference picker", func(t *testing.T) {
		d := newDesk(t)
		d.press("enter", "j", "j", "j", "enter")
		if !d.m.refPicker.active {
			t.Fatal("setup: want the reference picker")
		}
		d.srv.rows["post"] = d.srv.rows["post"][1:]
		d.refresh().press("enter", "ctrl+s")
		ps := d.patches()
		if len(ps) != 1 || ps[0]["id"] != "drafts.a" || ps[0]["set"].(map[string]any)["author"] != "ann" {
			t.Fatalf("server got %v, want the picked author on drafts.a", ps)
		}
	})
}

// Saving a published document gives it a draft under a new id. The editor
// follows it there.
func TestUnsavedSaveOfPublishedDocumentStaysOpen(t *testing.T) {
	d := newDesk(t)
	d.srv.rows["post"][0] = deskDoc("post", "a", "A")
	d.srv.onPatch = func(s *deskServer, id string) {
		s.rows["post"][0] = deskDoc("post", "drafts.a", "A!")
	}
	d.refresh().editA().press("ctrl+s", "enter", "?")
	d.refresh().press("?", "enter")
	d.wantOpen("drafts.a")
	d.press("ctrl+s")
	ps := d.patches()
	if len(ps) != 2 || ps[1]["id"] != "drafts.a" || ps[1]["set"].(map[string]any)["title"] != "A!??" {
		t.Fatalf("server got %v, want the second edit on the draft", ps)
	}
}

// A refresh brings the other person's words under the unsaved ones, and
// dropping the edits shows theirs, not the ones from before.
func TestUnsavedDropShowsTheRefreshedWords(t *testing.T) {
	d := newDesk(t).editA()
	d.srv.rows["post"][0] = deskDoc("post", "drafts.a", "A from Ann", `,"body":"Ann's body"`)
	d.refresh()
	if got := d.m.getFieldValue("title"); got != "A!" {
		t.Fatalf("title = %q after the refresh, want the unsaved one", got)
	}
	d.press("esc", "j", "enter").wait().press("enter", "esc", "k", "enter")
	d.wantOpen("drafts.a")
	if got := d.m.getFieldValue("title") + " / " + d.m.getFieldValue("body"); got != "A from Ann / Ann's body" {
		t.Errorf("A shows %q, want what Ann saved", got)
	}
}

// The last guard: a way out that nobody thought of still cannot write A's
// words to B.
func TestUnsavedSaveRefusesAnotherDocument(t *testing.T) {
	d := newDesk(t).editA()
	d.m.selectedDoc = d.m.panes[1].Items[1].Doc
	d.press("ctrl+s")
	if ps := d.patches(); len(ps) != 0 {
		t.Fatalf("server got %v: A's words on B", ps)
	}
	if !d.m.statusErr || !strings.Contains(d.m.status, "post a") {
		t.Errorf("the refusal must name the document, got %q", d.m.status)
	}
}
