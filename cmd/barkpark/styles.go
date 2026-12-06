package main

import (
	"github.com/FRIKKern/barkpark/internal/barkui"
	"github.com/FRIKKern/barkpark/internal/semrole"
	"github.com/charmbracelet/lipgloss"
)

// roleColor resolves one of the four semantic roles (ok/info/warn/danger) to its
// generated adaptive tone via the shared internal/semrole vocabulary — the CLI's
// seam onto design/tokens.json, so a status dot painted here means EXACTLY what
// the same role means in the SPA, Studio, and the portrait task board. It returns
// the AdaptiveColor unflattened, preserving the truecolor→256→16→NO_COLOR
// degradation ladder. It panics on an unknown role: callers pass compile-time
// constant role names, so a typo is a programmer error surfaced at startup rather
// than painted as an invisible zero-value colour.
func roleColor(role string) lipgloss.AdaptiveColor {
	c, ok := semrole.RoleColor(role)
	if !ok {
		panic("cmd/barkpark: unknown semrole role " + role)
	}
	return c
}

// desk is the terminal desk's palette: BarkUI's default skin (neutral, ink on
// paper) on the base surface, read from the same BarkUI sheet and terminal
// spec (design/barkui-tui.json) as the TypeScript terminal kit. Every chrome
// colour below is one of its roles; only data and state (the status dots, the
// save/fail line) keep their semrole colour.
var desk = barkui.Default()

var (
	ink       = desk.Color(barkui.Ink)   // words
	quiet     = desk.Color(barkui.Quiet) // muted words, 4.5:1 on the ground
	lineColor = desk.Color(barkui.Line)  // dividers and resting pane edges
	rowFill   = desk.Color(barkui.Row)   // a highlighted row: a quiet fill, never an edge bar
	focusEdge = desk.Color(barkui.Focus) // the focused pane's edge and a focused field

	// highlight was the evergreen accent; neutral has no accent, so the marks
	// that used it (the logo, the bulk ✓, a chosen option) draw in ink.
	highlight = ink
	dimText   = quiet

	// Status dots resolve through semrole off the generated status tones — no
	// inline hex. greenDot=ok / amberDot=warn / blueDot=info (design/tokens.json).
	greenDot = roleColor("ok")
	amberDot = roleColor("warn")
	blueDot  = roleColor("info")

	paneBorder = lipgloss.NewStyle().
			Border(lipgloss.NormalBorder(), false, true, false, false).
			BorderForeground(lineColor)

	activePaneBorder = lipgloss.NewStyle().
				Border(lipgloss.NormalBorder(), false, true, false, false).
				BorderForeground(focusEdge)

	headerStyle = lipgloss.NewStyle().
			Bold(true).
			Foreground(ink).
			Padding(0, 1)

	selectedItemStyle = lipgloss.NewStyle().
				Bold(true).
				Background(rowFill).
				Foreground(ink)

	normalItemStyle = lipgloss.NewStyle().
			Foreground(ink)

	dimStyle = lipgloss.NewStyle().
			Foreground(dimText)

	statusPublished = lipgloss.NewStyle().Foreground(greenDot)
	statusDraft     = lipgloss.NewStyle().Foreground(amberDot)
	statusActive    = lipgloss.NewStyle().Foreground(blueDot)

	dividerStyle = lipgloss.NewStyle().
			Foreground(lineColor)

	editorLabelStyle = lipgloss.NewStyle().
				Foreground(quiet).
				Bold(true)

	editorFieldStyle = lipgloss.NewStyle().
				Border(lipgloss.RoundedBorder()).
				BorderForeground(desk.Color(barkui.Edge)). // the 3:1 edge of a thing you operate
				Padding(0, 1)

	// A knit card's edge: the 3:1 edge colour, as the BarkUI terminal kit
	// draws an edged box (the divider grey would vanish on a dark ground).
	cardEdgeStyle = lipgloss.NewStyle().
			Foreground(desk.Color(barkui.Edge))

	// The top and bottom bars sit on the ground, as the BarkUI terminal kit's do.
	toolbarStyle = lipgloss.NewStyle().
			Foreground(quiet)

	breadcrumbStyle = lipgloss.NewStyle().
			Foreground(dimText)

	breadcrumbActiveStyle = lipgloss.NewStyle().
				Foreground(ink)

	logoStyle = lipgloss.NewStyle().
			Bold(true).
			Foreground(ink)

	// The chosen view: ink and underlined, as BarkUI's chosen switch value.
	activeTabStyle = lipgloss.NewStyle().
			Bold(true).
			Underline(true).
			Foreground(ink)

	publishBtnStyle = lipgloss.NewStyle().
			Background(desk.Color(barkui.Action)).
			Foreground(desk.Color(barkui.OnAction)).
			Bold(true).
			Padding(0, 2)

	selectActiveStyle = lipgloss.NewStyle().
				Bold(true).
				Foreground(ink)

	// The row a pane remembers while another pane has the keys: the same quiet
	// fill, in muted words, so only the focused pane's row reads as ink.
	inactiveCursorStyle = lipgloss.NewStyle().
				Foreground(quiet).
				Background(rowFill)

	focusedFieldStyle = lipgloss.NewStyle().
				Border(lipgloss.RoundedBorder()).
				BorderForeground(focusEdge).
				Padding(0, 1)
)

func statusStyle(status string) lipgloss.Style {
	switch status {
	case "published", "completed":
		return statusPublished
	case "active":
		return statusActive
	default:
		return statusDraft
	}
}
