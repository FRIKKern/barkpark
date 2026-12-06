package pdrender

import (
	"strings"
	"testing"
)

// A checklist (`task: true`) draws ☐ or ☑ before each item, never a number,
// the terminal twin of walk.ex's email task list_item. `checked` is a strict
// boolean: only true ticks the box.
const checklistItems = `"items":[` +
	`{"content":[{"type":"text","value":"done"}],"checked":true},` +
	`{"content":[{"type":"text","value":"todo"}],"checked":false}]`

func TestListChecklistDrawsBoxes(t *testing.T) {
	out := renderListStart(t, `[{"type":"list","task":true,`+checklistItems+`}]`)
	if !strings.Contains(out, "☑ done") || !strings.Contains(out, "☐ todo") {
		t.Fatalf("a checklist must draw ☑ for a done item and ☐ for a to-do item:\n%s", out)
	}
	if strings.Contains(out, "•") {
		t.Fatalf("a checklist must not draw bullets:\n%s", out)
	}
}

func TestListChecklistOrderedStillDrawsBoxes(t *testing.T) {
	out := renderListStart(t, `[{"type":"list","task":true,"ordered":true,"start":3,`+checklistItems+`}]`)
	if !strings.Contains(out, "☑ done") || !strings.Contains(out, "☐ todo") {
		t.Fatalf("an ordered checklist must still draw boxes:\n%s", out)
	}
	if strings.Contains(out, "1.") || strings.Contains(out, "3.") {
		t.Fatalf("an ordered checklist must not number its items:\n%s", out)
	}
}

func TestListChecklistStringCheckedReadsUnchecked(t *testing.T) {
	out := renderListStart(t, `[{"type":"list","task":true,"items":[{"content":[{"type":"text","value":"maybe"}],"checked":"true"}]}]`)
	if !strings.Contains(out, "☐ maybe") || strings.Contains(out, "☑") {
		t.Fatalf(`checked "true" as a string must read unchecked:`+"\n%s", out)
	}
}

func TestListChecklistNestedKeepsHang(t *testing.T) {
	out := renderListStart(t, `[{"type":"list","task":true,"items":[{"content":[{"type":"text","value":"outer"}],"checked":true,"children":[{"type":"list","task":true,`+checklistItems+`}]}]}]`)
	if !strings.Contains(out, "☑ outer\n  ☑ done\n  ☐ todo") {
		t.Fatalf("a nested checklist must hang under its parent's text:\n%s", out)
	}
}

func TestListNonTaskUnchanged(t *testing.T) {
	plain := renderListStart(t, `[{"type":"list",`+checklistItems+`}]`)
	off := renderListStart(t, `[{"type":"list","task":false,`+checklistItems+`}]`)
	if plain != off {
		t.Fatalf("task false must render byte-identical to no task:\n%s\n---\n%s", plain, off)
	}
	if !strings.Contains(plain, "• done") || !strings.Contains(plain, "• todo") {
		t.Fatalf("a non-task list keeps its bullets:\n%s", plain)
	}
	if strings.Contains(plain, "☐") || strings.Contains(plain, "☑") {
		t.Fatalf("a non-task list must not draw boxes:\n%s", plain)
	}
}
