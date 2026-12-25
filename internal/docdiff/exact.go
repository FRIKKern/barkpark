package docdiff

import (
	"fmt"
	"strings"
	"unicode"
)

// DiffExact is Diff for a reader who must see every difference before saying
// yes to it. A key that is absent, a key that is null and a key that is empty
// are three different things here: Diff treats the first two as the same.
func DiffExact(before, after map[string]any) []Change {
	var out []Change
	differ{exact: true}.diffMap("", before, after, &out)
	return out
}

// RenderExact turns the changes into rows and leaves nothing out: no value is
// cut, and every changed line of a long text is printed. Characters a terminal
// would act on or hide are printed as escapes, so a document cannot hide a
// change from the person who reads it.
func RenderExact(changes []Change) []Row {
	var rows []Row
	add := func(sign byte, text string) { rows = append(rows, Row{sign, Visible(text)}) }
	for _, c := range changes {
		switch c.Kind {
		case Added:
			add('+', c.Path+"  "+valueText(c.After))
		case Removed:
			add('-', c.Path+"  "+valueText(c.Before))
		case Moved:
			add('~', c.Path+"  (rows reordered)")
			add('-', "    "+keyList(c.Before))
			add('+', "    "+keyList(c.After))
		case Changed:
			add('~', c.Path)
			bs, bok := c.Before.(string)
			as, aok := c.After.(string)
			if bok && aok && (strings.Contains(bs, "\n") || strings.Contains(as, "\n")) {
				b, a, same := changedLines(bs, as)
				for _, l := range b {
					add('-', "    "+l)
				}
				for _, l := range a {
					add('+', "    "+l)
				}
				if same > 0 {
					add(' ', fmt.Sprintf("    (%d line(s) the same before and after these)", same))
				}
				continue
			}
			add('-', "    "+valueText(c.Before))
			add('+', "    "+valueText(c.After))
		}
	}
	return rows
}

// changedLines sets aside the lines both texts start and end with and returns
// the whole middle of each. It never pairs lines inside the middle, so its
// cost and its answer do not depend on how much differs.
func changedLines(before, after string) (b, a []string, same int) {
	b, a = strings.Split(before, "\n"), strings.Split(after, "\n")
	for len(b) > 0 && len(a) > 0 && b[0] == a[0] {
		b, a, same = b[1:], a[1:], same+1
	}
	for len(b) > 0 && len(a) > 0 && b[len(b)-1] == a[len(a)-1] {
		b, a, same = b[:len(b)-1], a[:len(a)-1], same+1
	}
	return b, a, same
}

// Visible prints every character a terminal would act on or not show (control
// codes, direction marks, zero-width characters) as an escape.
func Visible(s string) string {
	if strings.IndexFunc(s, hidden) < 0 {
		return s
	}
	var out strings.Builder
	for _, r := range s {
		if hidden(r) {
			fmt.Fprintf(&out, "\\u%04x", r)
		} else {
			out.WriteRune(r)
		}
	}
	return out.String()
}

func hidden(r rune) bool { return r != '\t' && !unicode.IsPrint(r) }
