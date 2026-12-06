package pdrender

import (
	"strings"
	"testing"
)

// tableBands renders a table and splits it at the header rule: the text above
// the rule (the head band) and the content lines below it (the body rows).
func tableBands(t *testing.T, attrs map[string]any) (string, []string) {
	t.Helper()
	out := testRegistry().Render(Block{Type: "table", Attrs: attrs},
		RenderCtx{Width: 40, Theme: DarkTheme(), Profile: NoColor})
	lines := strings.Split(strings.Join(out, "\n"), "\n")
	rule := -1
	for i, line := range lines {
		if strings.HasPrefix(strings.TrimSpace(line), "├") {
			rule = i
			break
		}
	}
	if rule < 0 {
		t.Fatalf("no header rule in table:\n%s", strings.Join(lines, "\n"))
	}
	var body []string
	for _, line := range lines[rule+1:] {
		if strings.HasPrefix(strings.TrimSpace(line), "│") {
			body = append(body, line)
		}
	}
	return strings.Join(lines[:rule], "\n"), body
}

func TestTableHeaderFlagTrueLiftsFirstRow(t *testing.T) {
	for _, first := range []any{
		[]any{"name", "score"},
		map[string]any{"cells": []any{"name", "score"}},
	} {
		head, body := tableBands(t, map[string]any{
			"header": true,
			"rows":   []any{first, []any{"Alice", "42"}, []any{"Bob", "7"}},
		})
		for _, want := range []string{"NAME", "SCORE"} {
			if !strings.Contains(head, want) {
				t.Fatalf("head band lacks %q:\n%s", want, head)
			}
		}
		if len(body) != 2 {
			t.Fatalf("body rows = %d, want 2 (first row lifted):\n%s", len(body), strings.Join(body, "\n"))
		}
		if strings.Contains(strings.Join(body, "\n"), "name") {
			t.Fatalf("lifted row still printed in the body:\n%s", strings.Join(body, "\n"))
		}
	}

	head, body := tableBands(t, map[string]any{
		"header": true,
		"rows":   []any{[]any{"A", "B"}, []any{"1", "2"}},
	})
	if !strings.Contains(head, "A") || !strings.Contains(head, "B") || len(body) != 1 {
		t.Fatalf("header true: head %q, body %q", head, body)
	}
}

func TestTableHeaderListUsedWhenHeadAbsent(t *testing.T) {
	for _, attrs := range []map[string]any{
		{"header": []any{"name", "score"}, "rows": []any{[]any{"Alice", "42"}}},
		{"head": []any{}, "header": []any{"name", "score"}, "rows": []any{[]any{"Alice", "42"}}},
	} {
		head, body := tableBands(t, attrs)
		if !strings.Contains(head, "NAME") || !strings.Contains(head, "SCORE") {
			t.Fatalf("header list not used as head:\n%s", head)
		}
		if len(body) != 1 || !strings.Contains(body[0], "Alice") {
			t.Fatalf("body = %q, want the one Alice row", body)
		}
	}

	// A present head wins over the header attr.
	head, _ := tableBands(t, map[string]any{
		"head":   []any{"kept"},
		"header": []any{"ignored"},
		"rows":   []any{[]any{"x"}},
	})
	if !strings.Contains(head, "KEPT") || strings.Contains(head, "IGNORED") {
		t.Fatalf("head did not win over header:\n%s", head)
	}
}
