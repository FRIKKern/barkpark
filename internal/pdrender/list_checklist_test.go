package pdrender

import (
	"strings"
	"testing"

	"github.com/charmbracelet/lipgloss"
	"github.com/charmbracelet/x/ansi"
	"github.com/muesli/termenv"
)

// A checklist (`task` true) draws ☐ or ☑ before each item, the terminal twin of
// walk.ex's email list_item: never a number, and a done item's text dim and
// struck through. `checked` is a strict boolean, as compose.ex reads it.
func renderChecklist(t *testing.T, doc string) string {
	t.Helper()
	blocks, err := Decode([]byte(doc))
	if err != nil {
		t.Fatalf("decode: %v", err)
	}
	ctx := RenderCtx{Width: 60, Theme: DarkTheme(), Profile: NoColor}
	return ansi.Strip(testRegistry().RenderDoc(blocks, ctx))
}

const checklistItems = `"items":[` +
	`{"content":[{"type":"text","value":"ship it"}],"checked":true},` +
	`{"content":[{"type":"text","value":"write docs"}],"checked":false}]`

func TestChecklistDrawsTickedAndEmptyBoxes(t *testing.T) {
	out := renderChecklist(t, `[{"type":"list","task":true,`+checklistItems+`}]`)
	if !strings.Contains(out, "☑ ship it") {
		t.Fatalf("a checked item draws ☑:\n%s", out)
	}
	if !strings.Contains(out, "☐ write docs") {
		t.Fatalf("an unchecked item draws ☐:\n%s", out)
	}
	if strings.Contains(out, "•") {
		t.Fatalf("a checklist draws no bullets:\n%s", out)
	}
}

func TestOrderedChecklistDrawsBoxesNotNumbers(t *testing.T) {
	out := renderChecklist(t, `[{"type":"list","task":true,"ordered":true,"start":3,`+checklistItems+`}]`)
	if !strings.Contains(out, "☑ ship it") || !strings.Contains(out, "☐ write docs") {
		t.Fatalf("an ordered checklist still draws boxes:\n%s", out)
	}
	for _, n := range []string{"1. ", "2. ", "3. ", "4. "} {
		if strings.Contains(out, n) {
			t.Fatalf("an ordered checklist must not number %q:\n%s", n, out)
		}
	}
}

func TestChecklistStringCheckedReadsUnchecked(t *testing.T) {
	out := renderChecklist(t, `[{"type":"list","task":true,"items":[`+
		`{"content":[{"type":"text","value":"maybe"}],"checked":"true"}]}]`)
	if !strings.Contains(out, "☐ maybe") || strings.Contains(out, "☑") {
		t.Fatalf(`checked "true" (a string) reads unchecked:`+"\n%s", out)
	}
}

// A task string "true" is not a checklist either: the list keeps its bullets.
func TestChecklistStringTaskIsAPlainList(t *testing.T) {
	out := renderChecklist(t, `[{"type":"list","task":"true",`+checklistItems+`}]`)
	if !strings.Contains(out, "• ship it") || strings.Contains(out, "☑") || strings.Contains(out, "☐") {
		t.Fatalf(`task "true" (a string) stays a bulleted list:`+"\n%s", out)
	}
}

// With colour on, a done item's text is struck through and dim, and the style
// opens again after a marked run's reset, so the bold word stays struck too.
// An undone item carries no such style.
func TestChecklistDoneItemIsDimAndStruck(t *testing.T) {
	old := lipgloss.ColorProfile()
	lipgloss.SetColorProfile(termenv.TrueColor)
	t.Cleanup(func() { lipgloss.SetColorProfile(old) })

	theme := DarkTheme()
	open, _, _ := strings.Cut(theme.Dim.Strikethrough(true).Render("x"), "x")
	if open == "" {
		t.Fatal("forced colour should give the done style an opening sequence")
	}
	bold := map[string]any{"type": "text", "value": "now", "marks": []any{"strong"}}
	attrs := map[string]any{"type": "list", "task": true, "items": []any{
		map[string]any{"content": []any{bold, " done"}, "checked": true},
		map[string]any{"content": []any{"to do"}, "checked": false},
	}}
	ctx := RenderCtx{Width: 60, Theme: theme, Profile: NoColor}
	lines := listRenderer{ir: InlineRenderer{theme: theme}}.Render(Block{Type: "list", Attrs: attrs}, ctx)
	if len(lines) != 2 {
		t.Fatalf("want 2 lines, got %d: %q", len(lines), lines)
	}
	if !strings.Contains(lines[0], open) || !strings.Contains(lines[0], "\x1b[0m"+open+" done") {
		t.Fatalf("the done item is struck, past its bold run too: %q", lines[0])
	}
	if strings.Contains(lines[1], open) {
		t.Fatalf("the undone item is not struck: %q", lines[1])
	}
	if got := ansi.Strip(lines[0]); got != "☑ now done" {
		t.Fatalf("done item text: got %q", got)
	}
}

// A list with no task flag draws exactly the bytes it drew before checklists.
func TestNonTaskListBytesUnchanged(t *testing.T) {
	old := lipgloss.ColorProfile()
	lipgloss.SetColorProfile(termenv.TrueColor)
	t.Cleanup(func() { lipgloss.SetColorProfile(old) })

	theme := DarkTheme()
	ctx := RenderCtx{Width: 60, Theme: theme, Profile: NoColor}
	lr := listRenderer{ir: InlineRenderer{theme: theme}}
	items := []any{
		map[string]any{"content": []any{"one"}, "checked": true},
		map[string]any{"content": []any{"two"}},
	}
	for _, ordered := range []bool{false, true} {
		attrs := map[string]any{"type": "list", "ordered": ordered, "items": items}
		got := lr.Render(Block{Type: "list", Attrs: attrs}, ctx)
		first, second := "• ", "• "
		if ordered {
			first, second = "1. ", "2. "
		}
		want := []string{theme.Dim.Render(first) + "one", theme.Dim.Render(second) + "two"}
		if strings.Join(got, "\n") != strings.Join(want, "\n") {
			t.Fatalf("ordered=%v: got %q, want %q", ordered, got, want)
		}
	}
}
