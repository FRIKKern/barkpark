package pdrender

import (
	"math"
	"strings"

	"github.com/charmbracelet/lipgloss"
)

// chat_blocks.go — the terminal twin of the Studio chat's bespoke tool-row HEEx
// (api/lib/barkpark_web/live/studio/chat_tool_renderer.ex). It closes the Law-1
// parallel-render fork: the three highest-frequency non-text chat rows are now
// PortableDoc block TYPES, decoded from the SAME message JSON both surfaces
// consume and rendered here through the ordinary Decode -> RenderDoc seam.
//
//   - chat-tool-diff — a file-mutation as a colored +/- line diff (preferring
//     the server's derived rows, with a bounded fallback for canonical input).
//   - chat-todo      — the living checklist card: ☒/◐/☐ glyphs + "N/M done".
//   - chat-thinking  — a dim "✻ thought for ~N tokens" provenance row.
//
// These carry the SAME visual vocabulary as chat_tool_renderer.ex (glyphs,
// "N/M done", the +/− diff prefixes) so a session reads identically whether the
// human is in Studio or in `bp chat`. The block maps are the shared contract
// (mirrored in the chat_golden_toolrows fixture, cross-checked on both surfaces).

// ── chat-tool-diff ────────────────────────────────────────────────────────────
// A file-mutation tool call rendered as a real colored line diff (charter D25,
// Law 1). Live chat blocks carry a flat `lines:[{op,text}]` list plus the file
// `path` and the `added`/`removed` counts. PortableDoc fixtures may instead
// carry only the canonical nested input, so pdrender derives the same bounded
// line diff when those flat rows are absent. Op glyphs mirror
// chat_tool_renderer.ex: "+ " added, "- " removed, "  " context.
//
// Honest truncation is a render concern only (chat_tool_renderer's
// @collapsed_budget): past chatDiffBudget lines the tail folds behind an honest
// "… +N more lines" — the store keeps the full input, a reopened session
// replays it in whole. Long lines are cell-truncated (a code diff must never
// re-wrap: that would break column alignment) with a dim ellipsis.
type chatToolDiffRenderer struct{}

// chatDiffBudget caps the diff lines drawn inline before the tail folds — the
// terminal shows a compact hunk, exactly like the Studio card's 20-line budget.
const chatDiffBudget = 20

const (
	maxChatDiffLines = 2000
	maxChatDiffCells = 4_000_000
)

func (chatToolDiffRenderer) Render(b Block, ctx RenderCtx) []string {
	w := clampWidth(ctx.Width)
	pal := Resolve(ctx.Theme.themeID)
	addStyle := lipgloss.NewStyle().Foreground(pal.ToneOK)
	delStyle := lipgloss.NewStyle().Foreground(pal.ToneDanger)
	ctxStyle := ctx.Theme.Dim

	var out []string

	// Header: the mutated file path (bold ink) + a colored +N −M tally. A diff
	// with no path (a defensively-thin frame) still shows the tally so the row is
	// never blank.
	added := attrInt(b.Attrs, "added", -1)
	removed := attrInt(b.Attrs, "removed", -1)
	lines := chatDiffLines(b.Attrs)
	if added < 0 {
		added = countDiffOp(lines, "+")
	}
	if removed < 0 {
		removed = countDiffOp(lines, "-")
	}
	tally := addStyle.Render("+"+itoa(added)) + " " + delStyle.Render("−"+itoa(removed))
	if path := sanitizeText(chatDiffPath(b.Attrs)); path != "" {
		head := lipgloss.NewStyle().Bold(true).Foreground(pal.ChromeInk).Render(path)
		out = append(out, truncateANSI(head+"  "+tally, w))
	} else {
		out = append(out, truncateANSI(tally, w))
	}

	// The diff body: one styled row per op-line, budget-capped with an honest
	// overflow footnote for the folded tail. The budget is DRAWABLE-ONLY on
	// every surface (charter D40): a gap hunk-separator never spends budget,
	// and never draws once the budget is spent — a rule introducing rows the
	// fold already discarded would be chrome for nothing.
	shown := 0
	for _, ln := range lines {
		lm, ok := ln.(map[string]any)
		if !ok {
			continue
		}
		if shown >= chatDiffBudget {
			continue
		}
		op := attrStr(lm, "op")
		text := sanitizeCodeText(attrStr(lm, "text"))
		if op == "gap" {
			out = append(out, ctxStyle.Render(strings.Repeat("─", clampWidth(w/3))))
			continue
		}
		prefix, style := diffLineStyle(op, addStyle, delStyle, ctxStyle)
		out = append(out, truncateANSI(style.Render(prefix+text), w))
		shown++
	}
	if over := diffOverflow(lines) - chatDiffBudget; over > 0 {
		out = append(out, ctxStyle.Render("… +"+itoa(over)+" more lines"))
	}
	return out
}

