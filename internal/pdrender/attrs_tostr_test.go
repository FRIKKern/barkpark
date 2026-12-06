package pdrender

import (
	"strconv"
	"strings"
	"testing"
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

func TestToStrGivesBlankForMapsAndLists(t *testing.T) {
	for _, v := range []any{map[string]any{"a": 1.0}, []any{"x", "y"}} {
		if got := toStr(v); got != "" {
			t.Errorf("toStr(%#v) = %q, want \"\"", v, got)
		}
	}
	if got := toStr(float32(1.5)); got != "1.5" {
		t.Errorf("toStr(float32 1.5) = %q, want %q", got, "1.5")
	}
}

func TestObjectValuedTextShowsNoGoDump(t *testing.T) {
	reg := testRegistry()
	field := renderBlock(reg, Block{Type: "field-string", Attrs: map[string]any{
		"label": "Title", "value": map[string]any{"x": 1.0},
	}}, 60)
	if strings.Contains(field, "map[") || !strings.Contains(field, "Title") {
		t.Errorf("field-string with an object value:\n%s", field)
	}
	byline := renderBlock(reg, Block{Type: "byline", Attrs: map[string]any{
		"items": []any{"A", map[string]any{"x": 1.0}},
	}}, 60)
	if strings.Contains(byline, "map[") || !strings.Contains(byline, "A ·") {
		t.Errorf("byline with an object item:\n%s", byline)
	}
}
