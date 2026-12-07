package barkui_test

import (
	"bytes"
	"fmt"
	"math"
	"os"
	"strings"
	"testing"

	"github.com/charmbracelet/lipgloss"
	"github.com/charmbracelet/x/ansi"

	"github.com/FRIKKern/barkpark/internal/barkui"
	"github.com/FRIKKern/barkpark/internal/barkui/barkuigen"
)

// tokens_gen.go is what its two sources say, byte for byte. A change to the
// BarkUI sheet or to design/barkui-tui.json without `go generate
// ./internal/barkui` fails here, so the Go kit cannot drift from the sheet the
// TypeScript kit reads.
func TestTokensGenMatchesItsSources(t *testing.T) {
	sheet, err := os.ReadFile("../../api/priv/barkui/tokens.css")
	if err != nil {
		t.Fatal(err)
	}
	spec, err := os.ReadFile("../../design/barkui-tui.json")
	if err != nil {
		t.Fatal(err)
	}
	want, err := barkuigen.Generate(sheet, spec)
	if err != nil {
		t.Fatal(err)
	}
	got, err := os.ReadFile("tokens_gen.go")
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(got, want) {
		t.Fatal("internal/barkui/tokens_gen.go is stale: run `go generate ./internal/barkui`")
	}
}

// The hex for an hsl() colour is the TypeScript kit's: Math.round(c * 255).
func TestHSLToHexMatchesTheKit(t *testing.T) {
	for in, want := range map[string]string{
		"hsl(0 0% 100%)":         "#ffffff",
		"hsl(0 0% 3.9%)":         "#0a0a0a",
		"hsl(0 0% 95%)":          "#f2f2f2",
		"hsl(217.2 91.2% 59.8%)": "#3b82f6",
		"hsl(0 0% 3.9% / 0.15)":  "#0a0a0a",
		"hsl(142 72% 26%)":       "#137236",
	} {
		got, _, err := barkuigen.HSLToHex(in)
		if err != nil || got != want {
			t.Errorf("HSLToHex(%q) = %q, %v; want %q", in, got, err, want)
		}
	}
}

// Every knit row is exactly the box's width, for every corner, edged and filled.
func TestKnitRowsFillTheWidth(t *testing.T) {
	for _, c := range barkui.Corners() {
		for _, filled := range []bool{false, true} {
			for w := 6; w <= 40; w++ {
				for i, r := range barkui.Knit(w, c, filled) {
					if got := lipgloss.Width(r); got != w {
						t.Errorf("Knit(%d, %s, filled=%t) row %d is %d cells: %q", w, c, filled, i, got, r)
					}
				}
			}
		}
	}
}

// The silhouettes are the TypeScript kit's (js/packages/tui-kit reads the same design/barkui-tui.json).
func TestKnitMatchesTheKit(t *testing.T) {
	cases := []struct {
		c      barkui.Corner
		filled bool
		want   [3]string
	}{
		{"square", false, [3]string{"┌──────┐", "│      │", "└──────┘"}},
		{"stitch", false, [3]string{" ────── ", "│      │", " ────── "}},
		{"soft", false, [3]string{" ────── ", "│      │", " ────── "}},
		{"round", false, [3]string{" ▁▄──▄▁ ", "▏      ▕", " ▔▀──▀▔ "}},
		{"square", true, [3]string{"▗▄▄▄▄▄▄▖", "▐      ▌", "▝▀▀▀▀▀▀▘"}},
		{"stitch", true, [3]string{" ▄▄▄▄▄▄ ", "▐      ▌", " ▀▀▀▀▀▀ "}},
		{"soft", true, [3]string{" ▗▄▄▄▄▖ ", "        ", " ▝▀▀▀▀▘ "}},
		{"round", true, [3]string{"  ▄▄▄▄  ", "        ", "  ▀▀▀▀  "}},
	}
	for _, tc := range cases {
		if got := barkui.Knit(8, tc.c, tc.filled); got != tc.want {
			t.Errorf("Knit(8, %s, filled=%t) = %q, want %q", tc.c, tc.filled, got, tc.want)
		}
	}
}