// chatDiffLines prefers the server-derived flat rows and falls back to the
// canonical nested tool input used by the golden pack and other readers. The
// fallback is the same bounded DP-LCS derivation as Papers.TextDiff.diff_lines
// and the React reader: oversized edits degrade to all removals then additions.
func chatDiffLines(attrs map[string]any) []any {
	if lines := attrSlice(attrs, "lines"); len(lines) > 0 {
		return lines
	}
	input, ok := attrs["input"].(map[string]any)
	if !ok {
		return nil
	}
	_, fileOK := input["file_path"].(string)
	if edits, ok := input["edits"].([]any); ok && fileOK && len(edits) > 0 {
		left := maxChatDiffCells
		var out []any
		for _, raw := range edits {
			edit, ok := raw.(map[string]any)
			if !ok {
				continue
			}
			oldText, _ := edit["old_string"].(string)
			newText, _ := edit["new_string"].(string)
			hunk, rest := diffTextLines(oldText, newText, left)
			left = rest
			if len(hunk) == 0 {
				continue
			}
			if len(out) > 0 {
				out = append(out, map[string]any{"op": "gap", "text": ""})
			}
			out = append(out, hunk...)
		}
		return out
	}
	if !fileOK {
		return nil
	}
	if oldText, oldOK := input["old_string"].(string); oldOK {
		if newText, newOK := input["new_string"].(string); newOK {
			lines, _ := diffTextLines(oldText, newText, maxChatDiffCells)
			return lines
		}
	}
	if content, contentOK := input["content"].(string); contentOK {
		lines, _ := diffTextLines("", content, maxChatDiffCells)
		return lines
	}
	return nil
}

func splitChatDiffLines(s string) []string {
	if s == "" {
		return nil
	}
	lines := strings.Split(s, "\n")
	if len(lines) > 0 && lines[len(lines)-1] == "" {
		lines = lines[:len(lines)-1]
	}
	return lines
}

func diffTextLines(oldText, newText string, left int) ([]any, int) {
	oldLines := splitChatDiffLines(oldText)
	newLines := splitChatDiffLines(newText)
	m, n := len(oldLines), len(newLines)
	if m == 0 && n == 0 {
		return nil, left
	}
	if m > maxChatDiffLines || n > maxChatDiffLines || m*n > left {
		out := make([]any, 0, m+n)
		for _, line := range oldLines {
			out = append(out, map[string]any{"op": "-", "text": line})
		}
		for _, line := range newLines {
			out = append(out, map[string]any{"op": "+", "text": line})
		}
		return out, left
	}

	dp := make([][]int, m+1)
	for i := range dp {
		dp[i] = make([]int, n+1)
	}
	for i := 1; i <= m; i++ {
		for j := 1; j <= n; j++ {
			if oldLines[i-1] == newLines[j-1] {
				dp[i][j] = dp[i-1][j-1] + 1
			} else {
				dp[i][j] = max(dp[i-1][j], dp[i][j-1])
			}
		}
	}

	reversed := make([]any, 0, m+n)
	i, j := m, n
	appendReverse := func(op, text string) { reversed = append(reversed, map[string]any{"op": op, "text": text}) }
	for i > 0 && j > 0 {
		switch {
		case oldLines[i-1] == newLines[j-1]:
			appendReverse("=", oldLines[i-1])
			i--
			j--
		case dp[i-1][j] >= dp[i][j-1]:
			appendReverse("-", oldLines[i-1])
			i--
		default:
			appendReverse("+", newLines[j-1])
			j--
		}
	}
	for i > 0 {
		appendReverse("-", oldLines[i-1])
		i--
	}
	for j > 0 {
		appendReverse("+", newLines[j-1])
		j--
	}
	for lo, hi := 0, len(reversed)-1; lo < hi; lo, hi = lo+1, hi-1 {
		reversed[lo], reversed[hi] = reversed[hi], reversed[lo]
	}
	return reversed, left - m*n
}

