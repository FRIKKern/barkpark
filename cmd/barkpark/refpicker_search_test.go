package main

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"unicode/utf8"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/FRIKKern/barkpark/internal/apiclient"
)

// TUI parity pins for gaps 5+6:
//   - reference picker: enter on a focused reference field opens the modal;
//     enter on a row stores the BARE published id (drafts. prefix stripped —
//     the Studio select-ref wire format, Content.published_id) in dirtyValues;
//     the "(clear)" row stores "" (the Studio clear-ref); ctrl+s patches that
//     exact value. The field renders the referenced doc's TITLE + dim id.
//   - search: `/` on a focused pane opens the help-bar query prompt; enter
//     hits GET /w/…/p/…/v1/data/search/<dataset>?q=…&limit=20 (top-level
//     "documents" response); hits render in a transient modal; enter drills
//     into the hit's editor (type from _type); esc dismisses untouched; empty
//     results → status "no matches".
//   - pure-render: pane help bars hint "/ search"; the reference field shows
//     the resolved title.

const (
	postWithRefJSON = `{"_id":"drafts.post-9","_type":"post","_draft":true,
		"title":"Refer","author":"author-1","_updatedAt":"2026-06-09T10:00:00Z"}`
	authorDocsJSON = `[{"_id":"drafts.author-1","_type":"author","_draft":true,
		"title":"Alice","_updatedAt":"2026-06-09T09:00:00Z"},
		{"_id":"author-2","_type":"author","_draft":false,
		"title":"Bob","_updatedAt":"2026-06-08T09:00:00Z"}]`
	searchHitJSON = `{"_id":"post-7","_type":"post","_draft":false,
		"title":"Hello World","_updatedAt":"2026-06-09T10:00:00Z"}`
)

// refServer serves the post doc-list, the author candidates, and captures
// mutate bodies — the three endpoints the reference-picker path touches.
func refServer(mutates *[][]byte) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		switch {
		case strings.Contains(r.URL.Path, "/v1/data/mutate/"):
			b, _ := io.ReadAll(r.Body)
			*mutates = append(*mutates, b)
			w.WriteHeader(http.StatusOK)
			_, _ = w.Write([]byte(`{"transactionId":"t1","results":[{"id":"drafts.post-9","operation":"update"}]}`))
		case strings.Contains(r.URL.Path, "/v1/data/query/production/post"):
			w.WriteHeader(http.StatusOK)
			_, _ = w.Write([]byte(`{"result":{"documents":[` + postWithRefJSON + `]}}`))
		case strings.Contains(r.URL.Path, "/v1/data/query/production/author"):
			w.WriteHeader(http.StatusOK)
			_, _ = w.Write([]byte(`{"result":{"documents":` + authorDocsJSON + `}}`))
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}
}

// refModel builds a model whose post schema carries a reference field
// (refType author) as field 0, focused on the post doc-list pane.
func refModel(t *testing.T, srvURL string) model {
	t.Helper()
	prevSchemas, prevRoot := schemas, rootStructure
	t.Cleanup(func() { schemas, rootStructure = prevSchemas, prevRoot })
	schemas = []Schema{
		{Name: "post", Title: "Posts", Icon: "📄", Fields: []Field{
			{Name: "author", Title: "Author", Type: FieldReference, RefType: "author"},
		}},
		{Name: "author", Title: "Authors", Icon: "👤"},
	}
	initRootStructure()

	m := model{
		ds:     apiclient.New(apiclient.Config{BaseURL: srvURL, Token: "t"}),
		width:  120,
		height: 40,
		path:   []string{"post"},
	}
	m.rebuildPanes()
	if len(m.panes) != 2 || !m.panes[1].IsDocList {
		t.Fatalf("setup: want a doc-list pane at index 1, got %d panes", len(m.panes))
	}
	m.focus = focusState{Target: FocusPane, PaneIndex: 1}
	return m
}

func parsePatchBody(t *testing.T, captured []byte) (id, typeName string, set map[string]any) {
	t.Helper()
	var body struct {
		Mutations []struct {
			Patch struct {
				ID   string         `json:"id"`
				Type string         `json:"type"`
				Set  map[string]any `json:"set"`
			} `json:"patch"`
		} `json:"mutations"`
	}
	if err := json.Unmarshal(captured, &body); err != nil {
		t.Fatalf("parse captured mutate body: %v", err)
	}
	if len(body.Mutations) != 1 {
		t.Fatalf("want 1 mutation, got %d", len(body.Mutations))
	}
	p := body.Mutations[0].Patch
	return p.ID, p.Type, p.Set
}

// ─── Reference picker ────────────────────────────────────────────────────────

