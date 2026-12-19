package pdrender

import (
	"encoding/json"
	"fmt"
	"strings"

	"github.com/charmbracelet/lipgloss"
)

// Inline renders a run of inline nodes to ONE styled ANSI string (no wrapping).
// It is a faithful port of compose_inline/2 + apply_marks/3 in render.ex:
//
//   - text (+ marks bold/italic/underline/strike/code/link) — marks applied
//     RIGHT-TO-LEFT so the FIRST mark in the list ends up OUTERMOST (matches
//     ProseMirror's serializer order, and the Elixir Enum.reverse |> reduce).
//   - strong / em — recurse into children, wrap bold / italic.
//   - code — a leaf inline chip (subtle bg + the theme's InlineCode style).
//   - link — NON-recursive: a link nested in a link flattens to plain text.
//   - bare strings / numbers — coerced to a text node (compose_inline tolerance).
//
// The block renderer then word-wraps the returned string to its known width.
func (ir InlineRenderer) Inline(nodes []any, ctx RenderCtx) string {
	var b strings.Builder
	for _, n := range unwrapBlockWrappers(nodes) {
		b.WriteString(ir.node(n, ctx, false, 0))
	}
	return b.String()
}

// unwrapBlockWrappers splices a BLOCK-level node that is sitting inside an
// INLINE array — `{"type":"paragraph","content":[…]}` or
// `{"type":"list-item","content":[…]}` — down to its `content`, because such a
// node carries its text ONE LEVEL DEEPER than the inline walk looks: `typed`'s
// default arm reads only `children`, finds none, and the whole node composes to
// "". Measured 2026-09-02 on the live corpus: 75 list items across 4 published
// papers rendered as an empty bullet with their prose intact in storage.
//
// This is the Go leg of the law `Render.Inline.unwrap_block_wrappers/1` set in
// inline.ex (PR #15701) and `unwrapBlockWrappers` in
// js/packages/react/src/inline.tsx. All three answer to ONE fixture,
// api/test/support/fixtures/inline-block-wrapper.json, read here by
// inline_block_wrapper_parity_test.go.
//
// ONE LEVEL, and only when `content` is a NON-EMPTY list — a wrapper with empty
// content keeps today's behaviour, and anything nesting deeper is a separate
// finding, not something to recurse into here. Keyed on `content` rather than on
// a type allowlist because no inline node type in this file reads `content` at
// all (inline nodes carry `value`, `text`, `children` and marks), so the key
// cannot shadow a legitimate inline node while it does catch a block wrapper
// this corpus has not produced yet.
//
// It belongs to the RUN walk (Inline) only. `ir.children` — a mark node's own
// children walk — is deliberately NOT unwrapped, mirroring the Elixir twin,
// where `strong`/`em`/`link` map `compose_inline/2` over their children rather
// than routing them back through `compose_inline_children/1`.
func unwrapBlockWrappers(nodes []any) []any {
	// Pre-scan so the overwhelmingly common wrapper-free run keeps its backing
	// array instead of allocating a copy on every inline run in the document.
	found := false
	for _, n := range nodes {
		if blockWrapperContent(n) != nil {
			found = true
			break
		}
	}
	if !found {
		return nodes
	}
	out := make([]any, 0, len(nodes)+1)
	for _, n := range nodes {
		if inner := blockWrapperContent(n); inner != nil {
			out = append(out, inner...)
			continue
		}
		out = append(out, n)
	}
	return out
}

// blockWrapperContent returns a node's `content` when it is a NON-EMPTY list,
// else nil — the single predicate the unwrap is keyed on.
func blockWrapperContent(n any) []any {
	m, ok := n.(map[string]any)
	if !ok {
		return nil
	}
	inner, ok := m["content"].([]any)
	if !ok || len(inner) == 0 {
		return nil
	}
	return inner
}

