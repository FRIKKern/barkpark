package pdrender

import (
	"strings"
	"testing"

	"github.com/charmbracelet/x/ansi"
)

// An approval_status outside the four known values reads pending on every
// interactive card, as the web reader's chat_approval_status fold does, and the
// raw value (escape bytes included) never reaches the terminal.
func TestChatCardsFoldUnknownStatusToPending(t *testing.T) {
	reg := testRegistry()
	ctx := RenderCtx{Width: 80, Theme: DarkTheme(), Profile: NoColor}
	render := func(typ, status string) (raw, plain string) {
		b := Block{Type: typ, Attrs: map[string]any{
			"tool_name":       "Bash",
			"approval_status": status,
			"questions":       []any{map[string]any{"question": "Which?", "options": []any{"a"}}},
		}}
		raw = strings.Join(reg.Render(b, ctx), "\n")
		return raw, ansi.Strip(raw)
	}

	unknown := []string{"bogus-status", "\x1b]0;pwned\x07evil\x1b[2J"}
	for _, typ := range []string{"chat-approval", "chat-question", "chat-plan"} {
		for _, st := range unknown {
			raw, plain := render(typ, st)
			if !strings.Contains(plain, "pending") {
				t.Errorf("%s status %q: want pending, got %q", typ, st, plain)
			}
			if strings.Contains(raw, "bogus") || strings.Contains(raw, "pwned") || strings.Contains(raw, "evil") ||
				strings.Contains(raw, "\x07") || strings.Contains(raw, "\x1b]") || strings.Contains(raw, "\x1b[2J") {
				t.Errorf("%s status %q: raw status reached the output %q", typ, st, raw)
			}
			if typ == "chat-approval" && !strings.Contains(plain, "Allow Bash?") {
				t.Errorf("chat-approval status %q: want title Allow Bash?, got %q", st, plain)
			}
		}
	}

	known := map[string]string{"pending": "pending", "allowed": "✓ allowed", "denied": "⊘ denied", "canceled": "— canceled"}
	for _, typ := range []string{"chat-approval", "chat-question", "chat-plan"} {
		for st, label := range known {
			if _, plain := render(typ, st); !strings.Contains(plain, label) {
				t.Errorf("%s status %q: want label %q, got %q", typ, st, label, plain)
			}
		}
	}
	if _, plain := render("chat-approval", "allowed"); strings.Contains(plain, "Allow Bash?") {
		t.Errorf("chat-approval allowed: title should be the bare tool, got %q", plain)
	}
}