func TestRefPickerStoresBarePublishedID(t *testing.T) {
	var mutates [][]byte
	srv := httptest.NewServer(refServer(&mutates))
	defer srv.Close()

	m := refModel(t, srv.URL)
	m = press(t, m, "enter") // drill into the doc's editor (fieldCursor 0 = author)
	if !m.showEditor || m.focus.Target != FocusEditor {
		t.Fatalf("setup: want editor focus, got showEditor=%v focus=%v", m.showEditor, m.focus.Target)
	}

	// Enter on the focused reference field opens the picker, NOT a text input.
	m = press(t, m, "enter")
	if !m.refPicker.active || m.editing {
		t.Fatalf("enter on a reference field must open the picker: active=%v editing=%v",
			m.refPicker.active, m.editing)
	}
	if len(m.refPicker.items) != 2 {
		t.Fatalf("picker must list the 2 author docs, got %d", len(m.refPicker.items))
	}
	// Cursor starts on the CURRENT value's row (author-1 → row 1, after "(clear)").
	if m.refPicker.cursor != 1 {
		t.Errorf("cursor = %d, want 1 (the row of the current value author-1)", m.refPicker.cursor)
	}

	// j → Bob (author-2, listed as the bare published id), enter selects.
	m = press(t, m, "j")
	m = press(t, m, "enter")
	if m.refPicker.active {
		t.Error("picker must close on select")
	}
	if !m.dirty || m.dirtyValues["author"] != "author-2" {
		t.Fatalf("dirtyValues[author] = %q (dirty=%v), want the BARE published id author-2",
			m.dirtyValues["author"], m.dirty)
	}

	// ctrl+s patches EXACTLY that value — the Studio select-ref wire format.
	mm, _ := m.handleKey(tea.KeyMsg{Type: tea.KeyCtrlS})
	m = mm.(model)
	if len(mutates) != 1 {
		t.Fatalf("want 1 mutate, got %d", len(mutates))
	}
	id, typeName, set := parsePatchBody(t, mutates[0])
	if id != "drafts.post-9" || typeName != "post" {
		t.Errorf("patch target = {%q %q}, want drafts.post-9/post", id, typeName)
	}
	if set["author"] != "author-2" {
		t.Errorf("patch set.author = %v, want author-2", set["author"])
	}
	if m.statusErr || m.status != "saved" {
		t.Errorf("status = (%q, err=%v), want saved", m.status, m.statusErr)
	}
}

func TestRefPickerClearRowClearsValue(t *testing.T) {
	var mutates [][]byte
	srv := httptest.NewServer(refServer(&mutates))
	defer srv.Close()

	m := refModel(t, srv.URL)
	m = press(t, m, "enter") // editor
	m = press(t, m, "enter") // picker, cursor on row 1 (current value)
	m = press(t, m, "k")     // up to the "(clear)" row
	if m.refPicker.cursor != 0 {
		t.Fatalf("cursor = %d, want 0 (the clear row)", m.refPicker.cursor)
	}
	m = press(t, m, "enter")

	if val, ok := m.dirtyValues["author"]; !ok || val != "" {
		t.Fatalf("clear must store the empty string (Studio clear-ref), got %q ok=%v", val, ok)
	}
	mm, _ := m.handleKey(tea.KeyMsg{Type: tea.KeyCtrlS})
	m = mm.(model)
	_, _, set := parsePatchBody(t, mutates[0])
	if set["author"] != "" {
		t.Errorf("patch set.author = %v, want the empty string", set["author"])
	}
}

func TestRefPickerEscCancelsUntouched(t *testing.T) {
	var mutates [][]byte
	srv := httptest.NewServer(refServer(&mutates))
	defer srv.Close()

	m := refModel(t, srv.URL)
	m = press(t, m, "enter")
	m = press(t, m, "enter")
	m = press(t, m, "j")
	m = press(t, m, "esc")

	if m.refPicker.active {
		t.Error("esc must close the picker")
	}
	if m.dirty || len(m.dirtyValues) != 0 {
		t.Errorf("esc must not touch the doc: dirty=%v values=%v", m.dirty, m.dirtyValues)
	}
	if len(mutates) != 0 {
		t.Errorf("esc must send nothing, got %d mutate(s)", len(mutates))
	}
}

// Pure-render pin: the reference field resolves the stored id to the
// referenced doc's TITLE (cached on editor open) with the id dim beside it.
func TestReferenceFieldRendersResolvedTitle(t *testing.T) {
	var mutates [][]byte
	srv := httptest.NewServer(refServer(&mutates))
	defer srv.Close()

	m := refModel(t, srv.URL)
	m = press(t, m, "enter") // drill in — cacheRefTitlesFor resolves author-1 → Alice

	out := m.buildEditorContent(80)
	if !strings.Contains(out, "Alice") {
		t.Errorf("reference field must render the resolved TITLE:\n%s", out)
	}
	if !strings.Contains(out, "author-1") {
		t.Errorf("reference field must keep the id beside the title:\n%s", out)
	}
}

// ─── Search ──────────────────────────────────────────────────────────────────

// searchServer captures the search request and serves the given documents
// payload; the post query endpoint backs the doc-list pane.
func searchServer(docsJSON string, gotPath *string, gotQuery *url.Values) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		switch {
		case strings.Contains(r.URL.Path, "/v1/data/search/"):
			*gotPath = r.URL.Path
			*gotQuery = r.URL.Query()
			w.WriteHeader(http.StatusOK)
			_, _ = w.Write([]byte(`{"documents":` + docsJSON + `,"count":1,"query":"hello","ms":1}`))
		case strings.Contains(r.URL.Path, "/v1/data/query/"):
			w.WriteHeader(http.StatusOK)
			_, _ = w.Write([]byte(`{"result":{"documents":[]}}`))
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}
}

// searchModel builds a model on the root structure pane with a post schema,
// drafts perspective (the TUI default) pinned so the param is assertable.
func searchModel(t *testing.T, srvURL string) model {
	t.Helper()
	prevSchemas, prevRoot := schemas, rootStructure
	t.Cleanup(func() { schemas, rootStructure = prevSchemas, prevRoot })
	schemas = []Schema{{Name: "post", Title: "Posts", Icon: "📄"}}
	initRootStructure()

	m := model{
		ds: apiclient.New(apiclient.Config{
			BaseURL: srvURL, Token: "t", Perspective: "drafts",
		}),
		width:  120,
		height: 40,
	}
	m.rebuildPanes()
	m.focus = focusState{Target: FocusPane, PaneIndex: 0}
	return m
}

