package main

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	tea "github.com/charmbracelet/bubbletea"
)

// Bulk publish/unpublish pins (Studio-E3 parity, 2026-06-11): space marks
// doc-list rows by BARE published id, ctrl+p/U run the action over the set
// (each id individually; partial failure reported with the first error),
// marks survive the draft↔published id flip and clear after the action.

func bulkModel() model {
	node := &StructureNode{TypeName: "post"}
	return model{
		focus: focusState{Target: FocusPane, PaneIndex: 0},
		panes: []Pane{{
			Node:      node,
			IsDocList: true,
			Items: []PaneItem{
				{ID: "drafts.p1", Doc: &Doc{ID: "drafts.p1", Status: "draft"}, SourceNode: node},
				{ID: "drafts.p2", Doc: &Doc{ID: "drafts.p2", Status: "draft"}, SourceNode: node},
				{ID: "p3", Doc: &Doc{ID: "p3", Status: "published"}, SourceNode: node},
			},
		}},
		width:  100,
		height: 40,
	}
}

func TestToggleMarkKeysOnBareID(t *testing.T) {
	m := bulkModel()

	m.toggleMark() // cursor 0 → drafts.p1 marks as p1
	if len(m.marked) != 1 || m.marked[0] != (bulkMark{ID: "p1", Type: "post", Draft: true}) {
		t.Fatalf("marked = %v, want p1 post draft", m.marked)
	}

	m.toggleMark() // same row unmarks
	if len(m.marked) != 0 {
		t.Errorf("toggle should unmark, got %v", m.marked)
	}

	// Non-doc rows never mark.
	m.panes[0].Items[0].Doc = nil
	m.toggleMark()
	if len(m.marked) != 0 {
		t.Errorf("structure rows must not mark, got %v", m.marked)
	}
}

func TestBulkPublishPartialFailure(t *testing.T) {
	var published []string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodGet {
			// refreshDocViews re-queries the panes after the action.
			_, _ = w.Write([]byte(`{"result":{"documents":[],"count":0}}`))
			return
		}
		body, _ := io.ReadAll(r.Body)
		var req struct {
			Mutations []map[string]map[string]string `json:"mutations"`
		}
		_ = json.Unmarshal(body, &req)
		id := req.Mutations[0]["publish"]["id"]
		if id == "p2" {
			w.WriteHeader(http.StatusConflict)
			_, _ = w.Write([]byte(`{"error":"boom"}`))
			return
		}
		published = append(published, id)
		_, _ = w.Write([]byte(`{}`))
	}))
	defer srv.Close()

	m := listModel(t, srv.URL, "post")
	m.marked = []bulkMark{{ID: "p1", Type: "post", Draft: true}, {ID: "p2", Type: "post", Draft: true}}

	m.bulkPublish()

	if len(published) != 1 || published[0] != "p1" {
		t.Errorf("published = %v, want just p1", published)
	}
	if m.marked != nil {
		t.Errorf("marks should clear after the action, got %v", m.marked)
	}
	if !m.statusErr || !strings.Contains(m.status, "published 1 · failed 1: ") {
		t.Errorf("status should report partial failure, got %q (err=%v)", m.status, m.statusErr)
	}
}

// Publish runs in the order marked and skips rows with no draft: marking
// drafts.p1, p3 (published only), drafts.p2 posts p1 then p2, never p3.
func TestBulkPublishSkipsPublishedOnlyInMarkOrder(t *testing.T) {
	var published []string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodGet {
			_, _ = w.Write([]byte(`{"result":{"documents":[],"count":0}}`))
			return
		}
		body, _ := io.ReadAll(r.Body)
		var req struct {
			Mutations []map[string]map[string]string `json:"mutations"`
		}
		_ = json.Unmarshal(body, &req)
		published = append(published, req.Mutations[0]["publish"]["id"])
		_, _ = w.Write([]byte(`{}`))
	}))
	defer srv.Close()

	m := bulkModel()
	m.ds = listModel(t, srv.URL, "post").ds
	for _, row := range []int{0, 2, 1} { // drafts.p1, p3, drafts.p2
		m.panes[0].Cursor = row
		m.toggleMark()
	}

	next, _ := m.handleKey(tea.KeyMsg{Type: tea.KeyCtrlP})
	nm := next.(model)

	if strings.Join(published, ",") != "p1,p2" {
		t.Errorf("published = %v, want p1 then p2", published)
	}
	if nm.statusErr || !strings.Contains(nm.status, "published 2 · skipped 1") || strings.Contains(nm.status, "failed") {
		t.Errorf("status = %q (err=%v), want published 2 · skipped 1", nm.status, nm.statusErr)
	}
}

