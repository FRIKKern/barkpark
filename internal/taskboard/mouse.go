package taskboard

import tea "github.com/charmbracelet/bubbletea"

// mouseWheel is one wheel notch: on the board it steps the cursor (moveCursor),
// which rides SpineTopFor/slideTop for the #1878 1-line slide (a scroll-only
// wheel is impossible — Update force-syncs SpineScroll every message); in a
// reading frame it free-scrolls the prose one line WITHOUT moving the stop
// cursor. This is the SAME state a j/k keypress (board) or a space/u/d
// free-scroll (reading) reaches, so wheel and keyboard never disagree.
func (m Model) mouseWheel(delta int) (tea.Model, tea.Cmd) {
	if m.topFrame().Kind == FrameBoard {
		(&m).moveCursor(delta)
		return m, nil
	}
	(&m).freeScroll(delta)
	return m, nil
}

// mouseLeftPress resolves a click's Y through the compose-level hit map and acts:
// a scroll affordance = one wheel step; a spine row = move the cursor there and
// activate it, exactly like Enter. An out-of-range Y or chrome/none line is an
// honest no-op.
func (m Model) mouseLeftPress(y int) (tea.Model, tea.Cmd) {
	hits := m.ComposeHitMap()
	m.pendingClose, m.ui.Strip = "", ActionStrip{} // after mapping the visible strip
	if y < 0 || y >= len(hits) {
		return m, nil
	}
	switch tgt := hits[y]; tgt.Kind {
	case LineScrollUp:
		return m.mouseWheel(-1)
	case LineScrollDown:
		return m.mouseWheel(1)
	case LineSpineRow:
		if m.topFrame().Kind == FrameBoard {
			return m.boardClickActivate(tgt.CursorIndex)
		}
		return m.readingClickActivate(tgt.CursorIndex)
	}
	return m, nil
}
