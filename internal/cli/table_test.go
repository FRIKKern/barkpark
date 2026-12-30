package cli

import (
	"bytes"
	"encoding/json"
	"strings"
	"testing"
	"unicode/utf8"

	"github.com/FRIKKern/barkpark/internal/cloudclient"
	"github.com/FRIKKern/barkpark/internal/manifest"
	"github.com/charmbracelet/x/ansi"
	"github.com/mattn/go-runewidth"
)

func TestDocGetWrapperFields(t *testing.T) {
	for _, field := range []string{"ticket", "schema", "revision", "webhook", "quickstart"} {
		for kind, value := range map[string]any{"object": map[string]any{"name": "Upper tier"}, "text": "Upper tier"} {
			t.Run(field+"/"+kind, func(t *testing.T) {
				doc := map[string]any{
					"_id": "event-1", "_type": "event", "title": "Concert",
					"price": 0, "sold": false, "note": "", field: value,
				}
				payload, err := json.Marshal(doc)
				if err != nil {
					t.Fatal(err)
				}
				body := []byte(`{"result":` + string(payload) + `}`)
				var got, want, stderr bytes.Buffer
				w := newWriter(&got, &stderr)
				cmd := manifest.Command{ID: "doc.get"}
				w.output = "table"
				renderSuccess(w, cmd, body)
				renderKV(newWriter(&want, &stderr), doc)
				if got.String() != want.String() {
					t.Errorf("table = %q, want %q", got.String(), want.String())
				}
				got.Reset()
				w.output = "json"
				renderSuccess(w, cmd, body)
				if got.String() != string(payload)+"\n" {
					t.Errorf("JSON = %q, want %s followed by newline", got.String(), payload)
				}
			})
		}
	}
}

func TestTableWrapperOutput(t *testing.T) {
	for _, tc := range []struct{ id, body, want string }{
		{"ticket.show", `{"ok":true,"ticket":{"id":"t1","title":"Question"}}`, "id     t1\ntitle  Question\n"},
		{"schema.get", `{"_schemaVersion":1,"schema":{"name":"event"}}`, "name  event\n"},
		{"doc.revision", `{"revision":{"id":"r1"}}`, "id  r1\n"},
		{"webhook.get", `{"webhook":{"id":"w1"}}`, "id  w1\n"},
		{"webhook.rotate", `{"webhook":{"id":"w1"},"secret":"example"}`, "id  w1\n"},
		{"ticket-key.mint", `{"key":{"id":"k1"},"raw":"example","quickstart":"Welcome\nNext step\n"}`, "Welcome\nNext step\n"},
	} {
		t.Run(tc.id, func(t *testing.T) {
			var got, stderr bytes.Buffer
			w := newWriter(&got, &stderr)
			w.output = "table"
			renderSuccess(w, manifest.Command{ID: tc.id}, []byte(tc.body))
			if got.String() != tc.want {
				t.Errorf("table = %q, want %q", got.String(), tc.want)
			}
		})
	}
}

func TestTruncateCell(t *testing.T) {
	cases := []struct {
		name string
		in   string
		max  int
		want string
	}{
		{"short unchanged", "short", 60, "short"},
		{"exactly max unchanged", strings.Repeat("x", 60), 60, strings.Repeat("x", 60)},
		{"over max capped", strings.Repeat("x", 61), 60, strings.Repeat("x", 57) + "..."},
		{"flags at limit", strings.Repeat("🇳🇴", 30), 60, strings.Repeat("🇳🇴", 30)},
		{"one column over", strings.Repeat("🇳🇴", 30) + "x", 60, strings.Repeat("🇳🇴", 28) + "..."},
		{"32 flags", strings.Repeat("🇳🇴", 32), 60, strings.Repeat("🇳🇴", 28) + "..."},
		{"joined emoji", "ab👩🏽‍💻cde", 6, "ab..."},
		{"keycap", "ab1️⃣cde", 6, "ab..."},
		{"combining accent", "abe\u0301cdef", 6, "abe\u0301..."},
		{"flag without ellipsis", "🇳🇴x", 1, ""},
		// The limit counts columns. Here æøå and four x's take seven columns.
		{"multibyte rune-safe", "æøå" + strings.Repeat("x", 100), 10, "æøåxxxx..."},
		// max < 4 has no room for "..."; return the whole graphemes that fit, never
		// a negative slice bound (which would panic).
		{"max zero", "hello", 0, ""},
		{"max one no ellipsis", "hello", 1, "h"},
		{"max two no ellipsis", "hello", 2, "he"},
		{"max three no ellipsis", "hello", 3, "hel"},
		// Bare-cap path stays rune-safe: cuts on the rune boundary, not mid-byte.
		{"multibyte no ellipsis", "æøåé", 2, "æø"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			got := truncateCell(c.in, c.max)
			if got != c.want {
				t.Errorf("truncateCell(%q, %d) = %q, want %q", c.in, c.max, got, c.want)
			}
			if !utf8.ValidString(got) {
				t.Errorf("truncateCell produced invalid UTF-8: %q", got)
			}
			if width := ansi.StringWidth(got); width > c.max {
				t.Errorf("got %d columns, limit %d", width, c.max)
			}
		})
	}
}