func TestSearchHitsScopedPathWithParams(t *testing.T) {
	var gotPath string
	var gotQuery url.Values
	srv := httptest.NewServer(searchServer("["+searchHitJSON+"]", &gotPath, &gotQuery))
	defer srv.Close()

	m := searchModel(t, srv.URL)
	m = press(t, m, "/")
	if !m.searching {
		t.Fatal("/ on a focused pane must open the search prompt")
	}
	if bar := m.renderHelpBar(); !strings.Contains(bar, "Search:") {
		t.Errorf("help bar must show the search prompt:\n%s", bar)
	}

	m.textInput.SetValue("hello")
	m = press(t, m, "enter")

	if gotPath != "/w/default/p/default/v1/data/search/production" {
		t.Errorf("search path = %q, want the scoped /w/default/p/default/v1/data/search/production", gotPath)
	}
	if gotQuery.Get("q") != "hello" || gotQuery.Get("limit") != "20" {
		t.Errorf("search params = %v, want q=hello limit=20", gotQuery)
	}
	// The TUI's drafts client asks search for raw and overlays the twins:
	// search's own `drafts` is drafts-only, so it never found published
	// content (task-14bded0bdeacb661).
	if gotQuery.Get("perspective") != "raw" {
		t.Errorf("perspective = %q, want raw (the drafts client's overlay source)", gotQuery.Get("perspective"))
	}
	if !m.searchOpen || len(m.searchHits) != 1 {
		t.Fatalf("results modal must open with 1 hit, got open=%v hits=%d", m.searchOpen, len(m.searchHits))
	}

	// Results render: title + type badge.
	out := m.renderSearchResults(120, 36)
	if !strings.Contains(out, "Hello World") || !strings.Contains(out, "[post]") {
		t.Errorf("results must render title + type:\n%s", out)
	}
}

func TestSearchDrillOpensHitEditor(t *testing.T) {
	var gotPath string
	var gotQuery url.Values
	srv := httptest.NewServer(searchServer("["+searchHitJSON+"]", &gotPath, &gotQuery))
	defer srv.Close()

	m := searchModel(t, srv.URL)
	m = press(t, m, "/")
	m.textInput.SetValue("hello")
	m = press(t, m, "enter")
	m = press(t, m, "enter") // drill into the highlighted hit

	if m.searchOpen {
		t.Error("modal must dismiss on drill")
	}
	if !m.showEditor || m.focus.Target != FocusEditor {
		t.Errorf("drill must open the editor: showEditor=%v focus=%v", m.showEditor, m.focus.Target)
	}
	if m.selectedDoc == nil || m.selectedDoc.ID != "post-7" {
		t.Fatalf("selectedDoc = %+v, want the hit post-7", m.selectedDoc)
	}
	// Type resolved from the hit's _type, not from any pane context.
	if m.editorSchema == nil || m.editorSchema.Name != "post" {
		t.Errorf("editorSchema = %+v, want post (resolved from _type)", m.editorSchema)
	}
}

func TestSearchEscDismissesBackToPaneState(t *testing.T) {
	var gotPath string
	var gotQuery url.Values
	srv := httptest.NewServer(searchServer("["+searchHitJSON+"]", &gotPath, &gotQuery))
	defer srv.Close()

	m := searchModel(t, srv.URL)
	prevFocus := m.focus
	m = press(t, m, "/")
	m.textInput.SetValue("hello")
	m = press(t, m, "enter")
	m = press(t, m, "esc")

	if m.searchOpen {
		t.Error("esc must dismiss the results modal")
	}
	if m.focus != prevFocus || m.showEditor {
		t.Errorf("esc must restore the previous pane state: focus=%v showEditor=%v", m.focus, m.showEditor)
	}
}

func TestSearchNoMatchesStatusOnly(t *testing.T) {
	var gotPath string
	var gotQuery url.Values
	srv := httptest.NewServer(searchServer("[]", &gotPath, &gotQuery))
	defer srv.Close()

	m := searchModel(t, srv.URL)
	m = press(t, m, "/")
	m.textInput.SetValue("zzz")
	m = press(t, m, "enter")

	if m.searchOpen {
		t.Error("empty results must NOT open the modal")
	}
	// The zero-hit notice echoes the query, so the user sees WHAT found nothing.
	if m.status != `no matches for "zzz"` {
		t.Errorf("status = %q, want the query-scoped no-matches notice", m.status)
	}
}

func TestSearchResultsHeaderShowsCount(t *testing.T) {
	m := model{width: 120, height: 40, searchQuery: "hello", searchHits: []Doc{
		{ID: "post-1", Title: "One", Type: "post"},
		{ID: "post-2", Title: "Two", Type: "post"},
	}}
	out := m.renderSearchResults(120, 40)
	// The header carries the query AND the hit count, so search results are legible.
	if !strings.Contains(out, "hello") || !strings.Contains(out, "· 2") {
		t.Errorf("results header should show the query and count `· 2`:\n%s", out)
	}
}

// A long result set on a short terminal must window around the cursor: the
// row under the cursor stays rendered and a "… N more" tail flags the rest,
// so the modal never overflows off-screen (mirrors renderHistoryView).
func TestSearchResultsWindowsLongList(t *testing.T) {
	hits := make([]Doc, 40)
	for i := range hits {
		hits[i] = Doc{ID: fmt.Sprintf("post-%d", i), Title: fmt.Sprintf("Hit %d", i), Type: "post"}
	}
	m := model{width: 120, height: 15, searchQuery: "q", searchHits: hits, searchCursor: 38}

	out := m.renderSearchResults(120, 15)
	if !strings.Contains(out, "… ") || !strings.Contains(out, "more") {
		t.Errorf("long result set must render a `… N more` indicator:\n%s", out)
	}
	if !strings.Contains(out, "Hit 38") {
		t.Errorf("the cursor row must stay windowed into view:\n%s", out)
	}
}

