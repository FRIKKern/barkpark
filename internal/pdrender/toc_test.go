package pdrender

import (
	"strings"
	"testing"

	"github.com/charmbracelet/x/ansi"
)

// TestTocRenderer proves the toc block renders its items THROUGH the registry
// — one assertion covering both the renderer and its DefaultRegistry
// registration, plus depth capping (a level-3 item is excluded at depth=2).
func TestTocRenderer(t *testing.T) {
	reg := testRegistry()
	b := Block{Type: "toc", Attrs: map[string]any{
		"items": []any{
			map[string]any{"text": "Getting started", "level": 2, "anchor": "getting-started"},
			map[string]any{"text": "Deep dive", "level": 3, "anchor": "deep-dive"},
		},
		"depth": 1,
	}}
	got := ansi.Strip(strings.Join(reg.Render(b, RenderCtx{Width: 60, Theme: DarkTheme(), Profile: NoColor}), "\n"))
	if !strings.Contains(got, "Getting started") {
		t.Fatalf("toc render missing top-level item, got %q", got)
	}
	if strings.Contains(got, "Deep dive") {
		t.Fatalf("toc render should have capped depth at 1, got %q", got)
	}
}

// TestTocRendererNumbered proves the hierarchical counter prefix.
func TestTocRendererNumbered(t *testing.T) {
	reg := testRegistry()
	b := Block{Type: "toc", Attrs: map[string]any{
		"numbered": true,
		"items": []any{
			map[string]any{"text": "One", "level": 2},
			map[string]any{"text": "One-A", "level": 3},
			map[string]any{"text": "Two", "level": 2},
		},
	}}
	got := ansi.Strip(strings.Join(reg.Render(b, RenderCtx{Width: 60, Theme: DarkTheme(), Profile: NoColor}), "\n"))
	for _, want := range []string{"1 One", "1.1 One-A", "2 Two"} {
		if !strings.Contains(got, want) {
			t.Fatalf("toc numbered render missing %q, got %q", want, got)
		}
	}
}

// TestTocRendererEmptyIsSilent pins the honest empty state: a
// toc block with no items contributes zero lines.
func TestTocRendererEmptyIsSilent(t *testing.T) {
	reg := testRegistry()
	b := Block{Type: "toc", Attrs: map[string]any{}}
	if lines := reg.Render(b, RenderCtx{Width: 60, Theme: DarkTheme(), Profile: NoColor}); len(lines) != 0 {
		t.Fatalf("empty toc should render nothing, got %d lines", len(lines))
	}
}

// TestTocRendererOutOfRangeLevels matches compose.ex toc_level/1: a level
// below 1 counts as level 1, so a level-0 item no longer drags the shallowest
// level down and hides a level-2 item at the default depth of 2.
func TestTocRendererOutOfRangeLevels(t *testing.T) {
	reg := testRegistry()
	render := func(items ...any) string {
		b := Block{Type: "toc", Attrs: map[string]any{"numbered": true, "items": items}}
		return ansi.Strip(strings.Join(reg.Render(b, RenderCtx{Width: 60, Theme: DarkTheme(), Profile: NoColor}), "\n"))
	}
	got := render(
		map[string]any{"text": "A", "level": 0},
		map[string]any{"text": "B", "level": 2},
	)
	for _, want := range []string{"1 A", "1.1 B"} {
		if !strings.Contains(got, want) {
			t.Fatalf("toc with levels 0 and 2 missing %q, got %q", want, got)
		}
	}
	neg := render(map[string]any{"text": "A", "level": -3}, map[string]any{"text": "B", "level": 2})
	one := render(map[string]any{"text": "A", "level": 1}, map[string]any{"text": "B", "level": 2})
	if neg != one {
		t.Fatalf("level -3 should render like level 1:\n got %q\nwant %q", neg, one)
	}
}

func TestTocLevel(t *testing.T) {
	cases := []struct {
		in   any
		want int
	}{
		{2, 2}, {0, 1}, {-3, 1}, {float64(3), 3}, {2.5, 1}, {"4", 4},
		{"2abc", 2}, {"+2", 2}, {"-1", 1}, {"x", 1}, {" 2", 1}, {nil, 1},
	}
	for _, c := range cases {
		if got := tocLevel(c.in); got != c.want {
			t.Errorf("tocLevel(%#v) = %d, want %d", c.in, got, c.want)
		}
	}
}
