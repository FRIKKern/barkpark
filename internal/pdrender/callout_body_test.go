package pdrender

import (
	"strings"
	"testing"

	"github.com/charmbracelet/x/ansi"
)

// A callout's body blocks (slots.body) draw after its first line, behind the
// bar, as Render.Callout.compose/2 composes them for the web.

func renderCalloutStripped(t *testing.T, attrs map[string]any, width int) []string {
	t.Helper()
	reg := DefaultRegistry(DarkTheme())
	b := Block{Type: "callout", Attrs: attrs}
	lines := reg.Render(b, RenderCtx{Width: width, Theme: DarkTheme(), Profile: NoColor})
	out := make([]string, len(lines))
	for i, l := range lines {
		out[i] = ansi.Strip(l)
	}
	return out
}

func calloutBodySlot() map[string]any {
	return map[string]any{"body": []any{
		map[string]any{"type": "list", "items": []any{"First item", "Second item"}},
		map[string]any{"type": "paragraph", "content": []any{"Closing words"}},
	}}
}

func TestCalloutBodyBlocksRenderBehindBar(t *testing.T) {
	lines := renderCalloutStripped(t, map[string]any{
		"type": "callout", "tone": "info",
		"content": []any{"Lead"},
		"slots":   calloutBodySlot(),
	}, 60)
	joined := strings.Join(lines, "\n")
	for _, want := range []string{"Lead", "• First item", "• Second item", "Closing words"} {
		if !strings.Contains(joined, want) {
			t.Fatalf("missing %q in callout render:\n%s", want, joined)
		}
	}
	if !strings.HasPrefix(lines[0], "▌ Lead") {
		t.Fatalf("first line should be the lead behind the bar, got %q", lines[0])
	}
	for _, l := range lines {
		if !strings.HasPrefix(l, "▌ ") {
			t.Fatalf("every callout line should sit behind the bar, got %q in:\n%s", l, joined)
		}
	}
}

func TestCalloutBodyWithoutContentHasNoBlankFirstLine(t *testing.T) {
	lines := renderCalloutStripped(t, map[string]any{
		"type": "callout", "tone": "info",
		"slots": calloutBodySlot(),
	}, 60)
	if len(lines) == 0 {
		t.Fatal("callout with a body rendered nothing")
	}
	if strings.TrimSpace(strings.TrimPrefix(lines[0], "▌")) == "" {
		t.Fatalf("first line is an empty bar line:\n%s", strings.Join(lines, "\n"))
	}
	if !strings.Contains(lines[0], "First item") {
		t.Fatalf("first line should be the first body block, got %q", lines[0])
	}
}

func TestCalloutBodyRendersOnNarrowPath(t *testing.T) {
	lines := renderCalloutStripped(t, map[string]any{
		"type": "callout", "tone": "info",
		"content": []any{"Lead"},
		"slots":   calloutBodySlot(),
	}, MinWidth+2)
	joined := strings.Join(lines, "\n")
	for _, want := range []string{"Lead", "First item", "Second item", "Closing words"} {
		if !strings.Contains(joined, want) {
			t.Fatalf("narrow callout lost %q:\n%s", want, joined)
		}
	}
}

func TestCalloutWithoutSlotsIsUnchanged(t *testing.T) {
	reg := DefaultRegistry(DarkTheme())
	ctx := RenderCtx{Width: 60, Theme: DarkTheme()}
	plain := Block{Type: "callout", Attrs: map[string]any{
		"type": "callout", "tone": "warning", "title": "Heads up", "content": []any{"Lead"},
	}}
	emptyBody := Block{Type: "callout", Attrs: map[string]any{
		"type": "callout", "tone": "warning", "title": "Heads up", "content": []any{"Lead"},
		"slots": map[string]any{"body": []any{}},
	}}
	got := reg.Render(plain, ctx)
	if want := reg.Render(emptyBody, ctx); strings.Join(got, "\n") != strings.Join(want, "\n") {
		t.Fatalf("empty body changed the render:\n%q\nvs\n%q", got, want)
	}
	if len(got) != 1 || ansi.Strip(got[0]) != "▌ Heads up Lead" {
		t.Fatalf("no-slot callout should stay one bar line, got %q", got)
	}
	barStyle, bodyStyle := DarkTheme().Callout("warning")
	wantLine := barStyle.Render("▌") + " " + bodyStyle.Bold(true).Render("Heads up") + " " + reg.inline.Inline([]any{"Lead"}, ctx)
	if got[0] != wantLine {
		t.Fatalf("no-slot callout bytes moved:\n got %q\nwant %q", got[0], wantLine)
	}
}
