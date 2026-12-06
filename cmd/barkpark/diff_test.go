package main

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/FRIKKern/barkpark/internal/apiclient"
)

// Diff-view pins (TUI long-tail, 2026-06-11): buildDiffLines compares the
// editor's dirty-aware values to the published twin per schema field;
// renderDiffView windows the rows through diffScroll.

func diffModel() model {
	return model{
		selectedDoc: &Doc{
			ID:     "drafts.p1",
			Title:  "New Title",
			Status: "draft",
			Values: map[string]string{"category": "Tech", "author": "Knut"},
		},
		editorSchema: &apiclient.Schema{
			Name: "post",
			Fields: []Field{
				{Name: "title", Title: "Title", Type: FieldString},
				{Name: "category", Title: "Category", Type: FieldString},
				{Name: "author", Title: "Author", Type: FieldString},
			},
		},
		width:  100,
		height: 40,
	}
}

func TestBuildDiffLinesChangedAndUnchanged(t *testing.T) {
	m := diffModel()
	pub := Doc{
		ID:     "p1",
		Title:  "Old Title",
		Status: "published",
		Values: map[string]string{"category": "Tech", "author": "Ibsen"},
	}

	out := strings.Join(m.buildDiffLines(&pub), "\n")

	// Changed fields show published as `-` and draft as `+`.
	for _, want := range []string{"- Old Title", "+ New Title", "- Ibsen", "+ Knut"} {
		if !strings.Contains(out, want) {
			t.Errorf("diff missing %q in:\n%s", want, out)
		}
	}
	// Unchanged category collapses to the count line, not a -/+ pair.
	if strings.Contains(out, "- Tech") || strings.Contains(out, "+ Tech") {
		t.Errorf("unchanged field must not diff:\n%s", out)
	}
	if !strings.Contains(out, "1 field(s) unchanged") {
		t.Errorf("unchanged count missing in:\n%s", out)
	}
}

func TestBuildDiffLinesDirtyAwareAndEmptyMarkers(t *testing.T) {
	m := diffModel()
	// An unsaved edit must diff as the draft side (what ctrl+s then ctrl+p ships).
	m.dirtyValues = map[string]string{"author": ""}
	pub := Doc{ID: "p1", Title: "New Title", Values: map[string]string{"category": "Tech", "author": "Ibsen"}}

	out := strings.Join(m.buildDiffLines(&pub), "\n")
	if !strings.Contains(out, "- Ibsen") || !strings.Contains(out, "+ (empty)") {
		t.Errorf("cleared dirty value should diff to (empty), got:\n%s", out)
	}
}

// A long text with one changed line shows that line only: one - row, one +
// row and a dim note counting the lines both sides share.
func TestBuildDiffLinesLongTextShowsOnlyChangedLines(t *testing.T) {
	var pubLines, draftLines []string
	for i := 0; i < 50; i++ {
		pubLines = append(pubLines, fmt.Sprintf("line %02d", i))
		draftLines = append(draftLines, fmt.Sprintf("line %02d", i))
	}
	draftLines[25] = "line 25 edited"
	m := model{
		selectedDoc: &Doc{ID: "drafts.p1", Values: map[string]string{"body": strings.Join(draftLines, "\n")}},
		editorSchema: &apiclient.Schema{Name: "post", Fields: []Field{
			{Name: "body", Title: "Body", Type: FieldText},
		}},
	}
	pub := Doc{ID: "p1", Values: map[string]string{"body": strings.Join(pubLines, "\n")}}

	var minus, plus, notes []string
	for _, ln := range m.buildDiffLines(&pub) {
		switch {
		case strings.HasPrefix(ln, "- "):
			minus = append(minus, ln)
		case strings.HasPrefix(ln, "+ "):
			plus = append(plus, ln)
		case strings.Contains(ln, "the same"):
			notes = append(notes, ln)
		}
		if strings.Contains(ln, "line 10") {
			t.Errorf("an unchanged line must not print: %q", ln)
		}
	}
	if len(minus) != 1 || !strings.Contains(minus[0], "line 25") {
		t.Errorf("want one - row for line 25, got %q", minus)
	}
	if len(plus) != 1 || !strings.Contains(plus[0], "line 25 edited") {
		t.Errorf("want one + row for the edited line, got %q", plus)
	}
	if len(notes) != 1 || !strings.Contains(notes[0], "49 line(s) the same") {
		t.Errorf("want one note counting 49 lines the same, got %q", notes)
	}
}