// chatDiffPath reads the mutated file path tolerantly. The Go golden fixture
// carries a flat `path`, but the LIVE Elixir controller (chat_tool_diff_block)
// nests the whole tool call under `input`, so the file path arrives as
// `input.file_path`. Preferring the flat key and falling back into the nested
// input keeps both the fixture leg and real server data rendering the header —
// the same "prefer the live key, fall back" discipline as attrStrFirst. Without
// this the diff card is path-less on real /v1/chat data (Law-1 parity break).
func chatDiffPath(attrs map[string]any) string {
	if p := attrStr(attrs, "path"); p != "" {
		return p
	}
	if input, ok := attrs["input"].(map[string]any); ok {
		return attrStrFirst(input, "file_path", "path")
	}
	return ""
}

// diffLineStyle maps an op to its display prefix + style. Context lines are dim
// (a two-space gutter keeps them aligned under +/−); an unknown op degrades to
// the context rendering rather than vanishing.
func diffLineStyle(op string, add, del, ctxStyle lipgloss.Style) (string, lipgloss.Style) {
	switch op {
	case "+":
		return "+ ", add
	case "-":
		return "- ", del
	default:
		return "  ", ctxStyle
	}
}

// countDiffOp counts diff lines carrying a given op — the fallback when the
// block omits the precomputed added/removed tally.
func countDiffOp(lines []any, op string) int {
	n := 0
	for _, ln := range lines {
		if lm, ok := ln.(map[string]any); ok && attrStr(lm, "op") == op {
			n++
		}
	}
	return n
}

// diffOverflow counts the drawable (non-gap) diff lines — the denominator the
// budget folds against.
func diffOverflow(lines []any) int {
	n := 0
	for _, ln := range lines {
		if lm, ok := ln.(map[string]any); ok && attrStr(lm, "op") != "gap" {
			n++
		}
	}
	return n
}

// ── chat-todo ─────────────────────────────────────────────────────────────────
// The living checklist card (charter D39 vocabulary): a "● Update todos · N/M
// done" header over one glyph-marked row per item — ☒ completed, ◐ in-progress,
// ☐ pending — with an in-progress item's present-tense activeForm shown as a dim
// "→" continuation. An empty list still renders the header + an honest "⎿ no
// items", never a blank box (Kinsta/Vercel honest-empty bar).
type chatTodoRenderer struct{}

func (chatTodoRenderer) Render(b Block, ctx RenderCtx) []string {
	w := clampWidth(ctx.Width)
	pal := Resolve(ctx.Theme.themeID)
	accent := lipgloss.NewStyle().Foreground(pal.ChromeAccent)
	okStyle := lipgloss.NewStyle().Foreground(pal.ToneOK)
	dim := ctx.Theme.Dim

	todos := attrSlice(b.Attrs, "todos")

	head := accent.Render("●") + " Update todos"
	if len(todos) > 0 {
		head += dim.Render(" · " + todoProgress(todos) + " done")
	}
	out := []string{truncateANSI(head, w)}

	if len(todos) == 0 {
		out = append(out, dim.Render("⎿ no items"))
		return out
	}

	for _, t := range todos {
		tm, ok := t.(map[string]any)
		if !ok {
			continue
		}
		status := normalizeTodoStatus(attrStr(tm, "status"))
		content := sanitizeText(attrStr(tm, "content"))
		glyph, textStyle := todoGlyphStyle(status, accent, okStyle, dim)
		out = append(out, truncateANSI("  "+glyph+" "+textStyle.Render(content), w))
		if status == "in_progress" {
			if af := sanitizeText(attrStrFirst(tm, "activeForm", "active_form")); af != "" {
				out = append(out, truncateANSI(dim.Render("    → "+af), w))
			}
		}
	}
	return out
}

