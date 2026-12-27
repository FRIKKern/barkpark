package main

import (
	"fmt"
	"strings"
)

// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  BULK PUBLISH / UNPUBLISH                                                 ║
// ║                                                                          ║
// ║  Studio-E3 parity for the terminal. `space` on a doc-list row marks /    ║
// ║  unmarks it (✓ prefix); with marks present, `ctrl+p` publishes every     ║
// ║  marked doc and `U` twice unpublishes them — the same keys the editor    ║
// ║  uses for one doc, widened to the marked set when the focus is a list    ║
// ║  pane. The first U only arms, like delete; esc or any other key disarms. ║
// ║  `esc` clears the marks first (the second esc navigates back as usual).  ║
// ║                                                                          ║
// ║  Marks key on the BARE published id + remember the doc type and whether  ║
// ║  the row was a draft, in the order marked, so a mark survives the        ║
// ║  draft↔published id flip and writes run in a stable order. Publish skips ║
// ║  rows with no draft (the desk does too); each other id mutates on its    ║
// ║  own, failures count and the first error is shown verbatim.              ║
// ╚══════════════════════════════════════════════════════════════════════════╝

// cursorDocItem returns the focused doc-list pane's highlighted doc row, or
// nil when the focus is not on a doc row (structure rows, editor, dividers).
func (m *model) cursorDocItem() *PaneItem {
	if m.focus.Target != FocusPane || m.focus.PaneIndex >= len(m.panes) {
		return nil
	}
	pane := &m.panes[m.focus.PaneIndex]
	if !pane.IsDocList || pane.Cursor >= len(pane.Items) {
		return nil
	}
	item := &pane.Items[pane.Cursor]
	if item.Doc == nil {
		return nil
	}
	return item
}

// bulkMark is one marked doc: bare published id, type, and whether the row
// was a draft when marked.
type bulkMark struct {
	ID    string
	Type  string
	Draft bool
}

// markKey returns the marked-set key for a doc row: the bare published id.
func markKey(item *PaneItem) string {
	return strings.TrimPrefix(item.Doc.ID, "drafts.")
}

// markIndex is the position of the bare id in the marked list, or -1.
func (m *model) markIndex(id string) int {
	for i, mk := range m.marked {
		if mk.ID == id {
			return i
		}
	}
	return -1
}

// toggleMark marks/unmarks the highlighted doc-list row (space in a pane).
func (m *model) toggleMark() {
	item := m.cursorDocItem()
	if item == nil {
		return
	}
	typeName := ""
	if item.SourceNode != nil {
		typeName = item.SourceNode.TypeName
	}
	if typeName == "" && item.Doc != nil {
		typeName = item.Doc.Type
	}
	if typeName == "" {
		return
	}

	key := markKey(item)
	if i := m.markIndex(key); i >= 0 {
		m.marked = append(m.marked[:i], m.marked[i+1:]...)
	} else {
		m.marked = append(m.marked, bulkMark{ID: key, Type: typeName, Draft: publishState(item.Doc) == "draft"})
	}
}

// clearMarks empties the marked set (esc in a pane while marks exist).
func (m *model) clearMarks() {
	m.marked = nil
}

// bulkPublish / bulkUnpublish run the action over every marked doc, in the
// order marked. Publish skips rows with no draft. The status line reports
// done/skipped/failed counts with the first error verbatim. Marks clear
// afterwards and the panes re-query.
//
// Publish refuses while a marked doc has unsaved edits, as ctrl+p in the
// editor does: the server would publish the draft without them.
func (m *model) bulkPublish() {
	if m.markedWithEdits() {
		m.setStatus("save first (ctrl+s) — a marked document has unsaved edits", true)
		return
	}
	m.bulkAction("publish")
}

func (m *model) bulkUnpublish() { m.bulkAction("unpublish") }

func (m *model) bulkAction(action string) {
	if len(m.marked) == 0 {
		return
	}

	done, skipped, failed := 0, 0, 0
	firstErr := ""
	for _, mk := range m.marked {
		var err error
		if action == "publish" {
			if !mk.Draft {
				skipped++
				continue
			}
			err = m.ds.Publish(mk.Type, mk.ID)
		} else {
			err = m.ds.Unpublish(mk.Type, mk.ID)
		}
		if err != nil {
			failed++
			if firstErr == "" {
				firstErr = err.Error()
			}
			continue
		}
		done++
	}

	m.marked = nil
	m.refreshDocViews()

	parts := []string{fmt.Sprintf("%sed %d", action, done)}
	if skipped > 0 {
		parts = append(parts, fmt.Sprintf("skipped %d", skipped))
	}
	if failed > 0 {
		parts = append(parts, fmt.Sprintf("failed %d: %s", failed, firstErr))
	}
	m.setStatus(strings.Join(parts, " · "), failed > 0)
}
