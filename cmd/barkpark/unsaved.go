package main

import (
	"encoding/json"
	"maps"
	"slices"
	"strings"
	"time"

	tea "github.com/charmbracelet/bubbletea"
)

// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  UNSAVED EDITS                                                           ║
// ║                                                                          ║
// ║  Committed field edits wait in dirtyValues until ctrl+s. They belong to  ║
// ║  ONE document (editOwner): saveDocument refuses to write them to any     ║
// ║  other, and every key that would close that document asks first.         ║
// ║                                                                          ║
// ║  The question is the two-press shape of delete, with two rules more. A   ║
// ║  press confirms only leaveWait after the one before it, so keys that     ║
// ║  were queued behind a slow save answer nothing. The time a refresh takes ║
// ║  does not count. And esc never confirms: it takes the question back, so  ║
// ║  going back asks for X instead.                                          ║
// ║                                                                          ║
// ║  Edits are dropped only when the switch has worked. editBase then puts   ║
// ║  the stored values back, with no read from the server.                   ║
// ╚══════════════════════════════════════════════════════════════════════════╝

// docKey names a document across its draft and published rows.
type docKey struct {
	typ string
	id  string // without drafts.
}

// leaveAsk is a pending question: what would close the document, and when it
// was last asked. The zero value is no question.
type leaveAsk struct {
	action string
	at     time.Time
}

const (
	leaveQuit  = "quit"
	leaveBack  = "back"
	leaveScope = "scope"

	// leaveWait is how long after a press the next one counts as an answer. It
	// is longer than the delay before a held key starts to repeat on the
	// common setups (X11 waits 660 ms).
	leaveWait = 750 * time.Millisecond
)

// openDocKey names the document in the editor.
func (m model) openDocKey() docKey {
	if m.selectedDoc == nil || m.editorSchema == nil {
		return docKey{}
	}
	return docKey{typ: m.editorSchema.Name, id: publishedID(m.selectedDoc.ID)}
}

// setEdit records a field's new value as an unsaved edit of the open document.
// It is the only writer of dirtyValues. A value equal to the shown one is no
// edit, and a field set back to its stored value stops being one.
func (m *model) setEdit(name, val string) {
	if m.dirty && m.editOwner != m.openDocKey() {
		m.setStatus(m.foreignEdits(), true)
		return
	}
	if m.fieldHolds(name, val) {
		return
	}
	if !m.dirty {
		m.dirty = true
		m.dirtyValues = make(map[string]string)
		m.editOwner = m.openDocKey()
		m.editBase = copyDocFields(m.selectedDoc)
	}
	m.restoreDoc()
	delete(m.dirtyValues, name)
	if !m.fieldHolds(name, val) {
		m.dirtyValues[name] = val
	}
	if len(m.dirtyValues) == 0 {
		m.clearEdits()
		return
	}
	m.applyDirtyToDoc()
}

// fieldHolds reports whether the field already shows val.
func (m model) fieldHolds(name, val string) bool {
	if f := m.editorField(name); f != nil && f.Type == FieldArray {
		items, ok := m.arrayStringItems(name)
		if !ok {
			return false
		}
		if items == nil {
			items = []string{}
		}
		b, _ := json.Marshal(items) // []string never fails to marshal
		return string(b) == val
	}
	return m.getFieldValue(name) == val
}

// foreignEdits says whose the unsaved edits are when that document is not the
// open one.
func (m model) foreignEdits() string {
	return "not saved: the unsaved edits belong to " + m.editOwner.typ + " " + m.editOwner.id +
		", not to the document on screen"
}

// clearEdits forgets the unsaved edits: they are saved, or their document is
// gone.
func (m *model) clearEdits() {
	m.dirty = false
	m.dirtyValues = nil
	m.editOwner = docKey{}
	m.editBase = nil
	m.saveFailed = ""
}

// dropEdits throws the unsaved edits away and shows the stored values again.
func (m *model) dropEdits() {
	m.restoreDoc()
	m.clearEdits()
}

// restoreDoc puts the stored values back into the open document.
// applyDirtyToDoc writes edits straight into it, and a list row holds the same
// document, so forgetting dirtyValues alone would show lost words as saved.
func (m *model) restoreDoc() {
	if m.selectedDoc == nil || m.editBase == nil || m.editOwner != m.openDocKey() {
		return
	}
	base := copyDocFields(m.editBase)
	m.selectedDoc.Title = base.Title
	m.selectedDoc.Status = base.Status
	m.selectedDoc.Values = base.Values
	m.selectedDoc.Extra = base.Extra
}

// changeStored runs change on the open document's stored values, under the
// unsaved edits.
func (m *model) changeStored(change func()) {
	if !m.dirty {
		change()
		return
	}
	m.restoreDoc()
	change()
	m.editBase = copyDocFields(m.selectedDoc)
	m.applyDirtyToDoc()
}

// copyDocFields copies the parts of d that an edit can change.
func copyDocFields(d *Doc) *Doc {
	if d == nil {
		return nil
	}
	extra := maps.Clone(d.Extra)
	for k, raw := range extra {
		extra[k] = slices.Clone(raw)
	}
	return &Doc{Title: d.Title, Status: d.Status, Values: maps.Clone(d.Values), Extra: extra}
}

// askLeave reports whether action may close the open document now. With unsaved
// edits it asks, and only the same action, pressed again after leaveWait, is a
// yes. confirms is false for a key that must never be the yes.
func (m *model) askLeave(action string, confirms bool) bool {
	if !m.dirty {
		return true
	}
	now := keyClock()
	if confirms && m.leaveWas.action == action && now.Sub(m.leaveWas.at) >= leaveWait {
		return true
	}
	m.leaveNow = leaveAsk{action: action, at: now}
	return false
}

