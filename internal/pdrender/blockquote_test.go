package pdrender

import (
	"strings"
	"testing"

	"github.com/charmbracelet/x/ansi"
)

// TestBlockquoteRenderer proves the blockquote block renders its text
// THROUGH the registry — one assertion covering both the renderer and its
// DefaultRegistry registration.
func TestBlockquoteRenderer(t *testing.T) {
	reg := testRegistry()
	b := Block{Type: "blockquote", Attrs: map[string]any{"text": "hello from blockquote"}}
	got := ansi.Strip(strings.Join(reg.Render(b, RenderCtx{Width: 60, Theme: DarkTheme(), Profile: NoColor}), "\n"))
	if !strings.Contains(got, "hello from blockquote") {
		t.Fatalf("blockquote render missing text, got %q", got)
	}
}

// TestBlockquoteRendererEmptyIsSilent pins the honest empty state: a
// blockquote block with no text contributes zero lines.
func TestBlockquoteRendererEmptyIsSilent(t *testing.T) {
	reg := testRegistry()
	b := Block{Type: "blockquote", Attrs: map[string]any{}}
	if lines := reg.Render(b, RenderCtx{Width: 60, Theme: DarkTheme(), Profile: NoColor}); len(lines) != 0 {
		t.Fatalf("empty blockquote should render nothing, got %d lines", len(lines))
	}
}

// TestBlockquoteContentAndCite proves the grown blockquote renders an inline
// `content` body AND the optional attribution — the real prod quote shape.
func TestBlockquoteContentAndCite(t *testing.T) {
	reg := testRegistry()
	b := Block{Type: "blockquote", Attrs: map[string]any{
		"content": []any{map[string]any{"type": "text", "value": "Invent the future."}},
		"cite":    "Alan Kay",
	}}
	got := ansi.Strip(strings.Join(reg.Render(b, RenderCtx{Width: 60, Theme: DarkTheme(), Profile: NoColor}), "\n"))
	if !strings.Contains(got, "Invent the future.") {
		t.Fatalf("blockquote content missing, got %q", got)
	}
	if !strings.Contains(got, "Alan Kay") {
		t.Fatalf("blockquote cite missing, got %q", got)
	}
}

// TestListVariantAndQuoteAliases proves the authoring-drift aliases dispatch
// through the registry: the list-variant spellings render their items, the
// numbered_list alias forces ordering (a "1." prefix), and `quote` renders as a
// blockquote. This is the Go twin of the compose.ex alias choke point.
func TestListVariantAndQuoteAliases(t *testing.T) {
	reg := testRegistry()
	ctx := RenderCtx{Width: 60, Theme: DarkTheme(), Profile: NoColor}

	for _, typ := range []string{"bulletList", "bullet_list", "bulleted-list", "bulleted_list"} {
		b := Block{Type: typ, Attrs: map[string]any{
			"items": []any{[]any{map[string]any{"type": "text", "value": "point one"}}},
		}}
		got := ansi.Strip(strings.Join(reg.Render(b, ctx), "\n"))
		if !strings.Contains(got, "point one") {
			t.Fatalf("alias %q dropped its item, got %q", typ, got)
		}
		if !strings.Contains(got, "•") {
			t.Fatalf("alias %q lost the unordered bullet, got %q", typ, got)
		}
	}

	// numbered_list → ordered list (a "1." prefix appears).
	num := Block{Type: "numbered_list", Attrs: map[string]any{
		"items": []any{[]any{map[string]any{"type": "text", "value": "first"}}},
	}}
	got := ansi.Strip(strings.Join(reg.Render(num, ctx), "\n"))
	if !strings.Contains(got, "1.") {
		t.Fatalf("numbered_list alias not ordered, got %q", got)
	}

	// bullet_list items persisted as JSON-encoded strings decode to real inline.
	jsonItems := Block{Type: "bullet_list", Attrs: map[string]any{
		"items": []any{`[{"type":"text","value":"decoded item"}]`},
	}}
	gotJSON := ansi.Strip(strings.Join(reg.Render(jsonItems, ctx), "\n"))
	if !strings.Contains(gotJSON, "decoded item") || strings.Contains(gotJSON, "{\"type\"") {
		t.Fatalf("JSON-string list item not decoded, got %q", gotJSON)
	}

	// quote → blockquote.
	q := Block{Type: "quote", Attrs: map[string]any{
		"content": []any{map[string]any{"type": "text", "value": "quoted words"}},
	}}
	gotQ := ansi.Strip(strings.Join(reg.Render(q, ctx), "\n"))
	if !strings.Contains(gotQ, "quoted words") {
		t.Fatalf("quote alias did not render as blockquote, got %q", gotQ)
	}
}

