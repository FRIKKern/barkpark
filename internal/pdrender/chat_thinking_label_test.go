package pdrender

import (
	"strings"
	"testing"

	"github.com/charmbracelet/x/ansi"
)

// The chat-thinking row reads the words Studio's chat_thinking_html draws:
// "✻ thought for ~N tokens" for any integer count, 0 included, and "✻ thought"
// when tokens is not an integer. A settled block never reads "Thinking…".
func TestChatThinkingLabelMatchesStudio(t *testing.T) {
	reg := testRegistry()
	ctx := RenderCtx{Width: 80, Theme: DarkTheme(), Profile: NoColor}
	render := func(attrs map[string]any) string {
		return ansi.Strip(strings.Join(reg.Render(Block{Type: "chat-thinking", Attrs: attrs}, ctx), "\n"))
	}

	cases := []struct {
		name  string
		attrs map[string]any
		want  string
	}{
		{"int count", map[string]any{"tokens": 1200}, "✻ thought for ~1200 tokens"},
		{"json number count", map[string]any{"tokens": float64(1200)}, "✻ thought for ~1200 tokens"},
		{"zero count", map[string]any{"tokens": 0}, "✻ thought for ~0 tokens"},
		{"zero json number", map[string]any{"tokens": float64(0)}, "✻ thought for ~0 tokens"},
		{"missing tokens", map[string]any{}, "✻ thought"},
		{"string tokens", map[string]any{"tokens": "1200"}, "✻ thought"},
		{"fractional tokens", map[string]any{"tokens": 12.5}, "✻ thought"},
	}
	for _, c := range cases {
		got := strings.TrimSpace(render(c.attrs))
		if got != c.want {
			t.Errorf("%s: got %q, want %q", c.name, got, c.want)
		}
		if strings.Contains(got, "Thinking") {
			t.Errorf("%s: settled row reads Thinking…: %q", c.name, got)
		}
	}
}
