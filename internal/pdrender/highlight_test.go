package pdrender

import (
	"testing"

	"github.com/charmbracelet/lipgloss"
	"github.com/charmbracelet/x/ansi"
	"github.com/muesli/termenv"
)

// renderInlineColour draws one inline node with colour forced on, so a style
// difference shows up as different SGR bytes.
func renderInlineColour(t *testing.T, node any) string {
	t.Helper()
	old := lipgloss.ColorProfile()
	lipgloss.SetColorProfile(termenv.TrueColor)
	t.Cleanup(func() { lipgloss.SetColorProfile(old) })
	ir := InlineRenderer{theme: DarkTheme()}
	return ir.Inline([]any{node}, RenderCtx{})
}

// A highlight node (==text==) draws in a style unlike plain body text, as the
// web render paints it as a <mark>, and keeps its words.
func TestHighlightNodeIsStyled(t *testing.T) {
	plain := renderInlineColour(t, map[string]any{"type": "text", "value": "marked"})
	got := renderInlineColour(t, map[string]any{
		"type":     "highlight",
		"children": []any{map[string]any{"type": "text", "value": "marked"}},
	})
	if ansi.Strip(got) != "marked" {
		t.Fatalf("highlight node should keep its text, got %q", ansi.Strip(got))
	}
	if got == plain {
		t.Fatalf("highlight node renders like plain text: %q", got)
	}
}

// A highlight mark on a text leaf draws in a style unlike plain body text and
// keeps its words; it also stacks with another mark.
func TestHighlightMarkIsStyled(t *testing.T) {
	plain := renderInlineColour(t, map[string]any{"type": "text", "value": "marked"})
	got := renderInlineColour(t, map[string]any{
		"type": "text", "value": "marked", "marks": []any{map[string]any{"type": "highlight"}},
	})
	if ansi.Strip(got) != "marked" {
		t.Fatalf("highlight mark should keep its text, got %q", ansi.Strip(got))
	}
	if got == plain {
		t.Fatalf("highlight mark renders like plain text: %q", got)
	}
	bold := renderInlineColour(t, map[string]any{"type": "text", "value": "marked", "marks": []any{"strong"}})
	both := renderInlineColour(t, map[string]any{"type": "text", "value": "marked", "marks": []any{"strong", "highlight"}})
	if both == bold || both == got {
		t.Fatalf("strong + highlight should differ from each alone: %q", both)
	}
}