// A card keeps its width and its words, and below 6 columns it steps aside.
func TestCardKeepsWidthAndWords(t *testing.T) {
	edge := lipgloss.NewStyle()
	rows := barkui.Card([]string{"Select a content type to begin", "enter open"}, 40, "soft", edge)
	if len(rows) != 4 {
		t.Fatalf("card has %d rows, want 4", len(rows))
	}
	for _, r := range rows {
		if w := lipgloss.Width(r); w != 40 {
			t.Errorf("card row is %d cells, want 40: %q", w, r)
		}
	}
	if !strings.Contains(ansi.Strip(rows[1]), "Select a content type to begin") {
		t.Errorf("card lost its words: %q", rows[1])
	}
	if got := barkui.Card([]string{"x"}, 5, "soft", edge); len(got) != 1 || got[0] != "x" {
		t.Errorf("a 5-column card should come back bare, got %q", got)
	}
}

// The footer rule styles a hint line without changing its text.
func TestFooterKeepsItsText(t *testing.T) {
	p := barkui.Default()
	for _, line := range []string{
		" j/k navigate  / search  h/l switch pane  enter select  s scope  ? keys  esc back  q quit",
		" 3 marked  space mark  ctrl+p publish marked  U unpub marked  esc clear",
		"q",
		"",
	} {
		if got := ansi.Strip(p.Footer(line)); got != line {
			t.Errorf("Footer changed the text:\n got %q\nwant %q", got, line)
		}
	}
}

// Every skin, in both schemes, on every surface keeps the words and the focus
// at contrast against the ground: ink and quiet 4.5:1, focus 3:1.
func TestRolesHoldContrastOnEverySkin(t *testing.T) {
	for _, skin := range barkui.SkinNames {
		for _, surface := range []string{"base", "raised", "sunken", "inverse"} {
			p := barkui.New(skin, surface)
			g := p.Color(barkui.Ground)
			for _, rc := range []struct {
				r   barkui.Role
				min float64
			}{{barkui.Ink, 4.5}, {barkui.Quiet, 4.5}, {barkui.Focus, 3}} {
				c := p.Color(rc.r)
				for _, mode := range []struct{ name, fg, bg string }{{"light", c.Light, g.Light}, {"dark", c.Dark, g.Dark}} {
					if got := contrast(mode.fg, mode.bg); got < rc.min {
						t.Errorf("%s/%s %s: %s on %s is %.2f:1, want %.1f:1", skin, surface, mode.name, rc.r, surface, got, rc.min)
					}
				}
			}
		}
	}
}

// The default palette is ink on paper: neutral, no accent anywhere.
func TestDefaultIsInkOnPaper(t *testing.T) {
	p := barkui.Default()
	if p.Skin != "neutral" || p.Surface != "base" {
		t.Fatalf("default palette is %s/%s, want neutral/base", p.Skin, p.Surface)
	}
	if ink, focus := p.Color(barkui.Ink), p.Color(barkui.Focus); ink != focus {
		t.Errorf("neutral focus %v should be the ink %v", focus, ink)
	}
	if got := barkui.New("no-such-skin", "nowhere"); got != p {
		t.Errorf("an unknown skin and surface should fall back to the default, got %+v", got)
	}
}

func contrast(a, b string) float64 {
	lum := func(hex string) float64 {
		var r, g, bl int
		fmt.Sscanf(hex, "#%02x%02x%02x", &r, &g, &bl)
		ch := func(v int) float64 {
			s := float64(v) / 255
			if s <= 0.03928 {
				return s / 12.92
			}
			return math.Pow((s+0.055)/1.055, 2.4)
		}
		return 0.2126*ch(r) + 0.7152*ch(g) + 0.0722*ch(bl)
	}
	x, y := lum(a), lum(b)
	return (math.Max(x, y) + 0.05) / (math.Min(x, y) + 0.05)
}
