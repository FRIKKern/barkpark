package pdrender

import (
	"encoding/json"
	"strconv"
	"strings"
	"testing"

	"github.com/charmbracelet/x/ansi"
)

func TestToStrFloat64(t *testing.T) {
	// Small integers still render clean, without a ".0".
	if got := toStr(float64(42)); got != "42" {
		t.Errorf("toStr(42.0) = %q, want %q", got, "42")
	}

	// Values too large for int64 must fall through to FormatFloat rather than
	// overflowing int64(x) — which is implementation-defined in Go.
	want := strconv.FormatFloat(1e19, 'g', -1, 64)
	if got := toStr(float64(1e19)); got != want {
		t.Errorf("toStr(1e19) = %q, want %q", got, want)
	}
}

// TestToStrNonScalarIsBlank pins the web's stringish/1: a map or a list is "",
// never Go's %v spelling (map[a:1], [x y]).
func TestToStrNonScalarIsBlank(t *testing.T) {
	cases := map[string]any{
		"map":   map[string]any{"a": 1.0},
		"list":  []any{"x", "y"},
		"empty": map[string]any{},
	}
	for name, v := range cases {
		if got := toStr(v); got != "" {
			t.Errorf("toStr(%s) = %q, want \"\"", name, got)
		}
	}
	if got := toStr(json.Number("7")); got != "7" {
		t.Errorf("toStr(json.Number(7)) = %q, want %q (Stringer case kept)", got, "7")
	}
}

// TestFieldStringObjectValueShowsBlank: a field-string whose value is an object
// draws its label and a blank value, not map[...].
func TestFieldStringObjectValueShowsBlank(t *testing.T) {
	reg := testRegistry()
	blocks := []Block{{Type: "field-string", Attrs: map[string]any{
		"label": "Title", "value": map[string]any{"x": 1.0},
	}}}
	out := ansi.Strip(reg.RenderDoc(blocks, RenderCtx{Width: 60, Theme: DarkTheme(), Profile: NoColor}))
	if !strings.Contains(out, "Title") {
		t.Fatalf("label missing: %q", out)
	}
	if strings.Contains(out, "map[") || strings.Contains(out, "x:1") {
		t.Errorf("object value dumped as Go text: %q", out)
	}
}

// TestBylineItemsSkipObjectItem: items [A, {x: 1}] joins to "A · ", as the web does.
func TestBylineItemsSkipObjectItem(t *testing.T) {
	got := bylineText(map[string]any{"items": []any{"A", map[string]any{"x": 1.0}}})
	if got != "A · " {
		t.Errorf("bylineText = %q, want %q", got, "A · ")
	}
}