// node renders a single inline node. insideLink tracks whether we are already
// within a link so a nested link can flatten (the model keeps links
// non-recursive).
func (ir InlineRenderer) node(n any, ctx RenderCtx, insideLink bool, depth int) string {
	if depth >= maxNestDepth && isInlineWrapper(n) {
		return cutInline(n, depth)
	}
	switch v := n.(type) {
	case string:
		// Bare string → a text node with no marks.
		return sanitizeDisplayText(v)
	case float64, int, int64, bool:
		return toStr(v)
	case fmt.Stringer:
		return v.String()
	case []any:
		// A bare ARRAY where an inline node was expected (`content: [[{text…}]]`
		// — flattened one level too shallow by an upstream author path). Both
		// twins already survive it and this reader alone returned "" (the text
		// VANISHED in the TUI): inline.ex `compose_inline(l) when is_list(l)`
		// wraps the composed children in a PdText, and inline.tsx renderInline
		// does `if (Array.isArray(node)) return \`<span>${renderInlines(node)}</span>\``.
		// The TUI has no wrapper element, so the children render in place.
		var b strings.Builder
		for _, child := range v {
			b.WriteString(ir.node(child, ctx, insideLink, depth+1))
		}
		return b.String()
	case map[string]any:
		return ir.typed(v, ctx, insideLink, depth)
	default:
		return ""
	}
}

// typed dispatches a map-shaped inline node by its "type" discriminator.
func (ir InlineRenderer) typed(n map[string]any, ctx RenderCtx, insideLink bool, depth int) string {
	switch attrStr(n, "type") {
	case "text":
		marks := attrSlice(n, "marks")
		// Dual-read "value" || legacy "text": raw mutate writers persisted text
		// leaves keyed {"type":"text","text":…}; the Hollow predicate counts both
		// spellings as content, so the renderers must agree or such a paper reads
		// as structure with zero prose. Mirrors compose_inline in the Elixir twin
		// (render/inline.ex).
		// A valueref, wikilink, tag or blockref MARK (the editor's flat stored
		// form) draws through the matching node arm, as apply_mark/3 does.
		if node := markedLeafNode(attrStrFirst(n, "value", "text"), marks); node != nil {
			return ir.typed(node, ctx, insideLink, depth)
		}
		value := sanitizeDisplayText(attrStrFirst(n, "value", "text"))
		if hasCodeMark(marks) {
			value = sanitizeText(attrStrFirst(n, "value", "text"))
		}
		if len(marks) == 0 {
			return value
		}
		// The marks that fit under the depth limit are drawn; past them, the word
		// is kept and the notice follows (inline_depth.go).
		if fit := max(maxNestDepth-depth, 0); len(marks) > fit {
			if fit == 0 {
				return value + " " + nestedTooDeep
			}
			return ir.applyMarks(value, marks[:fit], ctx, insideLink) + " " + nestedTooDeep
		}
		return ir.applyMarks(value, marks, ctx, insideLink)

	case "strong":
		inner := ir.children(n, ctx, insideLink, depth+1)
		return ir.theme.markStyle("bold").Render(inner)

	case "em":
		inner := ir.children(n, ctx, insideLink, depth+1)
		return ir.theme.markStyle("italic").Render(inner)

	case "underline":
		inner := ir.children(n, ctx, insideLink, depth+1)
		return ir.theme.markStyle("underline").Render(inner)

	case "strikethrough", "strike", "s":
		inner := ir.children(n, ctx, insideLink, depth+1)
		return ir.theme.markStyle("strikethrough").Render(inner)

	case "highlight":
		// `==text==` / <mark>: walk.ex paints it as a <mark>; here, reverse video.
		inner := ir.children(n, ctx, insideLink, depth+1)
		return ir.theme.markStyle("highlight").Render(inner)

	case "code":
		// The chip body is a FLAT STRING, but 66 published paragraphs (the
		// 2026-07-25 live census) author it as `children` inline nodes with no
		// `value`; reading `value` only rendered an EMPTY chip for all of them.
		// See inlineCodeSource below for the contract and its twins.
		return ir.theme.InlineCode.Render(sanitizeText(inlineCodeSource(n)))

	case "link":
		// Children are rendered with insideLink=true so a nested link flattens.
		inner := ir.children(n, ctx, true, depth+1)
		if insideLink {
			// Nested link → plain (already-styled) text, no new link chrome.
			return inner
		}
		return ir.renderLink(attrStr(n, "href"), inner, ctx)

	case "wikilink":
		// Task-chip branch (lvw-t7, wire §4): when the injected TaskResolver
		// recognises the target as a TASK, render the live status chip.
		// Nil-check first (the v2fields.go CodelistResolver pattern) — a nil
		// resolver or a nil chip keeps the plain-wikilink degrade below.
		if ctx.TaskResolver != nil {
			if id := wikilinkResolveID(n); id != "" {
				if chip := ctx.TaskResolver(id); chip != nil {
					return ir.renderTaskChip(chip, n, ctx, insideLink, depth)
				}
			}
		}
		// Plain internal link — no href yet. Render the label in the link
		// style, with the ordered fallback alias → children → target (wire §4
		// amended — a chip-shaped node ships alias + children:[], which
		// previously rendered as an empty string).
		return ir.theme.Link.Render(ir.wikilinkLabel(n, ctx, insideLink, depth))

	case "blockref":
		// Leaf — the "^anchor" pointer token, dimmed.
		return ir.theme.Dim.Render("^" + attrStr(n, "anchor"))

	case "tag":
		// Leaf — the "#name" token, link-styled.
		return ir.theme.Link.Render("#" + attrStr(n, "name"))

	case "valueref":
		// Inline live value (lvw-t1, wire §3/§6): the injected ValueResolver
		// returns the CURRENT canonical value for (target, field); an empty
		// string — or a nil resolver — degrades to the node's pinned `fallback`
		// literal. The node's children (the D6 dual-written fallback subtree
		// for OLD binaries) are IGNORED here; `as`/`label` are RESERVED and
		// never interpreted. Every displayed string passes through sanitizeText
		// so a hostile canonical value (raw ESC bytes) renders inert. NEVER
		// errors, NEVER blanks by design (a well-formed node pins `fallback`).
		return ir.theme.Body.Render(ir.valuerefText(n, ctx))

	case "chip":
		// Verdict chip (PdChip): the text in its tone colour, then the note
		// dimmed. Twin of chip/2 in render/walk.ex.
		return ir.renderVerdictChip(n)

	default:
		// Unknown inline type → render its children if any. A childless one is
		// an inline object (a schema's `blocks.inline` type, task-85fee859cf3bfef6):
		// show its text, else its type name. Twins: inline.ex PdInlineObject and
		// inline.tsx's default branch.
		if _, ok := n["children"]; ok {
			return ir.children(n, ctx, insideLink, depth+1)
		}
		// A block-shaped node ("content" key) is not an inline object.
		if _, block := n["content"]; block {
			return ""
		}
		if text := inlineObjectText(n); text != "" {
			return ir.theme.Body.Render(sanitizeText(text))
		}
		// No text: show the type name dimmed, so the node is never dropped
		// silently (the HTML engines emit an empty marked span).
		if t := attrStr(n, "type"); t != "" {
			return ir.theme.Dim.Render("[" + sanitizeText(t) + "]")
		}
		return ""
	}
}

