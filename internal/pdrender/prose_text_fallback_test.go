package pdrender

import (
	"strings"
	"testing"

	"github.com/charmbracelet/x/ansi"
)

// Ingress and pullquote read their body the way paragraph does (the web's
// paragraph_inline): the `content` array first, else a non-blank string `text`.
func TestIngressAndPullquoteFallBackToText(t *testing.T) {
	reg := testRegistry()
	ctx := RenderCtx{Width: 60, Theme: DarkTheme(), Profile: NoColor}
	render := func(typ string, attrs map[string]any) string {
		return ansi.Strip(strings.Join(reg.Render(Block{Type: typ, Attrs: attrs}, ctx), "\n"))
	}

	for _, typ := range []string{"ingress", "pullquote"} {
		if out := render(typ, map[string]any{"text": "Lead"}); !strings.Contains(out, "Lead") {
			t.Fatalf("%s with only text should draw Lead, got %q", typ, out)
		}

		if out := render(typ, map[string]any{"text": 42}); strings.Contains(out, "42") {
			t.Fatalf("%s with a non-string text should stay empty, got %q", typ, out)
		}

		content := []any{map[string]any{"type": "text", "text": "From content"}}
		want := render(typ, map[string]any{"content": content})
		if !strings.Contains(want, "From content") {
			t.Fatalf("%s content array should draw its words, got %q", typ, want)
		}
		if got := render(typ, map[string]any{"content": content, "text": "Ignored"}); got != want {
			t.Fatalf("%s content array output changed with a text beside it:\ngot  %q\nwant %q", typ, got, want)
		}
	}
}
