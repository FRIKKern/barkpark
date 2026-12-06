// Package barkui is BarkUI for Go terminal screens: the same skins, surfaces,
// knit corners and footer rule as the TypeScript terminal kit, read from the
// same two files (the BarkUI sheet and design/barkui-tui.json). Nothing here
// is typed by hand: tokens_gen.go is generated, and a test fails when it no
// longer matches its sources.
package barkui

//go:generate go run ./gen

import (
	"fmt"
	"strings"

	"github.com/charmbracelet/lipgloss"
	"github.com/charmbracelet/x/ansi"
)

// Corner is a knit corner style: soft, stitch, round or square.
type Corner string

// Role is what a terminal screen paints: ground, ink, quiet, line, row, focus,
// edge, action, onAction, danger. design/barkui-tui.json maps each to a token.
type Role string

// The roles a screen paints.
const (
	Ground   Role = "ground"
	Ink      Role = "ink"
	Quiet    Role = "quiet"
	Line     Role = "line"
	Row      Role = "row"
	Focus    Role = "focus"
	Edge     Role = "edge"
	Action   Role = "action"
	OnAction Role = "onAction"
	Danger   Role = "danger"
)

type pair struct {
	light, dark string
	alpha       float64
}

type row [3]string

type shape struct {
	Top    row
	Side   [2]string
	Bottom row
}

type footerSpec struct {
	Key       Role
	KeyBold   bool
	Words     Role
	Separator string
}

// Palette is one skin on one surface. The scheme is the terminal's: every
// colour is a lipgloss.AdaptiveColor holding the light and the dark arm.
type Palette struct {
	Skin    string
	Surface string
}

// New returns the palette for a skin and surface. An unknown skin falls back to
// DefaultSkin and an unknown surface to base, so a screen never paints a
// partial palette.
func New(skin, surface string) Palette {
	if _, ok := skins[skin]; !ok {
		skin = DefaultSkin
	}
	if _, ok := skins[skin][surface]; !ok {
		surface = "base"
	}
	return Palette{Skin: skin, Surface: surface}
}

// Default is the default skin on the base surface.
func Default() Palette { return New(DefaultSkin, "base") }

// Token is a sheet token on this palette's skin and surface. A token the sheet
// gives an alpha (the ring's halo) is laid over the surface's ground, since a
// cell has no alpha.
func (p Palette) Token(token string) (lipgloss.AdaptiveColor, bool) {
	c, ok := skins[p.Skin][p.Surface][token]
	if !ok {
		return lipgloss.AdaptiveColor{}, false
	}
	if c.alpha < 1 {
		g := skins[p.Skin][p.Surface]["background"]
		return lipgloss.AdaptiveColor{Light: blend(c.light, g.light, c.alpha), Dark: blend(c.dark, g.dark, c.alpha)}, true
	}
	return lipgloss.AdaptiveColor{Light: c.light, Dark: c.dark}, true
}

// Color is the colour a role paints with. It panics on a role the spec does
// not hold: callers pass the Role constants, so a typo is a programmer error.
func (p Palette) Color(r Role) lipgloss.AdaptiveColor {
	token, ok := roles[r]
	if !ok {
		panic("barkui: no role " + string(r))
	}
	c, ok := p.Token(token)
	if !ok {
		panic("barkui: role " + string(r) + " names " + token + ", which the sheet does not hold")
	}
	return c
}

// TokenOf is the sheet token a role paints with.
func TokenOf(r Role) string { return roles[r] }

// Footer draws a key-hint line by the footer rule: in each hint, the key (its
// first word) in the key's role and weight, the rest in the words' role. Hints
// are split on the rule's separator. The plain text is unchanged, so a line
// keeps its width and its words.
func (p Palette) Footer(line string) string {
	key := lipgloss.NewStyle().Foreground(p.Color(footerRule.Key)).Bold(footerRule.KeyBold)
	words := lipgloss.NewStyle().Foreground(p.Color(footerRule.Words))
	return FooterWith(line, key, words)
}

// FooterWith is Footer with the two styles given.
func FooterWith(line string, key, words lipgloss.Style) string {
	sep := footerRule.Separator
	hints := strings.Split(line, sep)
	var b strings.Builder
	for i, h := range hints {
		if i > 0 {
			b.WriteString(words.Render(sep))
		}
		body := strings.TrimLeft(h, " ")
		if lead := len(h) - len(body); lead > 0 {
			b.WriteString(words.Render(h[:lead]))
		}
		if body == "" {
			continue
		}
		k, rest, _ := strings.Cut(body, " ")
		b.WriteString(key.Render(k))
		if rest != "" || strings.HasSuffix(body, " ") {
			b.WriteString(words.Render(" " + rest))
		}
	}
	return b.String()
}

// Separator is the footer rule's separator between two hints.
func Separator() string { return footerRule.Separator }

// Corners lists the knit corner styles.
func Corners() []Corner { return []Corner{"soft", "stitch", "round", "square"} }

// Knit returns the three rows of a knit box `width` cells wide: the top, one
// row between (its two sides around blank cells) and the bottom. filled is a
// box of fill with half-row caps; otherwise it is a thin edge with the
// corner's step as one quadrant stitch. An unknown corner draws DefaultCorner.
func Knit(width int, c Corner, filled bool) [3]string {
	set := edgedShapes
	if filled {
		set = filledShapes
	}
	s, ok := set[c]
	if !ok {
		s = set[DefaultCorner]
	}
	mid := s.Side[0] + strings.Repeat(" ", max(0, width-lipgloss.Width(s.Side[0])-lipgloss.Width(s.Side[1]))) + s.Side[1]
	return [3]string{runRow(s.Top, width), mid, runRow(s.Bottom, width)}
}

func runRow(r row, width int) string {
	n := width - lipgloss.Width(r[0]) - lipgloss.Width(r[2])
	return r[0] + strings.Repeat(r[1], max(0, n)) + r[2]
}

// Card draws lines inside a thin knit edge `width` cells wide: the edge in
// `edge`, one blank column inside each side, each line cut or padded to fit.
// Below 6 columns there is no room for a card and the lines come back bare.
func Card(lines []string, width int, c Corner, edge lipgloss.Style) []string {
	if width < 6 {
		return lines
	}
	k := Knit(width, c, false)
	s, ok := edgedShapes[c]
	if !ok {
		s = edgedShapes[DefaultCorner]
	}
	inner := width - 4
	out := []string{edge.Render(k[0])}
	for _, l := range lines {
		if lipgloss.Width(l) > inner {
			l = ansi.Truncate(l, inner, "…")
		}
		pad := strings.Repeat(" ", inner-lipgloss.Width(l))
		out = append(out, edge.Render(s.Side[0])+" "+l+pad+" "+edge.Render(s.Side[1]))
	}
	return append(out, edge.Render(k[2]))
}

func blend(over, under string, alpha float64) string {
	var or, og, ob, ur, ug, ub int
	fmt.Sscanf(over, "#%02x%02x%02x", &or, &og, &ob)
	fmt.Sscanf(under, "#%02x%02x%02x", &ur, &ug, &ub)
	mix := func(a, b int) int {
		v := float64(a)*alpha + float64(b)*(1-alpha)
		return int(v + 0.5)
	}
	return fmt.Sprintf("#%02x%02x%02x", mix(or, ur), mix(og, ug), mix(ob, ub))
}