// todoProgress is the compact "N/M" honest tally — in-progress is NOT done, only
// completed counts (mirrors chat_tool_renderer.todo_progress/1).
func todoProgress(todos []any) string {
	done := 0
	for _, t := range todos {
		if tm, ok := t.(map[string]any); ok && normalizeTodoStatus(attrStr(tm, "status")) == "completed" {
			done++
		}
	}
	return itoa(done) + "/" + itoa(len(todos))
}

// normalizeTodoStatus folds the wire status to the three-state vocabulary,
// defaulting to pending for anything unrecognized (mirrors normalize_status/1).
func normalizeTodoStatus(s string) string {
	switch s {
	case "in_progress", "completed":
		return s
	default:
		return "pending"
	}
}

// todoGlyphStyle returns the checklist glyph + the item text style for a status:
// ☒ completed (ok + strikethrough), ◐ in-progress (accent, bold), ☐ pending
// (dim). Mirrors chat_tool_renderer.todo_glyph/1 + todo_text_style/1.
func todoGlyphStyle(status string, accent, ok, dim lipgloss.Style) (string, lipgloss.Style) {
	switch status {
	case "completed":
		return ok.Render("☒"), dim.Strikethrough(true)
	case "in_progress":
		return accent.Render("◐"), accent.Bold(true)
	default:
		return dim.Render("☐"), lipgloss.NewStyle()
	}
}

// ── chat-thinking ─────────────────────────────────────────────────────────────
// The dim extended-thinking provenance row (charter D25): a single "✻ thought
// for ~N tokens" line, the words Studio's chat_thinking_html draws (the ~ marks
// the count as an estimate). The thought BODY stays collapsed, so the transcript
// reads clean while still being honest that the model reasoned. Any integer
// count, 0 included, draws the count; a block whose tokens is not an integer
// (missing, a string, a fraction) reads "✻ thought", as the web does. It never
// says "Thinking…": the block is a settled record, not a live state.
type chatThinkingRenderer struct{}

func (chatThinkingRenderer) Render(b Block, ctx RenderCtx) []string {
	w := clampWidth(ctx.Width)
	dim := ctx.Theme.Dim
	label := "✻ thought"
	if tokens, ok := chatThinkingTokens(b.Attrs); ok {
		label = "✻ thought for ~" + itoa(tokens) + " tokens"
	}
	return []string{truncateANSI(dim.Render(label), w)}
}

// chatThinkingTokens reads tokens only when it is an integer, mirroring the
// web's is_integer guard. JSON numbers decode to float64, so a whole float counts;
// a string is refused (attrInt would coerce "12", the web would not).
func chatThinkingTokens(m map[string]any) (int, bool) {
	switch v := m["tokens"].(type) {
	case int:
		return v, true
	case int64:
		return int(v), true
	case float64:
		if v == math.Trunc(v) && v >= math.MinInt64 && v < math.MaxInt64 {
			return int(v), true
		}
	}
	return 0, false
}

// ── chat-approval / chat-question / chat-plan (the INTERACTIVE cards) ──────────
// The three interactive chat rows (charter D35), promoted to dual-surface block
// TYPES like the inert rows above. CRITICAL: the block carries only the read-time
// VISUAL — the tool name / question prompts / plan lede + the terminal status.
// A card's ANSWERABILITY (the focus ring + ctrl+a/ctrl+r) is NOT here: it is
// driven by the message ENVELOPE in internal/chat/render.go's cardView, keyed off
// role+request_id+approval_status. This renderer is what a read-only replay shows
// AND the body cardView wraps with its interactive shell — a naive answer control
// here would render a DEAD card divorced from the envelope's answer state.

// chatCardHeader is the shared header row for the three interactive cards: a bold
// title and a right-side status word (pending / ✓ allowed / ⊘ denied / — canceled)
// — the honest read-only state, mirroring Components.chat_card_header on the
// Studio/reader surface.
func chatCardHeader(ctx RenderCtx, w int, title, status string) string {
	head := lipgloss.NewStyle().Bold(true).Render(sanitizeText(title))
	badge := ctx.Theme.Dim.Render(chatStatusLabel(status))
	return truncateANSI(head+"  "+badge, w)
}

