package pdrender

import (
	"strings"
	"testing"
)

// An eyebrow stored as an inline `content` array (the canvas's own shape) must
// draw its words, as the web render does, not a blank kicker.
func TestEyebrowReadsContentFirst(t *testing.T) {
	reg := testRegistry()
	ctx := RenderCtx{Width: 80, Theme: DarkTheme(), Profile: NoColor}

	stored := Block{Type: "eyebrow", Attrs: map[string]any{
		"content": []any{map[string]any{"type": "text", "text": "Dispatches"}},
	}}
	if out := strings.Join(reg.Render(stored, ctx), "\n"); !strings.Contains(out, "D I S P A T C H E S") {
		t.Fatalf("content eyebrow should draw D I S P A T C H E S, got:\n%q", out)
	}

	marked := Block{Type: "eyebrow", Attrs: map[string]any{
		"content": []any{
			map[string]any{"type": "text", "text": "Field ", "marks": []any{"strong"}},
			map[string]any{"type": "text", "text": "notes"},
		},
	}}
	if out := strings.Join(reg.Render(marked, ctx), "\n"); !strings.Contains(out, "F I E L D   N O T E S") {
		t.Fatalf("marks should flatten to plain text, got:\n%q", out)
	}

	// A block wrapper in the run is spliced in, as the web render does.
	wrapped := Block{Type: "eyebrow", Attrs: map[string]any{
		"content": []any{
			map[string]any{"type": "text", "value": "Dispatches"},
			map[string]any{"type": "paragraph", "content": []any{map[string]any{"type": "text", "value": " weekly"}}},
		},
	}}
	if out := strings.Join(reg.Render(wrapped, ctx), "\n"); !strings.Contains(out, "D I S P A T C H E S   W E E K L Y") {
		t.Fatalf("a paragraph wrapper's words should draw, got:\n%q", out)
	}

	flat := Block{Type: "eyebrow", Attrs: map[string]any{"text": "Dispatches"}}
	if out := strings.Join(reg.Render(flat, ctx), "\n"); !strings.Contains(out, "D I S P A T C H E S") {
		t.Fatalf("text-only eyebrow should draw as before, got:\n%q", out)
	}
}
