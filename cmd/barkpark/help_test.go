package main

import (
	"strings"
	"testing"

	tea "github.com/charmbracelet/bubbletea"
)

// Help-overlay pins (2026-06-12): `?` opens the full grouped key reference
// from pane AND paper focus, the curated rows cover every load-bearing verb
// the one-line help bar can't fit, and the overlay scrolls/windows.

func TestHelpOverlayOpensAndCloses(t *testing.T) {
	m := bulkModel() // pane focus

	next, _ := m.handleKey(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune{'?'}})
	nm := next.(model)
	if !nm.helpOpen {
		t.Fatal("? should open the help overlay from pane focus")
	}

	// esc closes; panes/focus untouched.
	after, _ := nm.handleKey(tea.KeyMsg{Type: tea.KeyEsc})
	am := after.(model)
	if am.helpOpen {
		t.Error("esc should close the overlay")
	}
	if am.focus != m.focus {
		t.Errorf("focus must be untouched, got %+v", am.focus)
	}
}

func TestHelpOverlayCoversLoadBearingVerbs(t *testing.T) {
	m := model{helpOpen: true, width: 110, height: 44}
	out := m.renderHelpOverlay(110, 60)

	// One row per shipped verb family — the drift guard for new keybindings.
	for _, want := range []string{
		"diff draft ↔ published",
		"revision history",
		"mark / unmark row for bulk",
		"publish / unpublish every marked doc",
		"create workspace / project",
		"claim / close task",
		"duplicate",
		"discard draft (twice to confirm)",
		"editing happens in Studio",
		"cycle pane focus / editor", // tab / S-tab pane cycling (tui_update.go)
	} {
		if !strings.Contains(out, want) {
			t.Errorf("help overlay missing %q", want)
		}
	}
}

func TestHelpOverlayScrollWindows(t *testing.T) {
	m := model{helpOpen: true}
	short := m.renderHelpOverlay(100, 18) // small view → must window
	if !strings.Contains(short, "more") {
		t.Errorf("small view should show the overflow indicator:\n%s", short)
	}

	m.helpScroll = len(helpLines(100)) - 1
	end := m.renderHelpOverlay(100, 18)
	if strings.Contains(end, "more") {
		t.Error("scrolled-to-end view must not claim more rows")
	}

	// Scrolled to the very bottom the window must stay a full page — it must
	// not shrink one row at a time down to a lone trailing line adrift in the
	// modal. height 18 → maxRows = max(18-8, 4) = 10, so the top clamps to
	// len-maxRows and the last full page of rows renders.
	all := helpLines(100)
	maxRows := maxInt(18-8, 4)
	pageStart := maxInt(len(all)-maxRows, 0)
	want, shown := 0, 0
	for _, line := range all[pageStart:] {
		if line == "" {
			continue // blank section separators don't count as rows
		}
		want++
		if strings.Contains(end, line) {
			shown++
		}
	}
	if want <= 1 {
		t.Fatalf("test setup: expected a multi-row last page, got %d", want)
	}
	if shown != want {
		t.Errorf("bottom of scroll should render the full last page (%d rows), got %d:\n%s", want, shown, end)
	}
}

func TestHelpOverlayGGJumpsTopBottom(t *testing.T) {
	m := model{helpOpen: true, helpScroll: 3, height: 20}

	// G jumps to the max scroll the render window can actually reach
	// (len-maxRows, a full trailing page) — NOT len-1, or the last page of k
	// presses is dead against the render clamp.
	after, _ := m.handleHelpKey(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune{'G'}})
	am := after.(model)
	if want := helpMaxScroll(m.width, m.paneHeight()); am.helpScroll != want {
		t.Errorf("G should jump to max scroll (%d), got %d", want, am.helpScroll)
	}

	// g jumps back to the top.
	back, _ := am.handleHelpKey(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune{'g'}})
	bm := back.(model)
	if bm.helpScroll != 0 {
		t.Errorf("g should jump to top (0), got %d", bm.helpScroll)
	}
}

// TestHelpScrollNeverOverclamps is the drift guard for the over-clamp bug:
// down/j and G must never push helpScroll past the render window's max, and one
// k from the bottom must immediately move the rendered window (no dead presses).
func TestHelpScrollNeverOverclamps(t *testing.T) {
	for _, height := range []int{10, 18, 24, 40} {
		m := model{helpOpen: true, height: height}
		max := helpMaxScroll(m.width, m.paneHeight())

		// Mash j well past the end.
		for i := 0; i < len(helpLines(m.width))+5; i++ {
			next, _ := m.handleHelpKey(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune{'j'}})
			m = next.(model)
		}
		if m.helpScroll != max {
			t.Errorf("height %d: j to the end should land on max (%d), got %d", height, max, m.helpScroll)
		}

		// G lands on the same bound, never past it.
		gm, _ := m.handleHelpKey(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune{'G'}})
		m = gm.(model)
		if m.helpScroll != max {
			t.Errorf("height %d: G should land on max (%d), got %d", height, max, m.helpScroll)
		}

		// Render at paneHeight — the height the production render path receives —
		// so the handler bound and the render clamp agree. One k must move it.
		ph := m.paneHeight()
		before := m.renderHelpOverlay(120, ph)
		km, _ := m.handleHelpKey(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune{'k'}})
		m = km.(model)
		after := m.renderHelpOverlay(120, ph)
		if max > 0 && before == after {
			t.Errorf("height %d: one k from the bottom should change the window", height)
		}
	}
}