// TestBlockquoteCiteMatchesCompose pins blockquote_cite/1 and
// paragraph_inline/1 (compose.ex): the attribution is `cite || attribution`
// kept only as a non-blank string, and only a string `text` is a body.
func TestBlockquoteCiteMatchesCompose(t *testing.T) {
	reg := testRegistry()
	ctx := RenderCtx{Width: 60, Theme: DarkTheme(), Profile: NoColor}
	body := []any{map[string]any{"type": "text", "value": "Invent the future."}}

	cases := []struct {
		name     string
		attrs    map[string]any
		wantDash bool
		wantText string
		wantNone bool
	}{
		{name: "numeric cite", attrs: map[string]any{"content": body, "cite": float64(42)}},
		{name: "blank cite", attrs: map[string]any{"content": body, "cite": "   "}},
		{name: "empty cite beats attribution", attrs: map[string]any{"content": body, "cite": "", "attribution": "X"}},
		{name: "numeric text, no cite", attrs: map[string]any{"text": float64(42)}, wantNone: true},
		{name: "named cite", attrs: map[string]any{"content": body, "cite": "Alan Kay"}, wantDash: true, wantText: "— Alan Kay"},
		{name: "attribution when cite missing", attrs: map[string]any{"content": body, "attribution": "X"}, wantDash: true, wantText: "— X"},
	}
	for _, tc := range cases {
		lines := reg.Render(Block{Type: "blockquote", Attrs: tc.attrs}, ctx)
		if tc.wantNone {
			if len(lines) != 0 {
				t.Fatalf("%s: want nothing, got %q", tc.name, lines)
			}
			continue
		}
		got := ansi.Strip(strings.Join(lines, "\n"))
		if has := strings.Contains(got, "—"); has != tc.wantDash {
			t.Fatalf("%s: dash line = %v, want %v; got %q", tc.name, has, tc.wantDash, got)
		}
		if tc.wantText != "" && !strings.Contains(got, tc.wantText) {
			t.Fatalf("%s: want %q, got %q", tc.name, tc.wantText, got)
		}
	}
}

// TestBlockquoteLongCiteWraps pins the attribution inside the terminal width:
// a long cite wraps under the quote bar on the wide path, and a cite-only
// quote on the narrow path starts with the dash cite, not a blank line.
func TestBlockquoteLongCiteWraps(t *testing.T) {
	reg := testRegistry()
	cite := strings.TrimSpace(strings.Repeat("Ada Lovelace ", 10)[:120])
	b := Block{Type: "blockquote", Attrs: map[string]any{"text": "Short quote.", "cite": cite}}
	lines := reg.Render(b, RenderCtx{Width: 40, Theme: DarkTheme(), Profile: NoColor})
	citeLines := 0
	inCite := false
	for _, raw := range lines {
		line := ansi.Strip(raw)
		if wd := ansi.StringWidth(line); wd > 40 {
			t.Fatalf("line wider than 40 (%d): %q", wd, line)
		}
		if strings.Contains(line, "—") {
			inCite = true
		}
		if inCite {
			citeLines++
			if !strings.HasPrefix(line, "▌ ") {
				t.Fatalf("cite line lost the quote bar: %q", line)
			}
		}
	}
	if citeLines < 2 {
		t.Fatalf("want the 120-char cite wrapped over several lines, got %d: %q", citeLines, lines)
	}

	only := Block{Type: "blockquote", Attrs: map[string]any{"cite": "Alan Kay"}}
	narrow := reg.Render(only, RenderCtx{Width: 15, Theme: DarkTheme(), Profile: NoColor})
	if len(narrow) == 0 || !strings.HasPrefix(ansi.Strip(narrow[0]), "— Alan") {
		t.Fatalf("cite-only quote at width 15 should start with the dash cite, got %q", narrow)
	}
	for _, raw := range narrow {
		if wd := ansi.StringWidth(ansi.Strip(raw)); wd > 15 {
			t.Fatalf("narrow line wider than 15 (%d): %q", wd, raw)
		}
	}
}
