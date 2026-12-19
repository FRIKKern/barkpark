package pdrender

import (
	"encoding/json"
	"fmt"
	"os"
	"strings"
	"testing"

	"github.com/charmbracelet/lipgloss"
)

// safeURLCases is the pack's URL allowlist, one row per href: out is the URL a
// renderer writes, or null when it refuses (sanitizeURL returns ""). The rows
// live once, there; Render.Util.safe_url/1's test and the editor's read them too.
const safeURLCases = "../../api/priv/portable_doc/spec/safe-url.cases.json"

// TestSanitizeURLPackCases checks sanitizeURL against every row of the pack's
// safe-url cases. A non-string href reaches sanitizeURL through attrStr, the way
// every caller reads one, so those rows run through it as well.
func TestSanitizeURLPackCases(t *testing.T) {
	raw, err := os.ReadFile(safeURLCases)
	if err != nil {
		t.Fatalf("read the pack's safe-url cases: %v", err)
	}
	var pack struct {
		Cases []struct {
			Group string  `json:"group"`
			Href  any     `json:"href"`
			Out   *string `json:"out"`
		} `json:"cases"`
	}
	if err := json.Unmarshal(raw, &pack); err != nil {
		t.Fatalf("parse %s: %v", safeURLCases, err)
	}
	kept, refused := 0, 0
	for i, c := range pack.Cases {
		want := ""
		if c.Out != nil {
			want = *c.Out
			kept++
		} else {
			refused++
		}
		in := attrStr(map[string]any{"href": c.Href}, "href")
		if got := sanitizeURL(in); got != want {
			t.Errorf("row %d (%s): sanitizeURL(%q) = %q, want %q", i+1, c.Group, in, got, want)
		}
	}
	// A file that lost its rows, or its kept or refused half, would pass every row and prove nothing.
	if kept == 0 || refused == 0 {
		t.Fatalf("%s holds %d kept and %d refused rows; it needs both", safeURLCases, kept, refused)
	}
}

func TestLinkC1ControlsCannotEscapeOSC8Framing(t *testing.T) {
	reg := testRegistry()
	// Keep OSC 8 enabled via RenderCtx, but suppress unrelated SGR styling so
	// exact equality proves both the framing and the visible text survive.
	lipgloss.SetColorProfile(3)
	t.Cleanup(func() { lipgloss.SetColorProfile(3) })
	for r := rune(0x80); r <= 0x9f; r++ {
		t.Run(fmt.Sprintf("U+%04X", r), func(t *testing.T) {
			nodes := []any{map[string]any{
				"type": "link", "href": "https://example.com/a" + string(r) + "b",
				"children": []any{map[string]any{"type": "text", "value": "go" + string(r) + "世界"}},
			}}
			out := reg.Inline(nodes, RenderCtx{Width: 100, Theme: DarkTheme(), Profile: ANSI256})
			want := "\x1b]8;;https://example.com/ab\x1b\\go世界\x1b]8;;\x1b\\"
			if out != want {
				t.Errorf("OSC 8 framing or sanitized content differs: got %q, want %q", out, want)
			}
		})
	}
}

// osc8Injection is a document-controlled URL carrying the three control bytes an
// attacker uses to break out of an OSC 8 sequence: \x1b (ESC, starts an escape /
// with \\ forms the ST terminator), \x07 (BEL, the alt OSC terminator), and \n.
const osc8Injection = "https://x\x1b\x07\nevil.com"
const osc8Clean = "https://xevil.com"

// assertNoInjection asserts the rendered OSC 8 output carries only the two
// framing ST sequences the renderer itself emits — no URL-injected \x1b\\ and no
// \x07 byte leaking into the terminal.
func assertNoInjection(t *testing.T, out string) {
	t.Helper()
	if strings.Contains(out, "\x07") {
		t.Errorf("BEL byte leaked from URL into output: %q", out)
	}
	// The renderer emits exactly two ST bytes: the opener's terminator and the
	// closer's terminator. A URL-injected ST would push the count higher.
	if n := strings.Count(out, "\x1b\\"); n != 2 {
		t.Errorf("expected 2 framing ST sequences, got %d: %q", n, out)
	}
	if !strings.Contains(out, "\x1b]8;;"+osc8Clean+"\x1b\\") {
		t.Errorf("expected sanitized href in OSC 8 opener, got %q", out)
	}
}

// TestLinkSanitizesHref checks an inline link href with terminal control bytes
// is cleaned before it is spliced into the OSC 8 hyperlink.
func TestLinkSanitizesHref(t *testing.T) {
	reg := testRegistry()
	nodes := []any{
		map[string]any{
			"type":     "link",
			"href":     osc8Injection,
			"children": []any{map[string]any{"type": "text", "value": "go"}},
		},
	}
	out := reg.Inline(nodes, RenderCtx{Width: 40, Theme: DarkTheme(), Profile: ANSI256})
	assertNoInjection(t, out)
}

// TestAsciicastSanitizesSrc checks the asciicast placeholder src is cleaned
// before it is spliced into the OSC 8 hyperlink.
func TestAsciicastSanitizesSrc(t *testing.T) {
	reg := testRegistry()
	block := Block{Type: "asciicast", Attrs: map[string]any{
		"type": "asciicast", "src": osc8Injection,
	}}
	out := strings.Join(reg.Render(block, RenderCtx{Width: 60, Theme: DarkTheme(), Profile: ANSI256}), "\n")
	assertNoInjection(t, out)
}

// TestActionSanitizesHref checks the action CTA href is cleaned before it is
// spliced into the OSC 8 hyperlink (same OSC 8 emitter family as link/asciicast).
func TestActionSanitizesHref(t *testing.T) {
	reg := testRegistry()
	block := Block{Type: "action", Attrs: map[string]any{
		"type": "action", "label": "Go", "href": osc8Injection, "priority": "primary",
	}}
	out := strings.Join(reg.Render(block, RenderCtx{Width: 40, Theme: DarkTheme(), Profile: ANSI256}), "\n")
	assertNoInjection(t, out)
}

// TestImageSanitizesAlt checks the image placeholder's document-controlled alt
// text is cleaned before it is spliced into the styled placeholder line — an
// alt of "a\x1b[2Jb" (ESC clears the reader's terminal) must not leak any ESC
// byte, while the surrounding visible text survives. The color profile is pinned
// to Ascii so lipgloss emits no styling escapes of its own; the only possible
// \x1b in the output would be the injected one.
func TestImageSanitizesAlt(t *testing.T) {
	reg := testRegistry()       // note: testRegistry sets the profile to TrueColor, so pin it after
	lipgloss.SetColorProfile(3) // termenv.Ascii — no SGR styling escapes
	t.Cleanup(func() { lipgloss.SetColorProfile(3) })

	block := Block{Type: "image", Attrs: map[string]any{
		"type": "image", "alt": "a\x1b[2Jb",
	}}
	out := strings.Join(reg.Render(block, RenderCtx{Width: 40, Theme: DarkTheme(), Profile: NoColor}), "\n")
	if strings.ContainsRune(out, 0x1b) {
		t.Errorf("ESC byte leaked from alt into output: %q", out)
	}
	if !strings.Contains(out, "a") || !strings.Contains(out, "b") {
		t.Errorf("expected sanitized alt text (a…b) in output, got %q", out)
	}
}