// A cell of 40 CJK ideographs is 40 runes but 80 terminal DISPLAY cells. The old
// rune-count cap left it at 40 runes / 80 cells — blowing the very column-width
// budget the cap exists to enforce. The display-width cap keeps the result within
// cellMaxRunes cells (and rune-safe / valid UTF-8).
func TestTruncateCellBoundsDisplayWidth(t *testing.T) {
	got := truncateCell(strings.Repeat("中", 40), cellMaxRunes)
	if w := runewidth.StringWidth(got); w > cellMaxRunes {
		t.Errorf("CJK cell is %d display cells, exceeds the %d-cell budget: %q", w, cellMaxRunes, got)
	}
	if !utf8.ValidString(got) {
		t.Errorf("truncateCell produced invalid UTF-8: %q", got)
	}
}

func TestCellStringSanitizesControlChars(t *testing.T) {
	// A document field like "Line1\nLine2\twith\x1b[31m escape" must render as one
	// clean cell: newline/tab/CR collapse to a space, other control bytes (ESC,
	// DEL) drop out entirely — no line break, no raw terminal escape.
	got := cellString("Line1\nLine2\twith\x1b[31mred\rend\x7f")
	if strings.ContainsAny(got, "\n\r\t\x1b\x7f") {
		t.Errorf("cellString left control bytes in %q", got)
	}
	if got != "Line1 Line2 with[31mred end" {
		t.Errorf("cellString sanitized to %q, want %q", got, "Line1 Line2 with[31mred end")
	}
	// The default branch (non-string scalar) inherits the same sanitizing via
	// fmt.Sprintf. A stringer that emits control bytes must be scrubbed too.
	if s := cellString(ctrlStringer{}); strings.ContainsAny(s, "\n\x1b") {
		t.Errorf("default branch left control bytes in %q", s)
	}
}

type ctrlStringer struct{}

func (ctrlStringer) String() string { return "a\nb\x1bc" }

func TestRenderRowsTruncatesLongStringCells(t *testing.T) {
	// A long STRING value used to stretch its column to the full value width
	// (only nested map/array cells were capped). The table must stay bounded.
	long := strings.Repeat("a", 100)
	rows := []any{
		map[string]any{"title": long, "slug": "ok"},
	}
	var stdout, stderr bytes.Buffer
	w := newWriter(&stdout, &stderr)
	renderRows(w, rows, nil)
	out := stdout.String()

	if strings.Contains(out, long) {
		t.Errorf("100-char string cell was not truncated:\n%s", out)
	}
	if !strings.Contains(out, strings.Repeat("a", 57)+"...") {
		t.Errorf("expected the cell capped at 57 runes + \"...\":\n%s", out)
	}
	// No output line should exceed a sane bound (cap + short 'slug' col + sep).
	for _, line := range strings.Split(strings.TrimRight(out, "\n"), "\n") {
		if utf8.RuneCountInString(line) > 80 {
			t.Errorf("table line exceeds 80 runes (%d), truncation not bounding it:\n%s",
				utf8.RuneCountInString(line), line)
		}
	}
}

// A bare array of scalars (a `["a","b"]` list response) must render as a single
// "value" column — before the fix pickColumns found no object keys, so the loop
// produced an empty header + blank rows and silently dropped the values.
func TestRenderRowsScalarArray(t *testing.T) {
	rows := []any{"alpha", "beta", "gamma"}
	var stdout, stderr bytes.Buffer
	w := newWriter(&stdout, &stderr)
	renderRows(w, rows, nil)
	out := stdout.String()

	for _, want := range []string{"value", "alpha", "beta", "gamma"} {
		if !strings.Contains(out, want) {
			t.Errorf("scalar-array table missing %q:\n%s", want, out)
		}
	}
}