// renderVerdictChip draws an inline `chip` node. An unknown tone is neutral,
// never info (walk.ex: a verdict that failed to parse must not look like an
// informational one); `strong` makes the text bold.
func (ir InlineRenderer) renderVerdictChip(n map[string]any) string {
	tone := attrStr(n, "tone")
	switch tone {
	case "success", "warning", "danger", "info", "neutral":
	default:
		tone = "neutral"
	}
	_, style := ir.theme.Callout(tone)
	if b, _ := n["strong"].(bool); b {
		style = style.Bold(true)
	}
	var out string
	if text := sanitizeText(attrStr(n, "text")); text != "" {
		out = style.Render(text)
	}
	if note := sanitizeText(attrStr(n, "note")); note != "" {
		if out != "" {
			out += " "
		}
		out += ir.theme.Dim.Render(note)
	}
	return out
}

// inlineObjectText is an inline object's display text: the first non-empty
// string among text, title, label, name, value. Twins: inline_object_text/1
// in render/inline.ex and inlineObjectText in js/packages/react; all three are
// locked to api/test/support/fixtures/inline-object-text.json.
func inlineObjectText(n map[string]any) string {
	for _, k := range []string{"text", "title", "label", "name", "value"} {
		if v, ok := n[k].(string); ok && v != "" {
			return v
		}
	}
	return ""
}

