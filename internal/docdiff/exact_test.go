package docdiff

import (
	"strings"
	"testing"
)

func exactLines(t *testing.T, before, after string) string {
	t.Helper()
	var lines []string
	for _, r := range RenderExact(DiffExact(mustDecode(t, before), mustDecode(t, after))) {
		lines = append(lines, r.Format())
	}
	return strings.Join(lines, "\n")
}

// Absent, null and empty are three different things to somebody who approves a
// change. Diff, which `bp doc diff` uses, still treats null as absent.
func TestDiffExactTellsAbsentNullAndEmptyApart(t *testing.T) {
	before := `{"a":null,"c":"x","d":null,"e":[],"n":{"k":null}}`
	after := `{"b":null,"c":null,"d":"","e":null,"n":{}}`
	want := map[string]Kind{"a": Removed, "b": Added, "c": Changed, "d": Changed, "e": Changed, "n.k": Removed}
	got := map[string]Kind{}
	for _, c := range DiffExact(mustDecode(t, before), mustDecode(t, after)) {
		got[c.Path] = c.Kind
	}
	if len(got) != len(want) {
		t.Fatalf("changes = %v, want %v", got, want)
	}
	for p, k := range want {
		if got[p] != k {
			t.Errorf("%s = %q, want %q", p, got[p], k)
		}
	}
	if n := len(DiffExact(mustDecode(t, before), mustDecode(t, before))); n != 0 {
		t.Errorf("a document differs from itself in %d places", n)
	}
	if n := len(Diff(mustDecode(t, `{"a":null}`), mustDecode(t, `{}`))); n != 0 {
		t.Errorf("Diff now tells null from absent: %d changes", n)
	}
}

func TestRenderExactCutsNothing(t *testing.T) {
	long := strings.Repeat("a", 5000)
	out := exactLines(t, `{"big":"`+long+`x"}`, `{"big":"`+long+`y","new":"`+long+`z"}`)
	for _, want := range []string{long + "x", long + "y", long + "z"} {
		if !strings.Contains(out, want) {
			t.Errorf("a value was cut")
		}
	}
	// Render stops after 40 lines. A person who approves must see them all.
	lines := make([]string, 300)
	for i := range lines {
		lines[i] = "row" + strings.Repeat("i", i)
	}
	out = exactLines(t, `{"t":"head\nold\ntail"}`, `{"t":"head\n`+strings.Join(lines, `\n`)+`\ntail"}`)
	if !strings.Contains(out, "-     old") || strings.Count(out, "\n+ ") != 300 || !strings.Contains(out, "(2 line(s) the same") {
		t.Errorf("a changed line is missing:\n%.400s", out)
	}
}

// A document cannot hide a change with codes the terminal acts on.
func TestRenderExactShowsHiddenCharacters(t *testing.T) {
	out := exactLines(t, `{"a":"x","t":"one\ntwo"}`, `{"a":"x\u202ey\u200b","t":"one\n\u001b[2K\u001b[1Ahidden"}`)
	if strings.ContainsAny(out, "\x1b\u202e\u200b") {
		t.Errorf("a control character reached the terminal: %q", out)
	}
	for _, want := range []string{`\u202e`, `\u200b`, `\u001b[2K`, "hidden"} {
		if !strings.Contains(out, want) {
			t.Errorf("missing %s in %q", want, out)
		}
	}
}
