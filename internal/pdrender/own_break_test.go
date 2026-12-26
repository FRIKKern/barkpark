package pdrender

import (
	"reflect"
	"strings"
	"testing"

	"github.com/charmbracelet/x/ansi"
)

// The writer's own line break: a text leaf that is exactly "\n" and carries the
// object mark br. The shared case is the golden limits/own-line-break; the rows
// match api/test/barkpark/portable_doc/own_line_break_test.exs.

func breakLeaf(value string, marks ...any) map[string]any {
	n := map[string]any{"type": "text", "value": value}
	if len(marks) > 0 {
		n["marks"] = marks
	}
	return n
}

func br() map[string]any { return map[string]any{"type": "br"} }

func ownBreakLines(t *testing.T, width int, block map[string]any) []string {
	t.Helper()
	ctx := RenderCtx{Width: width, Theme: DarkTheme(), Profile: NoColor}
	lines := DefaultRegistry(DarkTheme()).Render(Block{Type: block["type"].(string), Attrs: block}, ctx)
	out := make([]string, len(lines))
	for i, l := range lines {
		out[i] = strings.TrimRight(ansi.Strip(l), " ")
	}
	return out
}

func paragraphOf(content ...any) map[string]any {
	return map[string]any{"type": "paragraph", "content": content}
}

func TestOwnBreakStartsANewLine(t *testing.T) {
	line := []any{breakLeaf("one"), breakLeaf("\n", br()), breakLeaf("two")}
	strong := map[string]any{"type": "strong"}
	long := strings.TrimSpace(strings.Repeat("word ", 7))
	cases := []struct {
		name  string
		block map[string]any
		want  []string
	}{
		{"paragraph", paragraphOf(line...), []string{"one", "two"}},
		{"list item, under its own text", map[string]any{"type": "list", "items": []any{line}},
			[]string{"• one", "  two"}},
		{"bold node around it", paragraphOf(map[string]any{"type": "strong", "children": line}),
			[]string{"one", "two"}},
		{"another mark on it", paragraphOf(breakLeaf("one", strong), breakLeaf("\n", strong, br()), breakLeaf("two")),
			[]string{"one", "two"}},
		// A short line must not be padded to the long one's length and wrap.
		{"short line before a long one", paragraphOf(map[string]any{"type": "em", "children": []any{
			breakLeaf("one"), breakLeaf("\n", br()), breakLeaf(long)}}),
			[]string{"one", "word word word word", "word word word"}},
	}
	for _, c := range cases {
		if got := ownBreakLines(t, 20, c.block); !reflect.DeepEqual(got, c.want) {
			t.Errorf("%s: got %q, want %q", c.name, got, c.want)
		}
	}

	link := paragraphOf(map[string]any{"type": "link", "href": "https://example.com", "children": line})
	if got := ownBreakLines(t, 60, link); len(got) != 2 || got[0] != "one" || !strings.HasPrefix(got[1], "two") {
		t.Errorf("link: got %q, want two lines", got)
	}
}

func TestNewlineWithoutTheMarkIsDroppedAsBefore(t *testing.T) {
	for name, content := range map[string][]any{
		"inside a text":     {breakLeaf("one\ntwo")},
		"a leaf of its own": {breakLeaf("one"), breakLeaf("\n"), breakLeaf("two")},
		"a bare br name":    {breakLeaf("one"), breakLeaf("\n", "br"), breakLeaf("two")},
		"br on other text":  {breakLeaf("one\ntwo", br())},
	} {
		if got := ownBreakLines(t, 40, paragraphOf(content...)); !reflect.DeepEqual(got, []string{"onetwo"}) {
			t.Errorf("%s: got %q, want one line", name, got)
		}
	}
}

func TestOwnBreakBesideAMarkWithItsOwnWordsIsIgnored(t *testing.T) {
	tag := map[string]any{"type": "tag", "attrs": map[string]any{"name": "x"}}
	if got := ownBreakLines(t, 40, paragraphOf(breakLeaf("\n", tag, br()))); !reflect.DeepEqual(got, []string{"#x"}) {
		t.Errorf("got %q, want the tag", got)
	}
}

func TestParagraphOfBreaksAloneIsEmpty(t *testing.T) {
	if got := ownBreakLines(t, 40, paragraphOf(breakLeaf(" "), breakLeaf("\n", br()))); len(got) != 0 {
		t.Errorf("got %q, want no lines", got)
	}
}

func TestOwnBreakKeepsTheWordsApartEverywhereElse(t *testing.T) {
	line := []any{breakLeaf("one"), breakLeaf("\n", br()), breakLeaf("two")}
	for _, block := range []map[string]any{
		{"type": "heading", "level": float64(2), "content": line},
		{"type": "blockquote", "content": line},
		{"type": "pullquote", "content": line},
		{"type": "ingress", "content": line},
		{"type": "callout", "tone": "info", "content": line},
		{"type": "table", "rows": []any{[]any{line}}},
	} {
		if got := strings.Join(ownBreakLines(t, 40, block), "\n"); !strings.Contains(got, "one two") {
			t.Errorf("%s: got %q, want the words kept apart", block["type"], got)
		}
	}
}