// The reference picker must window the same way — the "(clear)" pin plus a
// long candidate list clamped to the cursor, with a "… N more" tail.
func TestRefPickerWindowsLongList(t *testing.T) {
	items := make([]Doc, 40)
	for i := range items {
		items[i] = Doc{ID: fmt.Sprintf("author-%d", i), Title: fmt.Sprintf("Author %d", i), Status: "published"}
	}
	m := model{width: 120, height: 15, refPicker: refPickerState{
		active: true, fieldName: "author", refType: "author",
		items: items, cursor: 39, // logical row of the last candidate
	}}

	out := m.renderRefPicker(120, 15)
	if !strings.Contains(out, "… ") || !strings.Contains(out, "more") {
		t.Errorf("long candidate list must render a `… N more` indicator:\n%s", out)
	}
	if !strings.Contains(out, "Author 38") {
		t.Errorf("the cursor row must stay windowed into view:\n%s", out)
	}
}

// A schema with its own status field (post: draft | published | archived)
// puts that CONTENT value in Doc.Status, so the row dot must come from the
// publish state, as the document list does: an archived published post shows
// the filled published dot, an archived drafts. one the hollow draft dot.
func TestSearchAndRefPickerDotsShowPublishState(t *testing.T) {
	published := Doc{ID: "post-1", Title: "Shipped", Type: "post", Status: "archived",
		Values: map[string]string{"status": "archived"},
		Extra:  map[string]json.RawMessage{"_draft": json.RawMessage("false")}}
	draft := Doc{ID: "drafts.post-2", Title: "Pending", Type: "post", Status: "archived",
		Values: map[string]string{"status": "archived"}}

	row := func(out, title string) string {
		for _, line := range strings.Split(out, "\n") {
			if strings.Contains(line, title) {
				return line
			}
		}
		t.Fatalf("no row for %q in:\n%s", title, out)
		return ""
	}
	check := func(where, out string) {
		t.Helper()
		if l := row(out, "Shipped"); !strings.Contains(l, "●") {
			t.Errorf("%s: archived published post must show the filled dot: %q", where, l)
		}
		if l := row(out, "Pending"); !strings.Contains(l, "○") {
			t.Errorf("%s: drafts. post must show the hollow dot: %q", where, l)
		}
	}

	m := model{width: 120, height: 40, searchQuery: "q", searchHits: []Doc{published, draft}}
	check("search", m.renderSearchResults(120, 40))

	m = model{width: 120, height: 40, refPicker: refPickerState{
		active: true, fieldName: "related", refType: "post", items: []Doc{published, draft},
	}}
	check("ref picker", m.renderRefPicker(120, 40))
}

// ─── Help-bar hints ──────────────────────────────────────────────────────────

func TestHelpBarSearchHintOnPanes(t *testing.T) {
	var gotPath string
	var gotQuery url.Values
	srv := httptest.NewServer(searchServer("[]", &gotPath, &gotQuery))
	defer srv.Close()

	// Structure pane.
	m := searchModel(t, srv.URL)
	if bar := m.renderHelpBar(); !strings.Contains(bar, "/ search") {
		t.Errorf("structure-pane help bar must hint / search:\n%s", bar)
	}

	// Doc-list pane.
	var mutates [][]byte
	docSrv := httptest.NewServer(docServer(postDocJSON, &mutates))
	defer docSrv.Close()
	dm := listModel(t, docSrv.URL, "post")
	if bar := dm.renderHelpBar(); !strings.Contains(bar, "/ search") {
		t.Errorf("doc-list help bar must hint / search:\n%s", bar)
	}
}

// Type-to-filter (Sanity's search-driven reference field, 2026-06-12): `/`
// enters filter typing, printables narrow over title + bare id, enter picks
// from the FILTERED rows, and esc layers — typing → filter kept → cleared →
// closed.
func TestRefPickerTypeToFilter(t *testing.T) {
	m := model{refPicker: refPickerState{
		active:    true,
		fieldName: "author",
		refType:   "author",
		items: []Doc{
			{ID: "knut", Title: "Knut Hamsun", Status: "published"},
			{ID: "drafts.ibsen", Title: "Henrik Ibsen", Status: "draft"},
			{ID: "undset", Title: "Sigrid Undset", Status: "published"},
		},
		cursor: 1,
	}}

	press := func(mm model, k string) model {
		var msg tea.KeyMsg
		switch k {
		case "esc":
			msg = tea.KeyMsg{Type: tea.KeyEsc}
		case "enter":
			msg = tea.KeyMsg{Type: tea.KeyEnter}
		case "backspace":
			msg = tea.KeyMsg{Type: tea.KeyBackspace}
		default:
			msg = tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune(k)}
		}
		next, _ := mm.handleRefPickerKey(msg)
		return next.(model)
	}

	// `/` then type — the filter narrows over title AND bare id.
	m = press(m, "/")
	if !m.refPicker.filtering {
		t.Fatal("/ should enter filter typing")
	}
	for _, r := range "ibsen" {
		m = press(m, string(r))
	}
	if got := m.refPicker.filteredRefItems(); len(got) != 1 || got[0].Title != "Henrik Ibsen" {
		t.Fatalf("filter 'ibsen' = %+v, want just Ibsen (matches the bare id too)", got)
	}

	// Render shows the filter line and only the matching row.
	m.width, m.height = 100, 40
	out := m.renderRefPicker(100, 30)
	if !strings.Contains(out, "ibsen") || strings.Contains(out, "Undset") {
		t.Errorf("filtered render wrong:\n%s", out)
	}

	// Cursor was clamped into the narrowed span; enter picks from FILTERED rows.
	m.refPicker.cursor = 1
	m = press(m, "enter")
	if m.refPicker.active {
		t.Fatal("enter should commit and close")
	}
	if m.dirtyValues["author"] != "ibsen" {
		t.Errorf("picked %q, want the bare id ibsen", m.dirtyValues["author"])
	}
}

