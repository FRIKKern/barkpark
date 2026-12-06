package pdrender

import (
	"math"
	"strconv"
	"strings"
)

// ── toc ──────────────────────────────────────────────────────────────────────
// Mirrors compose_block(toc) (compose.ex): a static, author-supplied outline.
// `items` is a flat list of `{text, level, anchor}` — never derived by walking
// sibling blocks. compose_block/2 (and this Render method) dispatch ONE block
// at a time; there is no document-wide context at this layer to auto-collect
// headings from (see the compose.ex toc clause for the full rationale). Growing
// real heading-derived auto-population is a separate, later change that would
// need a document-level compose pass, not a single block's clause.
//
// `depth` caps how many RELATIVE levels are shown, counted from the shallowest
// level present among items (default 2). `numbered` prefixes each shown item
// with a hierarchical counter (1, 1.1, 1.2, 2, …). `sticky` is a View-only
// viewport affordance with no terminal analogue (ignored here). Anchors have
// no terminal analogue either (no clickable links in a plain ANSI stream) —
// only the label renders, indented by relative depth. Empty/missing items
// renders nothing (honest empty state).
type tocRenderer struct{}

type tocItem struct {
	text  string
	level int
}

func tocItems(raw any) []tocItem {
	list, _ := raw.([]any)
	out := make([]tocItem, 0, len(list))
	for _, it := range list {
		m, ok := it.(map[string]any)
		if !ok {
			continue
		}
		text := sanitizeText(attrStr(m, "text"))
		if text == "" {
			continue
		}
		out = append(out, tocItem{text: text, level: tocLevel(m["level"])})
	}
	return out
}

// tocLevel mirrors compose.ex toc_level/1: a whole number above 0 is kept, a
// string gives its leading integer (Integer.parse), and anything else (0, a
// negative, a fraction, garbage, missing) is level 1. Keeping 0 or a negative
// would drag minLevel down and hide deeper items the web render shows.
func tocLevel(raw any) int {
	n := 0
	switch v := raw.(type) {
	case int:
		n = v
	case int64:
		if v > 0 && v <= math.MaxInt32 {
			n = int(v)
		}
	case float64:
		// JSON numbers decode to float64; Elixir decodes the same text as an
		// integer, so a whole value counts as one.
		if v == math.Trunc(v) && v > 0 && v <= math.MaxInt32 {
			n = int(v)
		}
	case string:
		n = leadingInt(v)
	}
	if n < 1 {
		return 1
	}
	return n
}

// leadingInt reads an optional sign and the digits that follow, like
// Elixir's Integer.parse/1; no digits, or a value too large, gives 0.
func leadingInt(s string) int {
	i := 0
	if i < len(s) && (s[i] == '+' || s[i] == '-') {
		i++
	}
	j := i
	for j < len(s) && s[j] >= '0' && s[j] <= '9' {
		j++
	}
	if j == i {
		return 0
	}
	n, err := strconv.Atoi(s[:j])
	if err != nil {
		return 0
	}
	return n
}

const tocMaxDepth = 6

func (tocRenderer) Render(b Block, ctx RenderCtx) []string {
	items := tocItems(b.Attrs["items"])
	if len(items) == 0 {
		return nil
	}
	depth := tocDepth(attrInt(b.Attrs, "depth", 2))
	numbered := attrBool(b.Attrs, "numbered")

	minLevel := items[0].level
	for _, it := range items {
		if it.level < minLevel {
			minLevel = it.level
		}
	}

	w := clampWidth(ctx.Width)
	dim := ctx.Theme.Dim
	counters := make([]int, depth+1)
	var out []string
	for _, it := range items {
		rel := it.level - minLevel + 1
		if rel > depth {
			continue
		}
		prefix := "•"
		if numbered {
			counters[rel]++
			for lvl := rel + 1; lvl < len(counters); lvl++ {
				counters[lvl] = 0
			}
			parts := make([]string, 0, rel)
			for lvl := 1; lvl <= rel; lvl++ {
				parts = append(parts, strconv.Itoa(counters[lvl]))
			}
			prefix = strings.Join(parts, ".")
		}
		indent := strings.Repeat("  ", rel-1)
		line := indent + dim.Render(prefix+" ") + it.text
		out = append(out, truncateANSI(line, w))
	}
	return out
}

func tocDepth(depth int) int {
	if depth < 1 {
		return 2
	}
	return min(depth, tocMaxDepth)
}