func TestBulkUnpublishAllOK(t *testing.T) {
	count := 0
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodGet {
			_, _ = w.Write([]byte(`{"result":{"documents":[],"count":0}}`))
			return
		}
		count++
		_, _ = w.Write([]byte(`{}`))
	}))
	defer srv.Close()

	m := listModel(t, srv.URL, "post")
	m.marked = []bulkMark{{ID: "p1", Type: "post", Draft: true}, {ID: "p3", Type: "post"}}

	m.bulkUnpublish()

	if count != 2 {
		t.Errorf("want 2 unpublish calls, got %d", count)
	}
	if m.statusErr || !strings.Contains(m.status, "unpublished 2") {
		t.Errorf("status = %q (err=%v)", m.status, m.statusErr)
	}
}

func TestMarkedRowRendersCheck(t *testing.T) {
	m := bulkModel()
	m.marked = []bulkMark{{ID: "p1", Type: "post", Draft: true}}

	marked := strings.Join(m.renderPaneItem(m.panes[0].Items[0], 40, false, false, true), "\n")
	if !strings.Contains(marked, "✓") {
		t.Errorf("marked row should carry the check glyph:\n%s", marked)
	}
	plain := strings.Join(m.renderPaneItem(m.panes[0].Items[1], 40, false, false, true), "\n")
	if strings.Contains(plain, "✓") {
		t.Errorf("unmarked row must not carry the glyph:\n%s", plain)
	}
}

func TestEscClearsMarksBeforeNavigating(t *testing.T) {
	m := bulkModel()
	m.path = []string{"post"} // something to navigate back from
	m.marked = []bulkMark{{ID: "p1", Type: "post", Draft: true}}

	// First esc clears marks, path untouched.
	next, _ := m.handleKey(tea.KeyMsg{Type: tea.KeyEsc})
	nm := next.(model)
	if len(nm.marked) != 0 {
		t.Errorf("first esc should clear marks, got %v", nm.marked)
	}
	if len(nm.path) != 1 {
		t.Errorf("first esc must not navigate, path = %v", nm.path)
	}
}

// Bulk unpublish takes two presses, like delete: the first U with marks only
// arms (no request, marks kept), the second U posts one unpublish per marked
// doc, and esc between them disarms with nothing sent.
func TestBulkUnpublishNeedsSecondU(t *testing.T) {
	var unpublished []string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodGet {
			_, _ = w.Write([]byte(`{"result":{"documents":[],"count":0}}`))
			return
		}
		body, _ := io.ReadAll(r.Body)
		var req struct {
			Mutations []map[string]map[string]string `json:"mutations"`
		}
		_ = json.Unmarshal(body, &req)
		unpublished = append(unpublished, req.Mutations[0]["unpublish"]["id"])
		_, _ = w.Write([]byte(`{}`))
	}))
	defer srv.Close()

	marked := func() model {
		m := bulkModel()
		m.ds = listModel(t, srv.URL, "post").ds
		for _, row := range []int{0, 2} { // drafts.p1, p3
			m.panes[0].Cursor = row
			m.toggleMark()
		}
		return m
	}

	m := press(t, marked(), "U")
	if len(unpublished) != 0 {
		t.Fatalf("one U must send nothing, sent %v", unpublished)
	}
	if len(m.marked) != 2 || !m.bulkUnpublishArmed {
		t.Fatalf("one U must arm and keep the marks: armed=%v marked=%v", m.bulkUnpublishArmed, m.marked)
	}
	if !strings.Contains(m.status, "press U again") {
		t.Errorf("status should prompt for the second U, got %q", m.status)
	}

	m = press(t, m, "U")
	if strings.Join(unpublished, ",") != "p1,p3" {
		t.Errorf("second U should unpublish p1 then p3, got %v", unpublished)
	}
	if m.bulkUnpublishArmed || m.marked != nil {
		t.Errorf("after the action: armed=%v marked=%v, want disarmed and cleared", m.bulkUnpublishArmed, m.marked)
	}

	unpublished = nil
	m = press(t, press(t, marked(), "U"), "esc")
	if len(unpublished) != 0 || m.bulkUnpublishArmed {
		t.Errorf("U then esc must send nothing and disarm: sent=%v armed=%v", unpublished, m.bulkUnpublishArmed)
	}
	if len(m.marked) != 2 {
		t.Errorf("the disarming esc must not also clear the marks, got %v", m.marked)
	}
}
