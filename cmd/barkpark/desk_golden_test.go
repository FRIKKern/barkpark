package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	tea "github.com/charmbracelet/bubbletea"
	"github.com/charmbracelet/x/ansi"

	"github.com/FRIKKern/barkpark/internal/apiclient"
	"github.com/FRIKKern/barkpark/internal/barkui"
)

// desk_golden_test.go proves the terminal desk's main screen as a person sees
// it: the whole frame at 80x24 and 120x40, before and after real keys, against
// committed screens in testdata/desk_*.txt. The palette test pins every chrome
// colour to BarkUI's default skin, read from the sheet the TypeScript terminal
// kit reads. Regenerate the screens after an intended change with
// BP_DESK_GOLDEN_UPDATE=1.

// Dates in the future render "just now", so the screens never age.
const deskGoldenPosts = `{"result":{"count":4,"documents":[
  {"_id":"welcome","_type":"post","_draft":false,"_updatedAt":"2999-01-01T00:00:00Z","title":"Welcome to the park","body":"First walk of the season."},
  {"_id":"drafts.trail","_type":"post","_draft":true,"_updatedAt":"2999-01-01T00:00:00Z","title":"Trail notes","body":"Three loops, one creek."},
  {"_id":"leash","_type":"post","_draft":false,"_updatedAt":"2999-01-01T00:00:00Z","title":"Leash rules","body":"On the path, off in the meadow."},
  {"_id":"drafts.winter","_type":"post","_draft":true,"_updatedAt":"2999-01-01T00:00:00Z","title":"Winter hours","body":"Gates close at four."}
]}}`

const deskGoldenAuthors = `{"result":{"count":2,"documents":[
  {"_id":"ada","_type":"author","_draft":false,"_updatedAt":"2999-01-01T00:00:00Z","title":"Ada"},
  {"_id":"bo","_type":"author","_draft":false,"_updatedAt":"2999-01-01T00:00:00Z","title":"Bo"}
]}}`

func deskGoldenModel(t *testing.T, width, height int, desk string) model {
	t.Helper()
	prevSchemas, prevRoot := schemas, rootStructure
	t.Cleanup(func() { schemas, rootStructure = prevSchemas, prevRoot })
	schemas = []Schema{
		{Name: "post", Title: "Post", Fields: []Field{
			{Name: "title", Title: "Title", Type: FieldString},
			{Name: "body", Title: "Body", Type: FieldText},
		}},
		{Name: "author", Title: "Author", Fields: []Field{{Name: "title", Title: "Name", Type: FieldString}}},
	}
	var n apiclientDeskNode
	if err := json.Unmarshal([]byte(desk), &n); err != nil {
		t.Fatalf("decode desk: %v", err)
	}
	rootStructure = fromDeskNode(n)
	if rootStructure == nil {
		// A server with no types yet: the desk reads no tree and starts from an
		// empty root list.
		rootStructure = &StructureNode{ID: n.ID, Type: NodeList, Title: n.Title}
	}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case strings.Contains(r.URL.Path, "/post"):
			_, _ = w.Write([]byte(deskGoldenPosts))
		case strings.Contains(r.URL.Path, "/author"):
			_, _ = w.Write([]byte(deskGoldenAuthors))
		default:
			_, _ = w.Write([]byte(`{"result":{"count":0,"documents":[]}}`))
		}
	}))
	t.Cleanup(srv.Close)
	m := model{
		ds:     apiclient.New(apiclient.Config{BaseURL: srv.URL, Token: "t", Workspace: "default", Project: "default", Dataset: "production"}),
		width:  width,
		height: height,
	}
	m.rebuildPanes()
	return m
}

const deskGoldenStructure = `{"id":"root","type":"list","title":"Content","items":[
  {"id":"post","type":"document_type_list","title":"Posts","typeName":"post"},
  {"id":"author","type":"document_type_list","title":"Authors","typeName":"author"},
  {"id":"div-1","type":"divider"}
]}`

const deskGoldenEmpty = `{"id":"root","type":"list","title":"Content","items":[]}`

func deskPress(t *testing.T, m model, keys ...string) model {
	t.Helper()
	for _, k := range keys {
		var msg tea.KeyMsg
		switch k {
		case "enter":
			msg = tea.KeyMsg{Type: tea.KeyEnter}
		case "esc":
			msg = tea.KeyMsg{Type: tea.KeyEsc}
		default:
			msg = tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune(k)}
		}
		next, _ := m.handleKey(msg)
		m = next.(model)
	}
	return m
}

// deskScreen is the frame as plain cells, each line's trailing blanks dropped.
func deskScreen(t *testing.T, m model) string {
	t.Helper()
	lines := strings.Split(ansi.Strip(m.View()), "\n")
	// The frame never runs past the terminal. (It is two rows short today: the
	// panes lost their top and bottom border, and paneHeight still budgets for
	// them. The screens record that as it is.)
	if len(lines) > m.height {
		t.Errorf("%dx%d: the frame is %d rows, more than the terminal's %d", m.width, m.height, len(lines), m.height)
	}
	for i, l := range lines {
		if w := ansi.StringWidth(l); w > m.width {
			t.Errorf("%dx%d: row %d is %d columns wide: %q", m.width, m.height, i, w, l)
		}
		lines[i] = strings.TrimRight(l, " ")
	}
	return strings.Join(lines, "\n") + "\n"
}

