package pdrender

import "strings"

// ── blockquote ─────────────────────────────────────────────────────────
// Mirrors compose_block(blockquote) (compose.ex): a semantic attributed
// quotation, distinct from `pullquote`. The body reads a `content` inline
// array (else a bare `text` string), rendered italic + muted behind a left
// bar (▌ ), the same standfirst cue pullquote/ingress use since the terminal
// has no font weight to lean on. An optional `cite`/`attribution` renders as a
// dim `— Name` line under the quote. Empty body AND empty cite → nothing (an
// honest empty state, no phantom bar in the document flow).
type blockquoteRenderer struct{ ir InlineRenderer }

func (br blockquoteRenderer) Render(b Block, ctx RenderCtx) []string {
	body := br.ir.Inline(blockquoteNodes(b.Attrs), ctx)
	cite := sanitizeText(blockquoteCite(b.Attrs))
	if body == "" && cite == "" {
		return nil
	}

	const chrome = 2 // "▌ "
	inner := ctx.Width - chrome

	styled := ctx.Theme.Pullquote.Render(body)
	if inner < MinWidth {
		lines := wrapLines(styled, ctx.Width)
		if cite != "" {
			lines = append(lines, ctx.Theme.Dim.Render("— "+cite))
		}
		return lines
	}

	bar := ctx.Theme.PullquoteBar.Render("▌")
	out := make([]string, 0, 4)
	if body != "" {
		for _, line := range wrapLines(styled, inner) {
			out = append(out, bar+" "+line)
		}
	}
	if cite != "" {
		out = append(out, bar+" "+ctx.Theme.Dim.Render("— "+cite))
	}
	return out
}

// blockquoteNodes picks the quote body: a `content` inline-node array when
// present, else a bare `text` string wrapped as one node (the paragraph/heading
// authoring shape). Only a string `text` counts, as paragraph_inline/1 takes
// only a binary: a numeric `text` is no body. nil → the empty state.
func blockquoteNodes(m map[string]any) []any {
	if c := attrSlice(m, "content"); len(c) > 0 {
		return c
	}
	if t, ok := m["text"].(string); ok && t != "" {
		return []any{t}
	}
	return nil
}

// blockquoteCite mirrors blockquote_cite/1 (compose.ex): take `cite ||
// attribution` (Elixir `||` skips only nil and false, so a `cite` of "" wins
// over `attribution`), then keep it only when it is a non-blank string. A
// number, a blank string or anything else gives "" — no dangling dash line.
func blockquoteCite(m map[string]any) string {
	v := m["cite"]
	if v == nil || v == false {
		v = m["attribution"]
	}
	s, ok := v.(string)
	if !ok || strings.TrimSpace(s) == "" {
		return ""
	}
	return s
}