// The full renderTable entry: a top-level scalar-array payload renders its values.
func TestRenderTableTopLevelScalarArray(t *testing.T) {
	var stdout, stderr bytes.Buffer
	w := newWriter(&stdout, &stderr)
	renderTable(w, []byte(`["production","staging"]`))
	out := stdout.String()
	if !strings.Contains(out, "production") || !strings.Contains(out, "staging") {
		t.Errorf("top-level scalar array dropped by table renderer:\n%s", out)
	}
}

func TestRenderRowsEmptyEchoesCountMeta(t *testing.T) {
	// A user runs `?count=true` precisely to learn the match total. On the one
	// page where the number matters most — zero rows — the count/total must
	// still print (a filter that matched zero vs. an offset past the end).
	rows := []any{}
	meta := map[string]any{"count": float64(0), "total": float64(0)}
	var stdout, stderr bytes.Buffer
	w := newWriter(&stdout, &stderr)
	renderRows(w, rows, meta)
	if got := stdout.String(); got != "(no rows)\n\ncount: 0\ntotal: 0\n" {
		t.Errorf("empty-page count meta = %q, want %q", got, "(no rows)\n\ncount: 0\ntotal: 0\n")
	}
}

func TestRenderRowsEmptyNilMetaSilent(t *testing.T) {
	// No meta (or meta without a "count" key): the empty page prints only the
	// "(no rows)" line, no trailing blank or count.
	var stdout, stderr bytes.Buffer
	w := newWriter(&stdout, &stderr)
	renderRows(w, []any{}, nil)
	if got := stdout.String(); got != "(no rows)\n" {
		t.Errorf("empty-page nil meta = %q, want %q", got, "(no rows)\n")
	}
}

func TestRenderRowsGraphemeColumns(t *testing.T) {
	titles := []string{"🇳🇴", "👩🏽‍💻", "界", "e\u0301", "1️⃣", "🇳🇴🇳🇴🇳🇴"}
	var rows []any
	for _, title := range titles {
		rows = append(rows, map[string]any{"title": title, "next": "value"})
	}
	var buf bytes.Buffer
	renderRows(&writer{stdout: &buf}, rows, nil)
	lines := strings.Split(strings.TrimSuffix(buf.String(), "\n"), "\n")
	if len(lines) != len(titles)+2 || lines[0] != "title   next" || lines[1] != "------  -----" {
		t.Fatalf("unexpected table:\n%s", buf.String())
	}
	for i, title := range titles {
		prefix, ok := strings.CutSuffix(lines[i+2], "value")
		if !ok || strings.TrimRight(prefix, " ") != title || ansi.StringWidth(prefix) != 8 {
			t.Errorf("expected %q then value at offset 8, got %q", title, lines[i+2])
		}
	}
}

func TestRenderKVFlagKey(t *testing.T) {
	var buf bytes.Buffer
	renderKV(&writer{stdout: &buf}, map[string]any{"🇳🇴": "north", "ab": "south"})
	if got := buf.String(); got != "ab  south\n🇳🇴  north\n" {
		t.Errorf("misaligned values: %q", got)
	}
}