func TestBuildDiffLinesIdentical(t *testing.T) {
	m := diffModel()
	pub := Doc{ID: "p1", Title: "New Title", Values: map[string]string{"category": "Tech", "author": "Knut"}}
	out := strings.Join(m.buildDiffLines(&pub), "\n")
	if !strings.Contains(out, "identical") {
		t.Errorf("identical docs should say so, got:\n%s", out)
	}
}

// The name row compares the published and draft NAME, not their titles: an
// author renamed in Studio keeps its old title on both sides.
func TestBuildDiffLinesNameComparesNames(t *testing.T) {
	m := model{
		selectedDoc: &Doc{ID: "drafts.a1", Title: "Same", Values: map[string]string{"name": "Draft Name"}},
		editorSchema: &apiclient.Schema{Name: "author", Fields: []Field{
			{Name: "name", Title: "Name", Type: FieldString},
		}},
	}
	pub := Doc{ID: "a1", Title: "Same", Values: map[string]string{"name": "Published Name"}}
	out := strings.Join(m.buildDiffLines(&pub), "\n")
	for _, want := range []string{"- Published Name", "+ Draft Name"} {
		if !strings.Contains(out, want) {
			t.Errorf("name diff missing %q in:\n%s", want, out)
		}
	}
}

func TestOpenDiffViewGuards(t *testing.T) {
	// Published doc → no modal, status explains (no fetch needed).
	m := diffModel()
	m.selectedDoc.ID = "p1"
	m.openDiffView()
	if m.diffOpen {
		t.Error("diff must not open on a published doc")
	}
	if !strings.Contains(m.status, "published doc") {
		t.Errorf("status should explain, got %q", m.status)
	}

	// Draft whose twin 404s → no modal, "never published" status.
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusNotFound)
	}))
	defer srv.Close()

	m = diffModel()
	m.ds = apiclient.New(apiclient.Config{BaseURL: srv.URL, Token: "t"})
	m.openDiffView()
	if m.diffOpen {
		t.Error("diff must not open without a published twin")
	}
	if !strings.Contains(m.status, "never published") {
		t.Errorf("status should explain, got %q", m.status)
	}

	// Draft with a real twin → modal opens with diff rows.
	srv2 := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte(`{"result":{"_id":"p1","_type":"post","title":"Old Title","status":"published","category":"Tech","author":"Knut"}}`))
	}))
	defer srv2.Close()

	m = diffModel()
	m.ds = apiclient.New(apiclient.Config{BaseURL: srv2.URL, Token: "t"})
	m.openDiffView()
	if !m.diffOpen {
		t.Fatalf("diff should open for a draft with a twin (status %q)", m.status)
	}
	joined := strings.Join(m.diffLines, "\n")
	if !strings.Contains(joined, "- Old Title") || !strings.Contains(joined, "+ New Title") {
		t.Errorf("diff lines missing title change:\n%s", joined)
	}
}

// TestDiffTwinStatusMessageDistinguishesNotFoundFromUnreachable pins the
// timeout-vs-not-found fix: a 5s timeout on the published-twin probe used to
// render the SAME "never published" copy as a genuine 404, wrongly asserting
// the twin is absent. NotFound and Unreachable must render distinct copy, and
// NotFound must stay byte-identical to today's message.
func TestDiffTwinStatusMessageDistinguishesNotFoundFromUnreachable(t *testing.T) {
	notFound, notFoundErr := diffTwinStatusMessage(apiclient.DocReadNotFound)
	unreachable, unreachableErr := diffTwinStatusMessage(apiclient.DocReadUnreachable)

	if notFound == unreachable {
		t.Fatalf("NotFound and Unreachable must render distinct copy, both got %q", notFound)
	}
	if notFound != "never published — every field is new" {
		t.Errorf("NotFound copy must stay byte-identical to today's, got %q", notFound)
	}
	if notFoundErr {
		t.Error("NotFound is a neutral info line, not an error")
	}
	if strings.Contains(unreachable, "never published") {
		t.Errorf("Unreachable must not assert the twin is absent, got %q", unreachable)
	}
	if !unreachableErr {
		t.Error("Unreachable is a real failure and should render as an error")
	}
}