func TestRefPickerEscLayers(t *testing.T) {
	m := model{refPicker: refPickerState{
		active: true, fieldName: "author", refType: "author",
		items:  []Doc{{ID: "knut", Title: "Knut Hamsun"}},
		cursor: 1, filter: "kn", filtering: true,
	}}
	esc := tea.KeyMsg{Type: tea.KeyEsc}

	next, _ := m.handleRefPickerKey(esc) // 1: stop typing, keep filter
	m = next.(model)
	if m.refPicker.filtering || m.refPicker.filter != "kn" {
		t.Fatalf("first esc should keep the filter, got %+v", m.refPicker)
	}

	next, _ = m.handleRefPickerKey(esc) // 2: clear filter, stay open
	m = next.(model)
	if !m.refPicker.active || m.refPicker.filter != "" {
		t.Fatalf("second esc should clear the filter and stay open, got %+v", m.refPicker)
	}

	next, _ = m.handleRefPickerKey(esc) // 3: close
	m = next.(model)
	if m.refPicker.active {
		t.Fatal("third esc should close the picker")
	}
}

func TestRefPickerNoMatchesAndBackspace(t *testing.T) {
	m := model{refPicker: refPickerState{
		active: true, fieldName: "author", refType: "author",
		items:  []Doc{{ID: "knut", Title: "Knut Hamsun"}},
		cursor: 1, filtering: true, filter: "zzz",
	}}
	m.clampRefCursor()
	if m.refPicker.cursor != 1 {
		t.Errorf("cursor should wait on the first match, not on the (clear) row, got %d", m.refPicker.cursor)
	}
	out := m.renderRefPicker(100, 30)
	if !strings.Contains(out, "no matches") {
		t.Errorf("empty filter result should say so:\n%s", out)
	}
	if strings.Contains(out, "▸") || strings.Contains(out, "(clear)") {
		t.Errorf("no row can be picked when nothing matches:\n%s", out)
	}

	next, _ := m.handleRefPickerKey(tea.KeyMsg{Type: tea.KeyBackspace})
	m = next.(model)
	if m.refPicker.filter != "zz" {
		t.Errorf("backspace should trim the filter, got %q", m.refPicker.filter)
	}
}

// Backspace trims a whole letter: after "Bjø" the filter is "Bj", valid
// text, and the list still shows the rows matching "bj".
func TestRefPickerBackspaceTrimsAWholeLetter(t *testing.T) {
	m := model{refPicker: refPickerState{
		active: true, fieldName: "author", refType: "author",
		items: []Doc{
			{ID: "bjornson", Title: "Bjørnstjerne Bjørnson"},
			{ID: "knut", Title: "Knut Hamsun"},
		},
		cursor: 1, filtering: true,
	}}
	for _, r := range "Bjø" {
		next, _ := m.handleRefPickerKey(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune{r}})
		m = next.(model)
	}
	next, _ := m.handleRefPickerKey(tea.KeyMsg{Type: tea.KeyBackspace})
	m = next.(model)

	if f := m.refPicker.filter; f != "Bj" || !utf8.ValidString(f) {
		t.Fatalf("filter after Bjø + backspace = %q, want Bj", f)
	}
	if got := m.refPicker.filteredRefItems(); len(got) != 1 || got[0].ID != "bjornson" {
		t.Errorf("filter Bj = %+v, want just the Bjørnson row", got)
	}
}

// authorPicker is an open document whose author is undset, with the picker
// open on that field and the cursor on the current value.
func authorPicker() model {
	m := typedModel([]Field{
		{Name: "author", Title: "Author", Type: FieldReference, RefType: "author"},
	}, map[string]string{"author": "undset"})
	m.refPicker = refPickerState{
		active: true, fieldName: "author", refType: "author",
		items: []Doc{
			{ID: "knut", Title: "Knut Hamsun"},
			{ID: "drafts.ibsen", Title: "Henrik Ibsen"},
			{ID: "undset", Title: "Sigrid Undset"},
		},
		cursor: 3,
	}
	return m
}

// typeInPicker sends text one key at a time, the way the terminal does: a
// space arrives as KeySpace, every other letter as KeyRunes.
func typeInPicker(m model, text string) model {
	for _, r := range text {
		msg := tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune{r}}
		if r == ' ' {
			msg.Type = tea.KeySpace
		}
		next, _ := m.handleKey(msg)
		m = next.(model)
	}
	return m
}

func TestRefPickerFilterTakesASpace(t *testing.T) {
	m := typeInPicker(authorPicker(), "/Knut Ham")
	if m.refPicker.filter != "Knut Ham" {
		t.Fatalf("filter = %q, want %q", m.refPicker.filter, "Knut Ham")
	}
	m = press(t, m, "enter")
	if m.refPicker.active || m.dirtyValues["author"] != "knut" {
		t.Errorf("picked %q (open=%v), want knut", m.dirtyValues["author"], m.refPicker.active)
	}
}