// children renders an inline node's "children" array in order.
func (ir InlineRenderer) children(n map[string]any, ctx RenderCtx, insideLink bool, depth int) string {
	var b strings.Builder
	for _, c := range attrSlice(n, "children") {
		b.WriteString(ir.node(c, ctx, insideLink, depth))
	}
	return b.String()
}

// valuerefText picks the visible string for a valueref: the resolver's
// non-empty return wins ("" = unresolved, the v2fields.go miss convention),
// else the pinned `fallback` literal. Both paths sanitize — the canonical
// value is document/tenant-controlled data and must not carry terminal
// control bytes into the reader.
func (ir InlineRenderer) valuerefText(n map[string]any, ctx RenderCtx) string {
	target := strings.TrimSpace(attrStr(n, "target"))
	field := strings.TrimSpace(attrStr(n, "field"))
	// Wire §3: `field` is a single TOP-LEVEL name — a dot-path (incl. the
	// `content.` prefix) is a wire violation and never reaches the resolver,
	// so a resolver and the server's visibility gate can never disagree on
	// which top segment is being read (defense in depth; the CLI resolver
	// guards too).
	if ctx.ValueResolver != nil && target != "" && field != "" && !strings.Contains(field, ".") {
		if v := sanitizeText(strings.TrimSpace(ctx.ValueResolver(target, field))); v != "" {
			return v
		}
	}
	return sanitizeText(attrStr(n, "fallback"))
}

// wikilinkResolveID picks the id handed to TaskResolver: the picker-stamped
// docId pin wins (JS spelling first, snake_case tolerated), then the raw
// target (a typed-not-picked wikilink resolves by title/id server-side — the
// caller's map decides what it recognises).
func wikilinkResolveID(n map[string]any) string {
	if id := strings.TrimSpace(attrStr(n, "docId")); id != "" {
		return id
	}
	if id := strings.TrimSpace(attrStr(n, "doc_id")); id != "" {
		return id
	}
	return strings.TrimSpace(attrStr(n, "target"))
}

// wikilinkLabel is the visible wikilink label: ordered fallback alias →
// children → target (wire §4 amended). Alias/target are resolver-adjacent
// strings and pass through sanitizeText; children render through the normal
// node path (text leaves sanitize themselves).
func (ir InlineRenderer) wikilinkLabel(n map[string]any, ctx RenderCtx, insideLink bool, depth int) string {
	if alias := sanitizeText(strings.TrimSpace(attrStr(n, "alias"))); alias != "" {
		return alias
	}
	if inner := ir.children(n, ctx, insideLink, depth+1); inner != "" {
		return inner
	}
	return sanitizeText(strings.TrimSpace(attrStr(n, "target")))
}

// renderTaskChip draws the live task chip (lvw-t7, wire §4):
// `[<glyph> <status> · P<n> · <met>/<total>] <title>`. Segments degrade
// independently: empty status keeps only the neutral glyph, HasPriority false
// drops the P-segment (0 is a VALID priority — the HIGHEST), CriteriaTotal 0
// omits the m/n segment (never "0/0"). ALL resolver-returned strings pass
// through sanitizeText. Never raises, never blanks — an empty title falls back
// to the alias/children/target label.
func (ir InlineRenderer) renderTaskChip(chip *TaskChip, n map[string]any, ctx RenderCtx, insideLink bool, depth int) string {
	status := sanitizeText(strings.TrimSpace(chip.Status))

	segs := make([]string, 0, 3)
	if status != "" {
		segs = append(segs, taskStatusGlyph(status)+" "+status)
	} else {
		segs = append(segs, taskStatusGlyph(status))
	}
	if chip.HasPriority && chip.Priority >= 0 {
		segs = append(segs, fmt.Sprintf("P%d", chip.Priority))
	}
	if chip.CriteriaTotal > 0 {
		segs = append(segs, fmt.Sprintf("%d/%d", chip.CriteriaMet, chip.CriteriaTotal))
	}

	title := sanitizeText(strings.TrimSpace(chip.Title))
	if title == "" {
		title = ir.wikilinkLabel(n, ctx, insideLink, depth)
	}

	chipText := "[" + strings.Join(segs, " · ") + "]"
	return ir.theme.Dim.Render(chipText) + " " + ir.theme.Link.Render(title)
}