// TestOpenDiffViewUnreachableTwinDoesNotClaimNeverPublished is the fails-
// before-fix case: an unreachable published-twin probe (transport error, not
// a 404) must not open the modal AND must not say "never published" — that
// copy is reserved for a genuine 404.
func TestOpenDiffViewUnreachableTwinDoesNotClaimNeverPublished(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {}))
	srv.Close() // closed before use: any request now hits connection-refused

	m := diffModel()
	m.ds = apiclient.New(apiclient.Config{BaseURL: srv.URL, Token: "t"})
	m.openDiffView()

	if m.diffOpen {
		t.Error("diff must not open when the twin probe is unreachable")
	}
	if strings.Contains(m.status, "never published") {
		t.Errorf("unreachable probe must not claim never published, got %q", m.status)
	}
	if !m.statusErr {
		t.Errorf("unreachable probe should render as an error status, got statusErr=%v msg=%q", m.statusErr, m.status)
	}
}

func TestRenderDiffViewWindowsAndScrolls(t *testing.T) {
	m := diffModel()
	m.diffOpen = true
	for i := 0; i < 60; i++ {
		m.diffLines = append(m.diffLines, fmt.Sprintf("row-%02d", i))
	}

	out := m.renderDiffView(100, 30)
	if !strings.Contains(out, "Diff: New Title") {
		t.Errorf("diff header missing:\n%s", out)
	}
	if !strings.Contains(out, "more") {
		t.Errorf("overflow indicator missing for 60 rows in a 30-high view:\n%s", out)
	}

	// Scrolled past the end (G/end lets diffScroll reach len-1): the window start
	// must clamp to len-maxRows so a full page renders, not a single trailing line.
	m.diffScroll = len(m.diffLines) - 1
	out = m.renderDiffView(100, 30)
	if strings.Contains(out, "more") {
		t.Errorf("scrolled-to-end view must not claim more rows:\n%s", out)
	}
	// height 30 → maxRows = maxInt(30-9, 3) = 21; the last 21 rows must all show.
	maxRows := maxInt(30-9, 3)
	for i := len(m.diffLines) - maxRows; i < len(m.diffLines); i++ {
		want := fmt.Sprintf("row-%02d", i)
		if !strings.Contains(out, want) {
			t.Errorf("clamped end window missing %q (expected a full page, not one line):\n%s", want, out)
		}
	}
}

// TestDiffScrollNeverOverclamps is the drift guard for the over-clamp bug:
// down/j and G must never push diffScroll past the render window's max, and one
// k from the bottom must immediately move the rendered window (no dead presses).
func TestDiffScrollNeverOverclamps(t *testing.T) {
	base := diffModel()
	base.diffOpen = true
	for i := 0; i < 60; i++ {
		base.diffLines = append(base.diffLines, fmt.Sprintf("row-%02d", i))
	}

	for _, height := range []int{12, 20, 30, 44} {
		m := base
		m.height = height
		max := m.diffMaxScroll(m.paneHeight())

		// Mash j well past the end.
		for i := 0; i < len(m.diffLines)+5; i++ {
			next, _ := m.handleDiffKey(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune{'j'}})
			m = next.(model)
		}
		if m.diffScroll != max {
			t.Errorf("height %d: j to the end should land on max (%d), got %d", height, max, m.diffScroll)
		}

		// G lands on the same bound, never past it.
		gm, _ := m.handleDiffKey(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune{'G'}})
		m = gm.(model)
		if m.diffScroll != max {
			t.Errorf("height %d: G should land on max (%d), got %d", height, max, m.diffScroll)
		}

		// Render at paneHeight — the height the production render path receives —
		// so the handler bound and the render clamp agree. One k must move it.
		ph := m.paneHeight()
		before := m.renderDiffView(120, ph)
		km, _ := m.handleDiffKey(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune{'k'}})
		m = km.(model)
		after := m.renderDiffView(120, ph)
		if max > 0 && before == after {
			t.Errorf("height %d: one k from the bottom should change the window", height)
		}
	}
}