// Enter with nothing to pick keeps the value and the open picker, while typing
// and after esc, and also after an arrow up.
func TestRefPickerEnterWithoutMatchesKeepsTheValue(t *testing.T) {
	up := tea.KeyMsg{Type: tea.KeyUp}
	for _, tc := range []struct {
		name string
		keys func(m model) model
	}{
		{"typing", func(m model) model { return m }},
		{"typing, arrow up", func(m model) model {
			next, _ := m.handleKey(up)
			return next.(model)
		}},
		{"after esc", func(m model) model { return press(t, m, "esc") }},
		{"after esc, arrow up", func(m model) model {
			next, _ := press(t, m, "esc").handleKey(up)
			return next.(model)
		}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			m := press(t, tc.keys(typeInPicker(authorPicker(), "/zzz")), "enter")
			if m.dirty || m.getFieldValue("author") != "undset" {
				t.Errorf("author = %q (dirty=%v), want undset untouched", m.getFieldValue("author"), m.dirty)
			}
			if !m.refPicker.active || m.refPicker.filter != "zzz" {
				t.Errorf("the picker should stay open on the search, got %+v", m.refPicker)
			}
		})
	}
}

func TestRefPickerCursorReturnsToTheFirstMatch(t *testing.T) {
	m := typeInPicker(authorPicker(), "/knx")
	if got := m.refPicker.filteredRefItems(); len(got) != 0 {
		t.Fatalf("setup: knx should match nothing, got %+v", got)
	}
	next, _ := m.handleKey(tea.KeyMsg{Type: tea.KeyBackspace})
	m = next.(model)
	if m.refPicker.cursor != 1 {
		t.Fatalf("cursor = %d, want 1 (the first match)", m.refPicker.cursor)
	}
	m = press(t, m, "enter")
	if m.dirtyValues["author"] != "knut" {
		t.Errorf("author = %q, want knut", m.getFieldValue("author"))
	}
}

// A search started from the "(clear)" row picks its match; it does not clear.
func TestRefPickerSearchLeavesTheClearRow(t *testing.T) {
	m := authorPicker()
	m.refPicker.cursor = 0
	m = press(t, typeInPicker(m, "/kn"), "enter")
	if m.dirtyValues["author"] != "knut" {
		t.Errorf("author = %q, want knut", m.getFieldValue("author"))
	}
}

// "(clear)" is still one arrow up from the first match. This guards behaviour
// the picker always had; it does not cover a fix.
func TestRefPickerClearRowWorksInASearch(t *testing.T) {
	m := typeInPicker(authorPicker(), "/kn")
	next, _ := m.handleKey(tea.KeyMsg{Type: tea.KeyUp})
	m = press(t, next.(model), "enter")
	if val, ok := m.dirtyValues["author"]; !ok || val != "" {
		t.Errorf("author = %q (edited=%v), want it cleared", val, ok)
	}
}

// eraseInPicker presses backspace n times.
func eraseInPicker(m model, n int) model {
	for i := 0; i < n; i++ {
		next, _ := m.handleKey(tea.KeyMsg{Type: tea.KeyBackspace})
		m = next.(model)
	}
	return m
}

// A search that is wiped again leaves the cursor where it was before, so enter
// does not swap in another author.
func TestRefPickerErasedSearchReturnsToTheValue(t *testing.T) {
	for _, tc := range []struct {
		name string
		keys func(m model) model
	}{
		{"no matches", func(m model) model { return eraseInPicker(typeInPicker(m, "/zz"), 2) }},
		{"one match", func(m model) model { return eraseInPicker(typeInPicker(m, "/kn"), 2) }},
		{"two searches", func(m model) model {
			m = eraseInPicker(typeInPicker(m, "/zz"), 2)
			return eraseInPicker(typeInPicker(m, "kn"), 2)
		}},
		{"cleared with esc", func(m model) model {
			return press(t, press(t, typeInPicker(m, "/zz"), "esc"), "esc")
		}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			m := tc.keys(authorPicker())
			if !m.refPicker.active || m.refPicker.filter != "" {
				t.Fatalf("setup: want an open picker with an empty search, got %+v", m.refPicker)
			}
			if m.refPicker.cursor != 3 {
				t.Errorf("cursor = %d, want 3 (the row of the current value)", m.refPicker.cursor)
			}
			m = press(t, m, "enter")
			if m.dirty || m.getFieldValue("author") != "undset" {
				t.Errorf("author = %q (dirty=%v), want undset untouched", m.getFieldValue("author"), m.dirty)
			}
		})
	}
}

// A row picked with the arrows before the search is the one to return to.
func TestRefPickerErasedSearchReturnsToTheRowBefore(t *testing.T) {
	next, _ := authorPicker().handleKey(tea.KeyMsg{Type: tea.KeyUp})
	m := eraseInPicker(typeInPicker(next.(model), "/zz"), 2)
	if m.refPicker.cursor != 2 {
		t.Errorf("cursor = %d, want 2 (the row chosen before the search)", m.refPicker.cursor)
	}
}

// arrowInPicker presses the given arrow keys in order.
func arrowInPicker(m model, arrows ...tea.KeyType) model {
	for _, arrow := range arrows {
		next, _ := m.handleKey(tea.KeyMsg{Type: arrow})
		m = next.(model)
	}
	return m
}