func deskGolden(t *testing.T, name, got string) {
	t.Helper()
	path := filepath.Join("testdata", "desk_"+name+".txt")
	if os.Getenv("BP_DESK_GOLDEN_UPDATE") != "" {
		if err := os.WriteFile(path, []byte(got), 0o644); err != nil {
			t.Fatal(err)
		}
		return
	}
	want, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("%s: %v (regenerate with BP_DESK_GOLDEN_UPDATE=1)", path, err)
	}
	if string(want) != got {
		t.Errorf("%s differs from the desk's screen.\n--- want\n%s--- got\n%s", path, want, got)
	}
}

// The main screen as it opens: the structure column with Posts highlighted, its
// documents previewed beside it, the toolbar and the key footer.
func TestDeskGoldenMainScreen(t *testing.T) {
	for _, size := range []struct {
		name string
		w, h int
	}{{"main_120x40", 120, 40}, {"main_80x24", 80, 24}} {
		m := deskGoldenModel(t, size.w, size.h, deskGoldenStructure)
		deskGolden(t, size.name, deskScreen(t, m))
	}
}

// Real keys walk the desk: enter opens Posts and moves the keys into it, j
// moves the highlight to the second document, h hands the keys back to the
// structure column, which keeps Posts highlighted.
func TestDeskGoldenKeys(t *testing.T) {
	m := deskGoldenModel(t, 120, 40, deskGoldenStructure)

	m = deskPress(t, m, "enter")
	if m.focus.Target != FocusPane || m.focus.PaneIndex != 1 || !m.panes[1].IsDocList {
		t.Fatalf("enter on Posts should focus the Posts list; focus is %+v over %d pane(s)", m.focus, len(m.panes))
	}
	deskGolden(t, "posts_120x40", deskScreen(t, m))

	m = deskPress(t, m, "j")
	if got := m.panes[1].Cursor; got != 1 {
		t.Fatalf("j should move the highlight to the second document; cursor is %d", got)
	}
	screen := deskScreen(t, m)
	if !strings.Contains(screen, "Trail notes") {
		t.Errorf("the second document should be on screen:\n%s", screen)
	}
	deskGolden(t, "posts_j_120x40", screen)

	m = deskPress(t, m, "h")
	if m.focus.PaneIndex != 0 || m.panes[0].Cursor != 0 {
		t.Fatalf("h should hand the keys back to the structure column on Posts; focus %+v cursor %d", m.focus, m.panes[0].Cursor)
	}
}

// A desk with nothing in it says what to do, in a knit card.
func TestDeskGoldenEmptyDesk(t *testing.T) {
	m := deskGoldenModel(t, 80, 24, deskGoldenEmpty)
	screen := deskScreen(t, m)
	if !strings.Contains(screen, "Select a content type to begin") {
		t.Errorf("an empty desk should say what to do:\n%s", screen)
	}
	soft := barkui.Knit(len("Select a content type to begin")+8, barkui.DefaultCorner, false)
	if !strings.Contains(screen, soft[0]) || !strings.Contains(screen, soft[2]) {
		t.Errorf("the empty desk's message should sit in a %s knit card:\n%s", barkui.DefaultCorner, screen)
	}
	deskGolden(t, "empty_80x24", screen)
}

// Every chrome colour is a BarkUI role on the default skin: ink first, the
// highlighted row a quiet fill, the focused pane's edge the focus colour.
// Data and state keep their semrole colour.
func TestDeskPaintsBarkUIDefaultSkin(t *testing.T) {
	p := barkui.Default()
	checks := []struct {
		name      string
		got, want any
	}{
		{"selected row fill", selectedItemStyle.GetBackground(), p.Color(barkui.Row)},
		{"selected row words", selectedItemStyle.GetForeground(), p.Color(barkui.Ink)},
		{"resting row words", normalItemStyle.GetForeground(), p.Color(barkui.Ink)},
		{"muted words", dimStyle.GetForeground(), p.Color(barkui.Quiet)},
		{"focused pane edge", activePaneBorder.GetBorderRightForeground(), p.Color(barkui.Focus)},
		{"resting pane edge", paneBorder.GetBorderRightForeground(), p.Color(barkui.Line)},
		{"divider", dividerStyle.GetForeground(), p.Color(barkui.Line)},
		{"field edge", editorFieldStyle.GetBorderTopForeground(), p.Color(barkui.Edge)},
		{"focused field edge", focusedFieldStyle.GetBorderTopForeground(), p.Color(barkui.Focus)},
		{"publish fill", publishBtnStyle.GetBackground(), p.Color(barkui.Action)},
		{"logo", logoStyle.GetForeground(), p.Color(barkui.Ink)},
		{"published dot", statusPublished.GetForeground(), roleColor("ok")},
		{"draft dot", statusDraft.GetForeground(), roleColor("warn")},
	}
	for _, c := range checks {
		if c.got != c.want {
			t.Errorf("%s is %v, want the BarkUI colour %v", c.name, c.got, c.want)
		}
	}
	if !selectedItemStyle.GetBold() || selectedItemStyle.GetBorderLeft() {
		t.Error("the highlighted row is a bold row on a quiet fill, with no edge bar")
	}
}

// The footer keeps its words: the rule only styles them.
func TestDeskFooterKeepsItsWords(t *testing.T) {
	m := deskGoldenModel(t, 120, 40, deskGoldenStructure)
	got := ansi.Strip(m.renderHelpBar())
	want := " j/k navigate  / search  h/l switch pane  enter select  s scope  ? keys  esc back  q quit"
	if strings.TrimRight(got, " ") != want {
		t.Errorf("footer reads %q, want %q", got, want)
	}
}