// pauseLeaveWait takes d, the time a refresh held the keys back, out of
// leaveWait: a press queued behind it is no answer. The questions move by d and
// not to the present, or a stream of refreshes would keep any press from
// counting.
func (m *model) pauseLeaveWait(d time.Duration) {
	m.leaveNow.at = m.leaveNow.at.Add(d)
	m.discardAt = m.discardAt.Add(d)
}

// mayLeave is askLeave with the question in the status line. leave says which
// key leaves, and what it does.
func (m *model) mayLeave(action string, confirms bool, leave string) bool {
	if m.askLeave(action, confirms) {
		return true
	}
	if m.saveFailed != "" {
		m.setStatusInfo("save failed, still unsaved — ctrl+s retries · " + leave + " · esc stays · " + m.saveFailed)
		return false
	}
	m.setStatusInfo("unsaved edits — ctrl+s saves · " + leave + " · esc stays")
	return false
}

// handleLeaveAnswer handles the key after a question. It returns false when the
// key goes on to its own handler, which decides whether it is a yes.
func (m *model) handleLeaveAnswer(key string) bool {
	m.leaveWas, m.leaveNow = m.leaveNow, leaveAsk{}
	switch {
	case m.leaveWas.action == "":
		return false
	case m.leaveWas.action == leaveScope:
		// The selector asks in its own box and has its own esc.
		m.selector.err = ""
		return false
	case key == "esc":
		return true
	case key == "ctrl+s":
		m.saveDocument()
		m.refreshViewport()
		return true
	case key == "X" && m.leaveWas.action == leaveBack:
		if m.mayGoBack(true) {
			m.dropEdits()
			m.popPath()
		}
		return true
	}
	return false
}

// quit leaves bp. q and ctrl+c are one question.
func (m model) quit(key string) (tea.Model, tea.Cmd) {
	if !m.mayLeave(leaveQuit, true, key+" again quits without them") {
		return m, nil
	}
	return m, tea.Quit
}

// goBack closes the rightmost column, and the document with it. The key that
// asked is esc or a move to the left, so another key has to answer.
func (m *model) goBack() {
	if m.mayGoBack(false) {
		m.popPath()
	}
}

func (m *model) mayGoBack(confirms bool) bool {
	return m.mayLeave(leaveBack, confirms, "X goes back without them")
}

func (m *model) popPath() {
	m.path = m.path[:len(m.path)-1]
	m.rebuildPanes()
}

// mayOpen asks before another document or list takes the open one's place.
func (m *model) mayOpen(what string) bool {
	return m.mayLeave("open "+what, true, "enter again opens without them")
}

// backIntoEditor moves the focus into the open document as it is.
func (m *model) backIntoEditor() {
	m.focus.Target = FocusEditor
	m.fieldCursor = 0
	m.resetViewport()
}

// drillStructure opens the structure row item, whose path is path. With unsaved
// edits the row the document was opened through just leads back to it.
func (m model) drillStructure(item PaneItem, path []string) (tea.Model, tea.Cmd) {
	if m.dirty {
		if m.leadsToOpenDoc(item, path) {
			if m.focus.PaneIndex < len(m.panes)-1 {
				m.focus.PaneIndex++
			} else {
				m.backIntoEditor()
			}
			return m, nil
		}
		if !m.mayOpen(strings.Join(path, "/")) {
			return m, nil
		}
	}
	next := m
	next.clearEdits()
	next.path = path
	next.rebuildPanes()
	if m.dirty && next.openReadFailed() {
		m.setStatus("could not read it — your unsaved edits are still here", true)
		return m, nil
	}
	if next.showEditor {
		next.focus.Target = FocusEditor
		next.fieldCursor = 0
		next.resetViewport()
	} else if next.focus.PaneIndex < len(next.panes)-1 {
		next.focus.PaneIndex++
	}
	return next, nil
}

// leadsToOpenDoc reports whether item is the row the open document's column was
// opened from.
func (m model) leadsToOpenDoc(item PaneItem, path []string) bool {
	if !slices.Equal(path, m.path) {
		return false
	}
	child := opensTo(item.SourceNode)
	if child == nil {
		return false
	}
	return child.Type != NodeDocument || child.TypeName == m.editOwner.typ
}

// openReadFailed reports whether the rightmost column could not be read.
func (m model) openReadFailed() bool {
	return m.docReadFailed || (len(m.panes) > 0 && m.panes[len(m.panes)-1].ReadFailed)
}

// openWritten re-queries the lists and opens the document that was just made.
// Unsaved edits of the one that was open are dropped only when the new one is
// there to open.
func (m *model) openWritten(id, typeName string) {
	if !m.dirty {
		m.rebuildPanes()
		m.selectAndOpenDoc(id, typeName)
		return
	}
	m.refreshDocViews()
	if m.findDocInPanes(id, typeName) == nil {
		return
	}
	m.dropEdits()
	m.selectAndOpenDoc(id, typeName)
}

// findDocTwin returns the row of the same document under its other id: a save
// gives a published document a draft, and a publish takes it away.
func (m *model) findDocTwin(id, docType string) *Doc {
	if bare := publishedID(id); bare != id {
		return m.findDocInPanes(bare, docType)
	}
	return m.findDocInPanes("drafts."+id, docType)
}

// markedWithEdits reports whether the document with unsaved edits is marked.
func (m *model) markedWithEdits() bool {
	i := m.markIndex(m.editOwner.id)
	return m.dirty && i >= 0 && m.marked[i].Type == m.editOwner.typ
}
