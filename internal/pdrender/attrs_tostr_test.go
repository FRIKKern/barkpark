package pdrender

import (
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

// TestToStrCompositeIsBlank pins the stringish/1 mirror: a map or a list in a
// text field draws nothing, never Go's map[a:1] or [x y] spelling.
func TestToStrCompositeIsBlank(t *testing.T) {
	for _, v := range []any{
		map[string]any{"a": float64(1)},
		[]any{"x", "y"},
		[]string{"x"},
	} {
		if got := toStr(v); got != "" {
			t.Errorf("toStr(%#v) = %q, want \"\"", v, got)
		}
	}
	// Other scalar kinds still print.
	if got := toStr(int32(7)); got != "7" {
		t.Errorf("toStr(int32(7)) = %q, want %q", got, "7")
	}
}

// TestFieldStringObjectValueIsBlank: a field-string whose value is an object
// shows its label and a blank value, with no map[ dump.
func TestFieldStringObjectValueIsBlank(t *testing.T) {
	reg := testRegistry()
	b := Block{Type: "field-string", Attrs: map[string]any{
		"label": "Title", "value": map[string]any{"x": float64(1)},
	}}
	out := ansi.Strip(reg.RenderDoc([]Block{b}, RenderCtx{Width: 40, Theme: DarkTheme(), Profile: NoColor}))
	if !strings.Contains(out, "Title") {
		t.Fatalf("field label lost: %q", out)
	}
	if strings.Contains(out, "map[") || strings.Contains(out, "x:1") {
		t.Fatalf("object value dumped as Go text: %q", out)
	}
}

// TestBylineItemsSkipObjectItem: items [A, {x: 1}] draws "A · " — the object
// item is blank, as the web's stringish/1 makes it.
func TestBylineItemsSkipObjectItem(t *testing.T) {
	m := map[string]any{"items": []any{"A", map[string]any{"x": float64(1)}}}
	if got := bylineText(m); got != "A · " {
		t.Fatalf("bylineText = %q, want %q", got, "A · ")
	}
}