func TestHelpScrollAfterResize(t *testing.T) {
	small := tea.WindowSizeMsg{Width: 80, Height: 16}
	large := tea.WindowSizeMsg{Width: 100, Height: 32}
	narrow := tea.WindowSizeMsg{Width: 46, Height: 32}
	for _, tc := range []struct {
		name       string
		from, to   tea.WindowSizeMsg
		jump, step string
		delta      int
	}{
		{"grow", small, large, "G", "k", -1},
		{"widen", narrow, large, "G", "k", -1},
		{"shrink", large, small, "G", "j", 1},
		{"top", small, large, "g", "j", 1},
	} {
		t.Run(tc.name, func(t *testing.T) {
			d := newDesk(t)
			d.send("initial size", tc.from)
			d.press("?", tc.jump)
			old := d.m.helpScroll
			d.send("resize", tc.to)
			top := minInt(old, helpMaxScroll(d.m.width, d.m.paneHeight()))
			before := d.m.View()
			d.press(tc.step)
			if d.m.helpScroll != top+tc.delta || d.m.View() == before {
				t.Fatalf("%s from visible row %d: got row %d, want a visible move to %d",
					tc.step, top, d.m.helpScroll, top+tc.delta)
			}
		})
	}
}

func TestDiffScrollAfterResize(t *testing.T) {
	d := newDesk(t)
	d.send("initial size", tea.WindowSizeMsg{Width: 80, Height: 16})
	d.m.diffOpen = true
	d.m.diffLines = strings.Fields(strings.Repeat("old new ", 30))
	d.press("G")
	d.send("resize", tea.WindowSizeMsg{Width: 100, Height: 32})
	before := d.m.View()
	d.press("k")
	if want := d.m.diffMaxScroll(d.m.paneHeight()) - 1; d.m.diffScroll != want || d.m.View() == before {
		t.Fatalf("k after resize: got row %d, want a visible move to %d", d.m.diffScroll, want)
	}
}

func TestScrollThroughHiddenResize(t *testing.T) {
	visible := tea.WindowSizeMsg{Width: 46, Height: 32}
	for _, tc := range []struct {
		name   string
		hidden tea.WindowSizeMsg
		diff   bool
	}{
		{"help controls only", tea.WindowSizeMsg{Width: 100, Height: 5}, false},
		{"help too short", tea.WindowSizeMsg{Width: 100, Height: 4}, false},
		{"help zero size", tea.WindowSizeMsg{}, false},
		{"diff too narrow", tea.WindowSizeMsg{Width: 15, Height: 42}, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			d := newDesk(t)
			d.send("initial size", visible)
			scroll := func() int { return d.m.helpScroll }
			if tc.diff {
				d.m.diffOpen = true
				d.m.diffLines = strings.Fields(strings.Repeat("old new ", 30))
				scroll = func() int { return d.m.diffScroll }
			} else {
				d.press("?")
			}
			d.press("G")
			row, before := scroll(), d.m.View()
			d.send("hide", tc.hidden)
			d.send("restore", visible)
			if scroll() != row || d.m.View() != before {
				t.Fatalf("restored row %d, want the same view at row %d", scroll(), row)
			}
			d.press("k")
			if scroll() != row-1 || d.m.View() == before {
				t.Fatalf("first k after restore: got row %d, want a visible move to %d", scroll(), row-1)
			}
		})
	}
}

func TestHelpResizeVisibleRows(t *testing.T) {
	for _, width := range []int{46, 100} {
		seen, hidden := false, false
		for height := 1; height <= 12; height++ {
			d := newDesk(t)
			d.send("initial size", tea.WindowSizeMsg{Width: 32, Height: 16})
			d.press("?", "G")
			saved := d.m.helpScroll
			d.send("too short", tea.WindowSizeMsg{Width: 100, Height: 4})
			d.send("too narrow", tea.WindowSizeMsg{Width: 15, Height: 32})
			d.send("resize", tea.WindowSizeMsg{Width: width, Height: height})
			last := helpMaxScroll(width, d.m.paneHeight())
			if saved <= last {
				t.Fatalf("need a resize that would move row %d, got limit %d", saved, last)
			}
			// Bubble Tea keeps the bottom of an oversized frame. On the last
			// page the final description ends in "entry" at both widths.
			lines := strings.Split(d.m.View(), "\n")
			screen := strings.Join(lines[maxInt(0, len(lines)-height):], "\n")
			want := saved
			if strings.Contains(screen, "entry") {
				seen = true
				want = last
			} else {
				hidden = true
			}
			if d.m.helpScroll != want {
				t.Errorf("%dx%d: got row %d, want %d with this screen:\n%s", width, height, d.m.helpScroll, want, screen)
			}
		}
		if !seen || !hidden {
			t.Fatalf("width %d: did not exercise both hidden and visible Help text", width)
		}
	}
}
