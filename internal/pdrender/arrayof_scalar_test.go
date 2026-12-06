package pdrender

import (
	"strings"
	"testing"

	"github.com/charmbracelet/x/ansi"
)

func renderArrayOf(t *testing.T, value any) string {
	t.Helper()
	reg := testRegistry()
	b := Block{Type: "arrayOf", Attrs: map[string]any{"type": "arrayOf", "label": "Tags", "value": value}}
	return ansi.Strip(strings.Join(reg.Render(b, RenderCtx{Width: 60, Theme: DarkTheme(), Profile: NoColor}), "\n"))
}

// A lone non-list value draws as item 1, as the web's List.wrap does; null
// stays the empty dash.
func TestArrayOfWrapsASingleNonListValue(t *testing.T) {
	cases := []struct {
		name  string
		value any
		want  string
	}{
		{"scalar", "solo", "1. solo"},
		{"map", map[string]any{"a": 1}, "1. a: 1"},
	}
	for _, c := range cases {
		got := renderArrayOf(t, c.value)
		if !strings.Contains(got, c.want) {
			t.Errorf("%s: want %q, got:\n%s", c.name, c.want, got)
		}
	}

	got := renderArrayOf(t, nil)
	if !strings.Contains(got, "—") || strings.Contains(got, "1. ") {
		t.Errorf("null: want the dash and no item, got:\n%s", got)
	}
}