func TestCommandTableColumns(t *testing.T) {
	const north, south = "🇳🇴 Norge", "🇳🇴 Sør"
	var buf bytes.Buffer
	out := &writer{stdout: &buf, output: "table"}
	check := func(name, heading, marker string) {
		t.Run(name, func(t *testing.T) {
			want, count := -1, 0
			for _, line := range strings.Split(buf.String(), "\n") {
				if heading != "" && strings.Contains(line, heading) {
					want = ansi.StringWidth(line[:strings.Index(line, heading)])
				}
				prefix, _, found := strings.Cut(line, marker)
				if !found {
					continue
				}
				count++
				got := ansi.StringWidth(prefix)
				if heading == "" && count == 1 {
					want = got // The deploy summary has no column headings.
				}
				if got != want {
					t.Errorf("%q at column %d, want %d in %q", marker, got, want, line)
				}
			}
			if count != 2 {
				t.Fatalf("expected two rows with %q:\n%s", marker, buf.String())
			}
		})
		buf.Reset()
	}

	t.Run("groq", func(t *testing.T) {
		docGroqTable(out, []byte(`[{"title":"🇳🇴 Norge","next":"one"},{"title":"🇳🇴 Sør","next":"two"}]`))
		want := "title     next\n--------  ----\n🇳🇴 Norge  one\n🇳🇴 Sør    two\n"
		if buf.String() != want {
			t.Errorf("got %q, want %q", buf.String(), want)
		}
	})
	buf.Reset()

	renderMemberTable(out, []cloudclient.TeamMember{{Email: north, Role: "reader"}, {Email: south, Role: "reader"}})
	check("members", "ROLE", "reader")
	renderInvitationTable(out, []cloudclient.TeamInvitation{{Email: north, Role: "reader"}, {Email: south, Role: "reader"}})
	check("invitations", "ROLE", "reader")

	rows := []rankedBarkpark{
		{Status: "up", BP: cloudclient.Barkpark{Name: north, HealthStatus: "healthy"}},
		{Status: "up", BP: cloudclient.Barkpark{Name: south, HealthStatus: "healthy"}},
	}
	renderStatusRows(out, rows)
	check("status", "HEALTH", "healthy")
	rows[1].BP.Name = "Sør"
	renderStatusDeploy(out, &statusDeployReading{}, rows)
	check("deploy", "", "no deploy rows")
	renderVerifyProbes(out, []cloudclient.VerifyProbe{{Name: north}, {Name: south}})
	check("verify", "STATUS", "failed")

	renderFleetTable(out, []cloudclient.UsageInstanceRow{{Name: north}, {Name: south}})
	check("fleet", "DOCS", "—")
	a, b := north, south
	renderUsageMeters(out, map[string]cloudclient.UsageMeter{
		"documents": {Value: 1.0, MeasuredAt: &a, Source: "sample"},
		"datasets":  {Value: 2.0, MeasuredAt: &b, Source: "sample"},
	}, nil)
	check("meters", "SOURCE", "sample")

	renderHzTable(out, []string{"NAME", "TYPE"}, [][]string{{north, "node"}, {south, "node"}})
	check("hetzner", "TYPE", "node")

	withTempConfigHome(t)
	if err := SaveConfig(&Config{KnownServers: []ServerEntry{
		{Name: north, Server: "https://north.example.test"},
		{Name: south, Server: "https://south.example.test"},
	}}); err != nil {
		t.Fatal(err)
	}
	if code := runServers(out, nil); code != exitOK {
		t.Fatalf("servers exited with %d", code)
	}
	check("servers", "SERVER", "https://")
}

func TestRenderRowsAlignsWideRunes(t *testing.T) {
	// A CJK ideograph is one rune but occupies two terminal columns. With
	// rune-count padding the wide-value row over-shoots and the next column
	// starts a couple of cells to the right of the narrow-value row — a sheared
	// table. Display-width padding keeps every row's value column at the same
	// visual offset. (CJK ideographs are unambiguously wide, so this is
	// deterministic regardless of the runewidth east-asian-ambiguous setting.)
	rows := []any{
		map[string]any{"name": "世界", "v": "AA"},
		map[string]any{"name": "hi", "v": "BB"},
	}
	var stdout, stderr bytes.Buffer
	w := newWriter(&stdout, &stderr)
	renderRows(w, rows, nil)
	out := stdout.String()

	var wideRow, narrowRow string
	for _, ln := range strings.Split(out, "\n") {
		switch {
		case strings.Contains(ln, "AA"):
			wideRow = ln
		case strings.Contains(ln, "BB"):
			narrowRow = ln
		}
	}
	if wideRow == "" || narrowRow == "" {
		t.Fatalf("expected both data rows in output:\n%s", out)
	}
	// The value column must begin at the same DISPLAY offset on both rows.
	wideOff := runewidth.StringWidth(wideRow[:strings.Index(wideRow, "AA")])
	narrowOff := runewidth.StringWidth(narrowRow[:strings.Index(narrowRow, "BB")])
	if wideOff != narrowOff {
		t.Errorf("wide-rune column misaligned: value starts at display col %d on the CJK row but %d on the ASCII row\n%s",
			wideOff, narrowOff, out)
	}
}
