package pdrender

import (
	"strings"
	"testing"

	"github.com/charmbracelet/lipgloss"
	"github.com/charmbracelet/x/ansi"
	"github.com/muesli/termenv"
)

// renderChip draws one inline `chip` node with colour forced on, so tone
// differences show up as different SGR bytes.
func renderChip(t *testing.T, node map[string]any) string {
	t.Helper()
	old := lipgloss.ColorProfile()
	lipgloss.SetColorProfile(termenv.TrueColor)
	t.Cleanup(func() { lipgloss.SetColorProfile(old) })
	ir := InlineRenderer{theme: DarkTheme()}
	return ir.Inline([]any{node}, RenderCtx{})
}

// A scorecard chip shows its text and its note, as the web render does.
func TestChipShowsTextAndNote(t *testing.T) {
	got := ansi.Strip(renderChip(t, map[string]any{
		"type": "chip", "tone": "danger", "text": "Fail", "note": "2 of 5",
	}))
	if !strings.Contains(got, "Fail") || !strings.Contains(got, "2 of 5") {
		t.Fatalf("chip should show Fail and 2 of 5, got %q", got)
	}
	if strings.Index(got, "Fail") > strings.Index(got, "2 of 5") {
		t.Fatalf("note should follow the text, got %q", got)
	}
}

// An unknown tone draws in the neutral colour, never info.
func TestChipUnknownToneIsNeutral(t *testing.T) {
	chip := func(tone string) string {
		return renderChip(t, map[string]any{"type": "chip", "tone": tone, "text": "Fail"})
	}
	neutral, info := chip("neutral"), chip("info")
	if neutral == info {
		t.Fatalf("control: neutral and info render alike (%q); the check below would be vacuous", neutral)
	}
	if bogus := chip("bogus"); bogus != neutral {
		t.Fatalf("bogus tone should render as neutral:\n got  %q\n want %q", bogus, neutral)
	}
	if danger := chip("danger"); danger == neutral {
		t.Fatalf("danger tone should not render as neutral: %q", danger)
	}
}
