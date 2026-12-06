package pdrender

import (
	"strings"
	"testing"

	"github.com/charmbracelet/x/ansi"
)

// firstCell returns column 0 of a drawn table line, padding included.
func firstCell(t *testing.T, line string) string {
	t.Helper()
	parts := strings.Split(ansi.Strip(line), "│")
	if len(parts) < 3 {
		t.Fatalf("not a table row: %q", line)
	}
	return parts[1]
}

// cellPads counts the spaces before and after a cell's text.
func cellPads(cell string) (int, int) {
	return len(cell) - len(strings.TrimLeft(cell, " ")), len(cell) - len(strings.TrimRight(cell, " "))
}

func headRow(t *testing.T, head string) string {
	t.Helper()
	for _, line := range strings.Split(head, "\n") {
		if strings.HasPrefix(strings.TrimSpace(line), "│") {
			return line
		}
	}
	t.Fatalf("no head row in:\n%s", head)
	return ""
}

func TestTableCellAlignRightAndCenter(t *testing.T) {
	head, body := tableBands(t, map[string]any{
		"head": []any{map[string]any{"text": "n", "align": "right"}, "b"},
		"rows": []any{
			[]any{map[string]any{"text": "R", "align": "right"}, "x"},
			map[string]any{"cells": []any{map[string]any{"text": "C", "align": "center"}, "y"}},
			[]any{"a long cell text", "z"},
			[]any{"L", "w"},
		},
	})
	if len(body) != 4 {
		t.Fatalf("body rows = %d, want 4:\n%s", len(body), strings.Join(body, "\n"))
	}

	if lead, trail := cellPads(firstCell(t, headRow(t, head))); trail != 1 || lead < 2 {
		t.Fatalf("right-aligned head cell: lead %d trail %d, want text by the right border", lead, trail)
	}
	if lead, trail := cellPads(firstCell(t, body[0])); trail != 1 || lead < 2 {
		t.Fatalf("right-aligned cell: lead %d trail %d, want text by the right border:\n%s", lead, trail, body[0])
	}
	if lead, trail := cellPads(firstCell(t, body[1])); lead < 2 || trail < 2 || lead-trail > 1 || trail-lead > 1 {
		t.Fatalf("centred cell: lead %d trail %d, want padding on both sides:\n%s", lead, trail, body[1])
	}
	if lead, trail := cellPads(firstCell(t, body[3])); lead != 1 || trail < 2 {
		t.Fatalf("unaligned cell: lead %d trail %d, want left-aligned:\n%s", lead, trail, body[3])
	}
}

func TestTableCellAlignOverridesColumnType(t *testing.T) {
	_, body := tableBands(t, map[string]any{
		"head": []any{"n", "b"},
		"cols": []any{map[string]any{"type": "num"}},
		"rows": []any{
			[]any{map[string]any{"text": "C", "align": "center"}, "x"},
			[]any{"a long cell text", "y"},
			[]any{"7", "z"},
		},
	})
	if lead, trail := cellPads(firstCell(t, body[0])); lead < 2 || trail < 2 {
		t.Fatalf("centred cell in a num column: lead %d trail %d, want centred:\n%s", lead, trail, body[0])
	}
	if lead, trail := cellPads(firstCell(t, body[2])); trail != 1 || lead < 2 {
		t.Fatalf("plain cell in a num column: lead %d trail %d, want right-aligned:\n%s", lead, trail, body[2])
	}
}

func TestTableCellWithoutAlignRendersAsBefore(t *testing.T) {
	render := func(attrs map[string]any) string {
		return strings.Join(testRegistry().Render(Block{Type: "table", Attrs: attrs},
			RenderCtx{Width: 40, Theme: DarkTheme(), Profile: NoColor}), "\n")
	}
	plain := render(map[string]any{
		"head": []any{"name", "score"},
		"rows": []any{[]any{"Alice", "42"}, []any{"Bob", "7"}},
	})
	mapped := render(map[string]any{
		"head": []any{map[string]any{"text": "name"}, map[string]any{"text": "score", "align": "left"}},
		"rows": []any{
			[]any{map[string]any{"text": "Alice"}, map[string]any{"text": "42", "align": "justify"}},
			[]any{"Bob", "7"},
		},
	})
	if plain != mapped {
		t.Fatalf("cells with no center/right align changed the table:\nplain:\n%s\nmapped:\n%s", plain, mapped)
	}
}