// Arrows used in the search win: erasing it does not move the cursor back. The
// chosen author is row 1 in the search and row 2 in the whole list.
func TestRefPickerErasedSearchKeepsAMovedCursor(t *testing.T) {
	m := eraseInPicker(arrowInPicker(typeInPicker(authorPicker(), "/k"), tea.KeyUp, tea.KeyUp), 1)
	if m.refPicker.cursor != 0 {
		t.Errorf("cursor = %d, want 0 (the row the arrows chose)", m.refPicker.cursor)
	}

	m = eraseInPicker(arrowInPicker(typeInPicker(authorPicker(), "/ri"), tea.KeyDown, tea.KeyUp), 2)
	if m.refPicker.cursor != 2 {
		t.Errorf("cursor = %d, want 2 (Ibsen, the author the arrows chose)", m.refPicker.cursor)
	}
}

func TestRefPickerKeepsChosenRowThroughNoMatches(t *testing.T) {
	for _, tc := range []struct {
		name   string
		keys   func(model) model
		filter string
	}{
		{"back to matches after enter", func(m model) model { return eraseInPicker(press(t, m, "enter"), 2) }, "k"},
		{"erase all", func(m model) model { return eraseInPicker(m, 3) }, ""},
		{"clear with esc", func(m model) model { return press(t, press(t, m, "esc"), "esc") }, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			m := arrowInPicker(typeInPicker(authorPicker(), "/k"), tea.KeyDown) // Henrik Ibsen
			m = typeInPicker(m, "zz")
			if !m.refPicker.noMatches() {
				t.Fatal("kzz should match no authors")
			}
			m = tc.keys(m)
			if m.dirty || m.getFieldValue("author") != "undset" {
				t.Fatal("the field should still hold Undset until enter confirms a visible row")
			}
			if !m.refPicker.active || m.refPicker.filter != tc.filter || m.refPicker.cursor != 2 {
				t.Fatalf("open=%v filter=%q cursor=%d, want Ibsen on row 2 for %q",
					m.refPicker.active, m.refPicker.filter, m.refPicker.cursor, tc.filter)
			}
			if got := press(t, m, "enter").dirtyValues["author"]; got != "ibsen" {
				t.Errorf("author = %q, want ibsen", got)
			}
		})
	}
}

func TestRefPickerForgetsChoiceWhenOnlyOtherRowsReturn(t *testing.T) {
	m := arrowInPicker(typeInPicker(authorPicker(), "/k"), tea.KeyDown) // Henrik Ibsen
	// Paste both letters at once so the search goes straight from k to knx.
	next, _ := m.handleKey(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune("nx"), Paste: true})
	if !next.(model).refPicker.noMatches() {
		t.Fatal("knx should match no authors")
	}
	m = eraseInPicker(next.(model), 1)
	if m.refPicker.filter != "kn" || m.refPicker.cursor != 1 {
		t.Fatalf("want Knut highlighted for kn, got %+v", m.refPicker)
	}
	m = eraseInPicker(m, 2)
	if m.refPicker.cursor != 3 {
		t.Errorf("cursor = %d, want 3 (Undset, the row before the search)", m.refPicker.cursor)
	}
}

// The arrows chose the author the field already holds, so enter after the
// search is gone changes nothing.
func TestRefPickerClearedSearchKeepsTheChosenAuthor(t *testing.T) {
	for _, tc := range []struct {
		name  string
		clear func(m model) model
	}{
		{"cleared with esc", func(m model) model { return press(t, press(t, m, "esc"), "esc") }},
		{"erased", func(m model) model { return eraseInPicker(m, 2) }},
	} {
		t.Run(tc.name, func(t *testing.T) {
			m := arrowInPicker(typeInPicker(authorPicker(), "/ri"), tea.KeyDown)
			if got := m.refPicker.filteredRefItems(); len(got) != 2 || m.refPicker.cursor != 2 || got[1].ID != "undset" {
				t.Fatalf("setup: want the cursor on Undset, row 2 of 2, got row %d of %+v", m.refPicker.cursor, got)
			}
			m = tc.clear(m)
			if !m.refPicker.active || m.refPicker.filter != "" {
				t.Fatalf("setup: want an open picker with an empty search, got %+v", m.refPicker)
			}
			if m.refPicker.cursor != 3 {
				t.Errorf("cursor = %d, want 3 (Undset)", m.refPicker.cursor)
			}
			m = press(t, m, "enter")
			if m.dirty || m.getFieldValue("author") != "undset" {
				t.Errorf("author = %q (dirty=%v), want undset untouched", m.getFieldValue("author"), m.dirty)
			}
		})
	}
}

// Editing the search moves the chosen row up or down the list; the cursor goes
// with it, also when that row is "(clear)".
func TestRefPickerEditedSearchKeepsTheChosenRow(t *testing.T) {
	for _, tc := range []struct {
		name   string
		keys   func(m model) model
		cursor int
		author string
	}{
		{"more text", func(m model) model {
			return typeInPicker(arrowInPicker(typeInPicker(m, "/s"), tea.KeyDown), "e")
		}, 1, "ibsen"},
		{"less text", func(m model) model {
			return eraseInPicker(arrowInPicker(typeInPicker(m, "/se"), tea.KeyDown), 1)
		}, 3, "undset"},
		{"less text on the clear row", func(m model) model {
			return eraseInPicker(arrowInPicker(typeInPicker(m, "/kn"), tea.KeyUp), 1)
		}, 0, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			m := tc.keys(authorPicker())
			if m.refPicker.cursor != tc.cursor {
				t.Errorf("cursor = %d, want %d (the row the arrows chose)", m.refPicker.cursor, tc.cursor)
			}
			m = press(t, m, "enter")
			if got := m.getFieldValue("author"); got != tc.author {
				t.Errorf("author = %q, want %q", got, tc.author)
			}
		})
	}
}