// chatStatusLabel folds the approval lifecycle to its display word — the block's
// own read-only badge (the TUI footer's badge is a SEPARATE envelope-driven layer
// in internal/chat's cardResolutionBadge). Mirrors Components.chat_status_label.
// It folds through chatApprovalStatus itself, so a raw status never reaches the
// terminal even when a caller forgets to fold first.
func chatStatusLabel(status string) string {
	switch chatApprovalStatus(status) {
	case "allowed":
		return "✓ allowed"
	case "denied":
		return "⊘ denied"
	case "canceled":
		return "— canceled"
	default:
		return "pending"
	}
}

// chatApprovalStatus folds approval_status to the four known values, defaulting
// to pending (still awaiting you, never a fake resolution). Mirrors
// Components.chat_approval_status, which the web reader applies to all three cards.
func chatApprovalStatus(status string) string {
	switch status {
	case "pending", "allowed", "denied", "canceled":
		return status
	default:
		return "pending"
	}
}

type chatApprovalRenderer struct{}

func (chatApprovalRenderer) Render(b Block, ctx RenderCtx) []string {
	w := clampWidth(ctx.Width)
	tool := attrStr(b.Attrs, "tool_name")
	if tool == "" {
		tool = "tool"
	}
	status := chatApprovalStatus(attrStr(b.Attrs, "approval_status"))
	title := tool
	if status == "pending" {
		title = "Allow " + tool + "?"
	}

	out := []string{chatCardHeader(ctx, w, title, status)}
	if summary := sanitizeText(attrStr(b.Attrs, "summary")); summary != "" {
		for _, ln := range wrapLines(summary, w) {
			out = append(out, ctx.Theme.Dim.Render(ln))
		}
	}
	return out
}

type chatQuestionRenderer struct{}

func (chatQuestionRenderer) Render(b Block, ctx RenderCtx) []string {
	w := clampWidth(ctx.Width)
	status := chatApprovalStatus(attrStr(b.Attrs, "approval_status"))
	out := []string{chatCardHeader(ctx, w, "Question", status)}

	questions := attrSlice(b.Attrs, "questions")
	if len(questions) == 0 {
		out = append(out, ctx.Theme.Dim.Render("⎿ no question"))
		return out
	}

	accent := lipgloss.NewStyle().Foreground(Resolve(ctx.Theme.themeID).ChromeAccent)
	for _, q := range questions {
		qm, ok := q.(map[string]any)
		if !ok {
			continue
		}
		if prompt := sanitizeText(attrStr(qm, "question")); prompt != "" {
			out = append(out, wrapLines(prompt, w)...)
		}
		if chips := chatQuestionChips(attrSlice(qm, "options"), accent); chips != "" {
			for _, ln := range wrapLines("  "+chips, w) {
				out = append(out, ln)
			}
		}
	}
	return out
}

// chatQuestionChips renders the option labels as bracketed chips (the visual, not
// the interactive selector). Bare-string options only (the Elixir builder folds
// {label} maps to strings), so a non-string entry is skipped.
func chatQuestionChips(options []any, style lipgloss.Style) string {
	var labels []string
	for _, o := range options {
		if s, ok := o.(string); ok {
			if s = sanitizeText(s); s != "" {
				labels = append(labels, style.Render("["+s+"]"))
			}
		}
	}
	return strings.Join(labels, " ")
}

type chatPlanRenderer struct{}

func (chatPlanRenderer) Render(b Block, ctx RenderCtx) []string {
	w := clampWidth(ctx.Width)
	title := attrStr(b.Attrs, "title")
	if title == "" {
		title = "Proposed plan"
	}
	status := chatApprovalStatus(attrStr(b.Attrs, "approval_status"))

	out := []string{chatCardHeader(ctx, w, title, status)}
	if preview := sanitizeText(attrStr(b.Attrs, "preview")); preview != "" {
		for _, ln := range wrapLines(preview, w) {
			out = append(out, ctx.Theme.Dim.Render(ln))
		}
	}
	return out
}
