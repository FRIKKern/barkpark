package pdrender

import (
	"testing"

	"github.com/charmbracelet/lipgloss"
	"github.com/muesli/termenv"
)

// The heading styles differ only by color, so force TrueColor: under NoColor
// every level would render the same bytes and the tests would prove nothing.
func renderHeadingAt(t *testing.T, level any) string {
	t.Helper()
	old := lipgloss.ColorProfile()
	lipgloss.SetColorProfile(termenv.TrueColor)
	t.Cleanup(func() { lipgloss.SetColorProfile(old) })
	blocks := []Block{{
		Type:  "heading",
		Attrs: map[string]any{"type": "heading", "level": level, "text": "Deep heading"},
	}}
	return DefaultRegistry(DarkTheme()).RenderDoc(blocks, RenderCtx{
		Width: 80, Theme: DarkTheme(), Profile: TrueColor,
	})
}

// Levels 4..6 draw in the L3 style, never in the louder L2 style.
func TestHeadingLevelsFourToSixDrawAsLevelThree(t *testing.T) {
	l2 := renderHeadingAt(t, 2)
	l3 := renderHeadingAt(t, 3)
	if l2 == l3 {
		t.Fatalf("level 2 and level 3 render the same bytes; the test cannot tell them apart: %q", l2)
	}
	for _, level := range []any{4, 5, 6, "5", float64(4)} {
		got := renderHeadingAt(t, level)
		if got != l3 {
			t.Errorf("level %#v: want the level 3 bytes %q, got %q", level, l3, got)
		}
		if got == l2 {
			t.Errorf("level %#v draws as level 2", level)
		}
	}
}

// Levels outside 1..6 still fall back to 2.
func TestHeadingLevelsOutOfRangeStillDrawAsLevelTwo(t *testing.T) {
	l2 := renderHeadingAt(t, 2)
	for _, level := range []any{0, 7, -1, "7", "x"} {
		if got := renderHeadingAt(t, level); got != l2 {
			t.Errorf("level %#v: want the level 2 bytes %q, got %q", level, l2, got)
		}
	}
}