// taskStatusGlyph maps a task lifecycle status to its chip glyph. For the known
// lifecycle statuses it DELEGATES to the status-manifest-gated vocabulary in
// gridblocks.go (glyphForRole ∘ roleForStatus — the UNSTYLED accessor, because
// the chip is already Dim-wrapped at renderTaskChip; glyphForStatus pre-applies
// color and would double-style). This kills the last hardcoded glyph fork so the
// in-body chip and the adjacent task board speak ONE status language (D100).
//
// The known-status guard is MANDATORY: roleForStatus maps any UNRECOGNIZED
// status onto role "open" (glyph ○) in its default clause, so an unconditional
// delegate would silently collapse the unknown-status sentinel. Everything
// outside the known set keeps the neutral ▸ pointer.
func taskStatusGlyph(status string) string {
	switch status {
	case "open", "ready", "in_progress", "blocked", "done", "closed", "cancelled", "considering", "researching":
		return glyphForRole(roleForStatus(status))
	default:
		return "▸"
	}
}

// applyMarks folds a ProseMirror-style mark list RIGHT-TO-LEFT around a text
// leaf, so the first mark in the list is the OUTERMOST wrapper. Direct port of
// apply_marks/3 + apply_mark/3 in render.ex.
//
// In a terminal we cannot nest <span> tags; instead each mark contributes its
// styling attribute to a single lipgloss.Style, accumulated, then applied once.
// The link mark is the exception — it wraps the styled text in OSC 8 chrome (or
// a dim suffix), and it is non-recursive, so once a link mark is seen the
// remaining (outer) marks still style the visible text but cannot re-link it.
func (ir InlineRenderer) applyMarks(value string, marks []any, ctx RenderCtx, insideLink bool) string {
	d := markDraw{style: ir.theme.Body, insideLink: insideLink}

	// Walk marks right-to-left so the first mark wins on conflicts and lands
	// as the conceptual outermost wrapper. For flat lipgloss styling the order
	// only matters for the link decision, which we resolve below.
	for i := len(marks) - 1; i >= 0; i-- {
		if arm := markArms[canonicalMark(markType(marks[i]))]; arm.fold != nil {
			arm.fold(&d, marks[i])
		}
	}

	style := d.style
	if d.codeChip {
		style = ir.theme.inlineCodeWith(style)
	}
	if d.hasLink {
		style = style.Foreground(ir.theme.Link.GetForeground()).Underline(true)
	}
	rendered := style.Render(value)

	if d.hasLink {
		return ir.wrapLink(d.linkHref, rendered, ctx)
	}
	return rendered
}

// markDraw is what applyMarks gathers from a text leaf's marks before it draws
// the leaf once.
type markDraw struct {
	style      lipgloss.Style
	codeChip   bool
	hasLink    bool
	linkHref   string
	insideLink bool
}

// markArm is how one mark draws. fold adds the mark to a text leaf's style in
// applyMarks; node turns the leaf into the inline node the mark stands for, in
// markedLeafNode. An arm with neither draws the text unchanged, on purpose.
type markArm struct {
	fold func(d *markDraw, m any)
	node func(raw string, marks []any, i int) map[string]any
}