// When new text hides the chosen row, the cursor goes to the first match, and
// back to the row before the search once the text is gone.
func TestRefPickerHiddenChosenRowIsForgotten(t *testing.T) {
	m := authorPicker()
	items := m.refPicker.items
	items[0], items[1] = items[1], items[0] // Ibsen, Hamsun, Undset

	m = arrowInPicker(typeInPicker(m, "/s"), tea.KeyDown) // on Hamsun
	m = typeInPicker(m, "e")                              // leaves Ibsen and Undset
	if got := m.refPicker.filteredRefItems(); len(got) != 2 {
		t.Fatalf("setup: se should match two authors, got %+v", got)
	}
	if m.refPicker.cursor != 1 {
		t.Errorf("cursor = %d, want 1 (the first match)", m.refPicker.cursor)
	}
	m = eraseInPicker(m, 2)
	if m.refPicker.cursor != 3 {
		t.Errorf("cursor = %d, want 3 (the row before the search)", m.refPicker.cursor)
	}
}

// Long option lists keep the chosen option the same way.
func TestOptionPickerErasedSearchKeepsTheChosenOption(t *testing.T) {
	stage := Field{Name: "stage", Title: "Stage", Type: FieldSelect,
		Options: []string{"planning", "in progress", "review", "blocked", "completed", "archived"}}
	for _, extra := range []string{"", "z"} {
		m := typedModel([]Field{stage}, map[string]string{"stage": "review"})
		m.openOptionPicker(stage)
		// Every option but planning has an e: completed is row 4 there, 5 in all.
		m = arrowInPicker(typeInPicker(m, "/e"), tea.KeyDown, tea.KeyDown, tea.KeyDown)
		m = press(t, eraseInPicker(typeInPicker(m, extra), 1+len(extra)), "enter")
		if m.dirtyValues["stage"] != "completed" {
			t.Errorf("after erasing %q, stage = %q, want completed", "e"+extra, m.getFieldValue("stage"))
		}
	}
}

func TestRefPickerSearchStartsOnTheFirstMatch(t *testing.T) {
	m := typeInPicker(authorPicker(), "/s")
	if got := m.refPicker.filteredRefItems(); len(got) != 3 {
		t.Fatalf("setup: s should match all three, got %+v", got)
	}
	if m.refPicker.cursor != 1 {
		t.Errorf("cursor = %d, want 1 (the first match)", m.refPicker.cursor)
	}
}

func TestOptionPickerErasedSearchReturnsToTheValue(t *testing.T) {
	stage := Field{Name: "stage", Title: "Stage", Type: FieldSelect,
		Options: []string{"planning", "in progress", "review", "blocked", "completed", "archived"}}
	m := typedModel([]Field{stage}, map[string]string{"stage": "review"})
	m.openOptionPicker(stage)

	m = press(t, eraseInPicker(typeInPicker(m, "/zz"), 2), "enter")
	if m.dirty || m.getFieldValue("stage") != "review" {
		t.Errorf("stage = %q (dirty=%v), want review untouched", m.getFieldValue("stage"), m.dirty)
	}
}

// Long option lists use the same picker.
func TestOptionPickerEnterWithoutMatchesKeepsTheValue(t *testing.T) {
	stage := Field{Name: "stage", Title: "Stage", Type: FieldSelect,
		Options: []string{"planning", "in progress", "review", "blocked", "completed", "archived"}}
	open := func() model {
		m := typedModel([]Field{stage}, map[string]string{"stage": "review"})
		m.openOptionPicker(stage)
		return m
	}

	m := press(t, typeInPicker(open(), "/zzz"), "enter")
	if m.dirty || m.getFieldValue("stage") != "review" {
		t.Errorf("stage = %q (dirty=%v), want review untouched", m.getFieldValue("stage"), m.dirty)
	}

	m = press(t, typeInPicker(open(), "/in p"), "enter")
	if m.dirtyValues["stage"] != "in progress" {
		t.Errorf("stage = %q, want in progress", m.getFieldValue("stage"))
	}
}

// The list read is one 100-row page. A reference to a document past that page
// must still resolve: cacheRefTitlesFor reads the id itself, and only a 404
// marks the reference broken.
func TestCacheRefTitlesResolvesATargetPastTheFirstPage(t *testing.T) {
	var page []string
	for i := 1; i <= 100; i++ {
		page = append(page, fmt.Sprintf(`{"_id":"author-%d","_type":"author","title":"Author %d"}`, i, i))
	}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case strings.Contains(r.URL.Path, "/v1/data/query/production/author"):
			_, _ = w.Write([]byte(`{"result":{"documents":[` + strings.Join(page, ",") + `]}}`))
		case strings.HasSuffix(r.URL.Path, "/v1/data/doc/production/author/author-101"):
			_, _ = w.Write([]byte(`{"result":{"_id":"author-101","_type":"author","title":"Zed"}}`))
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer srv.Close()

	schema := &Schema{
		Name:   "post",
		Fields: []Field{{Name: "author", Type: FieldReference, RefType: "author"}},
	}
	for _, tc := range []struct {
		val, want string
	}{
		{"author-101", "Zed"},
		{"author-gone", ""},
	} {
		m := model{ds: apiclient.New(apiclient.Config{BaseURL: srv.URL, Token: "t", Dataset: "production"})}
		m.selectedDoc = &Doc{ID: "p1", Values: map[string]string{"author": tc.val}}
		m.editorSchema = schema
		m.refTitles = map[string]string{}
		m.cacheRefTitlesFor(schema)
		title, checked := m.refTitles[tc.val]
		if !checked || title != tc.want {
			t.Errorf("%s: refTitles = (%q, %v), want (%q, true)", tc.val, title, checked, tc.want)
		}
	}
}