// markArms holds one arm per mark in the generated table (marks_gen.go), keyed
// by the mark's own name; an alias draws as its mark (canonicalMark).
// TestEveryMarkHasADrawArm reds when a mark has no entry here.
var markArms = map[string]markArm{
	"strong":    {fold: func(d *markDraw, _ any) { d.style = d.style.Bold(true) }},
	"em":        {fold: func(d *markDraw, _ any) { d.style = d.style.Italic(true) }},
	"underline": {fold: func(d *markDraw, _ any) { d.style = d.style.Underline(true) }},
	"strike":    {fold: func(d *markDraw, _ any) { d.style = d.style.Strikethrough(true) }},
	"highlight": {fold: func(d *markDraw, _ any) { d.style = d.style.Reverse(true) }},
	// code is leaf-only in render.ex; if it is the innermost mark we switch to
	// the InlineCode chip. Outer marks still apply on top.
	"code": {fold: func(d *markDraw, _ any) { d.codeChip = true }},
	// A terminal has no sub- or superscript: the text is drawn as it is.
	"sub": {},
	"sup": {},
	"link": {fold: func(d *markDraw, m any) {
		if !d.insideLink {
			d.hasLink = true
			d.linkHref = markHref(m)
		}
	}},
	// valueref, tag and blockref read their fields from the mark and drop the
	// stored text (it is only the pinned display token); a wikilink keeps the
	// text, with the leaf's other marks, as its label.
	"valueref": {node: func(_ string, marks []any, i int) map[string]any {
		m := marks[i]
		return map[string]any{"type": "valueref", "target": markAttr(m, "target"),
			"field": markAttr(m, "field"), "fallback": markAttr(m, "fallback")}
	}},
	"tag": {node: func(_ string, marks []any, i int) map[string]any {
		return map[string]any{"type": "tag", "name": markAttr(marks[i], "name")}
	}},
	"blockref": {node: func(_ string, marks []any, i int) map[string]any {
		m := marks[i]
		return map[string]any{"type": "blockref", "target": markAttr(m, "target"),
			"anchor": markAttr(m, "anchor")}
	}},
	"wikilink": {node: func(raw string, marks []any, i int) map[string]any {
		m := marks[i]
		rest := make([]any, 0, len(marks)-1)
		rest = append(rest, marks[:i]...)
		rest = append(rest, marks[i+1:]...)
		node := map[string]any{"type": "wikilink", "target": markAttr(m, "target"),
			"children": []any{map[string]any{"type": "text", "value": raw, "marks": rest}}}
		for _, k := range []string{"alias", "docId", "doc_id"} {
			if v := markAttr(m, k); v != "" {
				node[k] = v
			}
		}
		return node
	}},
}

func (ir InlineRenderer) renderLink(href, text string, ctx RenderCtx) string {
	return ir.wrapLink(href, ir.theme.Link.Render(text), ctx)
}

// wrapLink adds OSC 8 around a styled label, or a dim URL suffix on terminals
// without hyperlink support.
func (ir InlineRenderer) wrapLink(href, styled string, ctx RenderCtx) string {
	href = sanitizeURL(strings.TrimSpace(href))
	if href == "" {
		return styled
	}
	if ctx.Profile.supportsHyperlinks() {
		// OSC 8: \x1b]8;;<href>\x1b\\<text>\x1b]8;;\x1b\\
		return "\x1b]8;;" + href + "\x1b\\" + styled + "\x1b]8;;\x1b\\"
	}
	return styled + ir.theme.Dim.Render(" ("+href+")")
}

// displayHTMLEntities is intentionally finite and single-pass. Ordering ampersand
// first means "&amp;amp;" becomes the literal "&amp;", never "&" in the same call.
var displayHTMLEntities = strings.NewReplacer(
	"&amp;", "&", "&lt;", "<", "&gt;", ">", "&quot;", `"`,
	"&#39;", "'", "&apos;", "'", "&nbsp;", " ", "&mdash;", "—", "&ndash;", "–",
)

func sanitizeDisplayText(s string) string {
	return sanitizeText(displayHTMLEntities.Replace(s))
}

func hasCodeMark(marks []any) bool {
	for _, mark := range marks {
		if markType(mark) == "code" {
			return true
		}
	}
	return false
}

// allowedURLScheme is the set of URI schemes safe to hand a terminal's OSC 8
// open handler, mirroring @allowed_scheme in the Elixir render twin
// (portable_doc/render/util.ex).
var allowedURLScheme = map[string]bool{
	"http": true, "https": true, "mailto": true, "tel": true,
}

// sanitizeURL cleans a document-controlled URL before it is spliced into an
// OSC 8 hyperlink. It (a) strips terminal control runes (C0, DEL, and C1) so
// a href/src can't close or hijack the OSC 8 sequence (an embedded ST/BEL/CSI
// control would otherwise emit raw escapes into the reader's terminal), then
// (b) enforces a scheme allowlist so a `javascript:`, `file:`, `data:` or other
// custom-scheme URI can't become a clickable link the OS open handler follows.
// A URL whose scheme is not http/https/mailto/tel (case-insensitive), or which
// is protocol-relative (`//host`), is dropped (returns ""). Schemeless URLs
// (relative paths like `/papers/x`, anchors like `#foo`) pass through unchanged.
// Stripping control bytes first also defeats the `\tjavascript:` bypass, since
// the leading tab is removed before the scheme is read. The OSC 8 spec forbids
// control chars in the URI, so well-formed allowed URLs are byte-unaffected.
func sanitizeURL(s string) string {
	if strings.IndexFunc(s, isCtrlRune) >= 0 {
		s = strings.Map(func(r rune) rune {
			if isCtrlRune(r) {
				return -1
			}
			return r
		}, s)
	}
	// Protocol-relative (`//host`, or browser-normalized `/\host`) escapes the
	// scheme allowlist into an off-site navigation — drop it, per util.ex.
	if len(s) >= 2 && s[0] == '/' && (s[1] == '/' || s[1] == '\\') {
		return ""
	}
	if scheme := urlScheme(s); scheme != "" && !allowedURLScheme[strings.ToLower(scheme)] {
		return ""
	}
	return s
}

// urlScheme returns the leading URI scheme — the run before the first ':',
// matching ^[a-zA-Z][a-zA-Z0-9+.-]* — or "" when the string carries no scheme
// (a relative path or anchor).
func urlScheme(s string) string {
	if len(s) == 0 || !isASCIILetter(s[0]) {
		return ""
	}
	for i := 1; i < len(s); i++ {
		c := s[i]
		if c == ':' {
			return s[:i]
		}
		if !isASCIILetter(c) && !(c >= '0' && c <= '9') && c != '+' && c != '.' && c != '-' {
			return ""
		}
	}
	return ""
}

func isASCIILetter(c byte) bool {
	return c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z'
}

// isCtrlRune covers C0, DEL, and Unicode C1 controls, including CSI/OSC/ST.
// Keep the set aligned with the Elixir render util's URL control regex.
func isCtrlRune(r rune) bool {
	return r < 0x20 || (r >= 0x7f && r <= 0x9f)
}

// sanitizeCodeText is sanitizeText for a SOURCE line: it strips the same
// control runes but PRESERVES the horizontal tab (0x09) so code indentation
// survives. C1 controls are removed just as they are from display text.
func sanitizeCodeText(s string) string {
	if strings.IndexFunc(s, isCtrlNonTab) < 0 {
		return s
	}
	return strings.Map(func(r rune) rune {
		if isCtrlNonTab(r) {
			return -1
		}
		return r
	}, s)
}

func isCtrlNonTab(r rune) bool {
	return r != '\t' && isCtrlRune(r)
}

// sanitizeCodeSource is sanitizeCodeText for a WHOLE multi-line source: it
// additionally preserves the newline (0x0A) so line structure survives when the
// full block is sanitized in one pass (the chroma Tokenise input). Feeding the
// whole source through sanitizeCodeText would strip the newlines and collapse
// every multi-line code block to a single line.
func sanitizeCodeSource(s string) string {
	if strings.IndexFunc(s, isCtrlNonTabNL) < 0 {
		return s
	}
	return strings.Map(func(r rune) rune {
		if isCtrlNonTabNL(r) {
			return -1
		}
		return r
	}, s)
}

func isCtrlNonTabNL(r rune) bool {
	return r != '\t' && r != '\n' && isCtrlRune(r)
}

// sanitizeText strips terminal control runes (C0, DEL, and C1) from
// document-controlled display text so an embedded escape (e.g. an alt of
// "\x1b[2J") can't repaint or hijack the reader's terminal when the text is
// spliced into a lipgloss Render (which styles but does not strip escapes).
func sanitizeText(s string) string {
	if strings.IndexFunc(s, isCtrlRune) < 0 {
		return s
	}
	return strings.Map(func(r rune) rune {
		if isCtrlRune(r) {
			return -1
		}
		return r
	}, s)
}

// markType reads a mark's "type", tolerating a bare string mark.
func markType(m any) string {
	switch v := m.(type) {
	case string:
		return v
	case map[string]any:
		return attrStr(v, "type")
	default:
		return ""
	}
}

// markedLeafNode turns a text leaf that carries a valueref, wikilink, tag or
// blockref mark into the inline node that mark stands for (its arm's node in
// markArms), or nil when it carries none. The first (outermost) such mark wins,
// as in the Elixir twin (apply_mark/3 in render/inline.ex), where the outer one
// is applied last.
func markedLeafNode(raw string, marks []any) map[string]any {
	for i, m := range marks {
		if arm := markArms[canonicalMark(markType(m))]; arm.node != nil {
			return arm.node(raw, marks, i)
		}
	}
	return nil
}

// markAttr reads a mark field from `attrs` (ProseMirror shape), else from the
// mark itself (the flat shape), like markHref.
func markAttr(m any, key string) string {
	mm, ok := m.(map[string]any)
	if !ok {
		return ""
	}
	if attrs, ok := mm["attrs"].(map[string]any); ok {
		if v := attrStr(attrs, key); v != "" {
			return v
		}
	}
	return attrStr(mm, key)
}

// markHref reads a link mark's href from either `attrs.href` (ProseMirror
// shape) or a top-level `href` — exactly the `get_in(mark, ["attrs","href"]) ||
// Map.get(mark, "href")` fallback in apply_mark/3.
func markHref(m any) string {
	mm, ok := m.(map[string]any)
	if !ok {
		return ""
	}
	if attrs, ok := mm["attrs"].(map[string]any); ok {
		if h := attrStr(attrs, "href"); h != "" {
			return h
		}
	}
	return attrStr(mm, "href")
}

/* ── THE INLINE `code` node source contract (task-e4833f198e293ed1) ───────────
 *
 * An inline code chip's body is `value` when that is a NON-EMPTY string, else
 * the flattened plain text of `children`.
 *
 * FIRST NON-EMPTY, not first-non-blank — a `value` of " " WINS and keeps its
 * space. That is deliberately the OPPOSITE of the BLOCK-level `code` contract
 * (code.go `codeSource`, which trims to select among value|code|content|text):
 * a block's source key is a choice among aliases, an inline chip's `value` is
 * the authored body verbatim.
 *
 * Twins: `Render.Inline.inline_code_source/1`
 * (api/lib/barkpark/portable_doc/render/inline.ex) and `inlineCodeSource`
 * (js/packages/react/src/inline.tsx). All three answer to ONE fixture,
 * api/test/support/fixtures/inline-code-source.json, read here by
 * inline_code_source_parity_test.go. */
func inlineCodeSource(n map[string]any) string {
	if n == nil {
		return ""
	}
	if v := inlineStringish(n["value"]); v != "" {
		return v
	}
	return inlineNodesText(n["children"])
}

// inlineStringish is the STRICT scalar coercion this contract uses: a string or
// a number only. Unlike the display-oriented toStr it refuses bools, maps and
// slices (they read as ""), matching `str` in inline.tsx and
// `coerce_text_value/1` in inline.ex — a non-stringish `value` must FALL
// THROUGH to children rather than print its Go representation.
func inlineStringish(v any) string {
	switch v.(type) {
	case string, float64, int, int64, float32, json.Number:
		return toStr(v)
	}
	return ""
}

// inlineNodesText folds inline nodes to their concatenated plain text; markup
// is DROPPED. Mirrors `inlineText` in inline.tsx and `flatten_inline_text/1` in
// inline.ex: a string/number is itself, a map is `value` || legacy `text` ||
// its own children, a nested array recurses, anything else contributes "".
func inlineNodesText(v any) string {
	switch x := v.(type) {
	case string:
		return x
	case []any:
		var b strings.Builder
		for _, n := range x {
			b.WriteString(inlineNodeText(n))
		}
		return b.String()
	}
	return inlineStringish(v)
}

func inlineNodeText(n any) string {
	m, ok := n.(map[string]any)
	if !ok {
		return inlineNodesText(n)
	}
	if v := inlineStringish(m["value"]); v != "" {
		return v
	}
	if t := inlineStringish(m["text"]); t != "" {
		return t
	}
	return inlineNodesText(m["children"])
}
