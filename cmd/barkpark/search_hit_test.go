package main

import (
	"cmp"
	"net/http"
	"strings"
	"testing"
)

// A document that is open but in no open list: a search hit, or a row that has
// left its list. Nothing in it is unsaved. A refresh must keep it open, and the
// next words must never land in the document that happens to lie under it. The
// tests press real keys and judge what the server was sent (unsaved_test.go has
// the server).

// openHit opens post A from a search. The post list holds only B. over is what
// the desk shows before the search: "" for the root column, "post" for the post
// list, or "site" for the single document Site.
func openHit(t *testing.T, id, over string) *deskRun {
	t.Helper()
	d := newDesk(t)
	d.m.ds.Perspective = "drafts" // what bp reads by default
	a := deskDoc("post", id, "A", `,"body":"a body"`)
	d.srv.docs[id] = a
	d.srv.hits = []string{a}
	d.srv.rows["post"] = d.srv.rows["post"][1:]
	d.m.path = map[string][]string{"": nil, "post": {"post"}, "site": {"settings"}}[over]
	d.m.rebuildPanes()
	d.m.focus = focusState{Target: FocusPane, PaneIndex: len(d.m.panes) - 1}
	if over == "site" {
		d.press("enter")
		d.wantOpen("drafts.site")
		d.press("esc")
	}
	d.press("/", "a", "enter", "enter")
	d.wantOpen(id)
	return d
}

// wantTypingIn adds "!" to the title and saves. The server must hear of that
// one document only.
func (d *deskRun) wantTypingIn(id, title string) {
	d.t.Helper()
	before := len(d.patches())
	d.press("enter", "!", "enter", "ctrl+s")
	ps := d.patches()[before:]
	if len(ps) == 1 && ps[0]["id"] == id {
		if set, ok := ps[0]["set"].(map[string]any); ok && set["title"] == title {
			return
		}
	}
	d.t.Fatalf("server got %v, want the title %q on %s (open: %q)", ps, title, id, d.openID())
}

// wantNoTyping presses the same keys and wants the server to hear nothing.
func (d *deskRun) wantNoTyping() {
	d.t.Helper()
	before := len(d.patches())
	d.press("enter", "!", "enter", "ctrl+s")
	if ps := d.patches()[before:]; len(ps) != 0 {
		d.t.Fatalf("server got %v, want nothing", ps)
	}
}

func TestSearchHitStaysOpenOnRefresh(t *testing.T) {
	d := openHit(t, "drafts.a", "")
	d.srv.docs["drafts.a"] = deskDoc("post", "drafts.a", "A from Ann")
	d.refresh()
	d.wantOpen("drafts.a")
	if got := d.m.getFieldValue("title"); got != "A from Ann" {
		t.Errorf("title = %q, want what Ann saved", got)
	}
	d.wantTypingIn("drafts.a", "A from Ann!")

	// Somebody else publishes it: the draft is gone, the document is not.
	d = openHit(t, "drafts.a", "")
	delete(d.srv.docs, "drafts.a")
	d.srv.docs["a"] = deskDoc("post", "a", "A")
	d.refresh()
	d.wantOpen("a")
	d.wantTypingIn("a", "A!")
}

// Not only search hits: a row can leave the list it was opened from.
func TestListedDocumentStaysOpenOutsideItsList(t *testing.T) {
	d := newDesk(t)
	d.m.ds.Perspective = "drafts"
	d.srv.docs["drafts.a"] = d.srv.rows["post"][0]
	d.press("enter")
	d.srv.rows["post"] = d.srv.rows["post"][1:]
	d.refresh()
	d.wantOpen("drafts.a")
	d.wantTypingIn("drafts.a", "A!")
}

func TestSearchHitStaysOpenAfterOwnSave(t *testing.T) {
	t.Run("a draft", func(t *testing.T) {
		d := openHit(t, "drafts.a", "")
		d.srv.onPatch = func(s *deskServer, _ string) {
			s.docs["drafts.a"] = deskDoc("post", "drafts.a", "A!")
		}
		d.wantTypingIn("drafts.a", "A!")
		d.refresh()
		d.wantOpen("drafts.a")
		d.wantTypingIn("drafts.a", "A!!")
	})
	// The save gives it a draft. The editor follows it there, so ctrl+p works.
	t.Run("a published document", func(t *testing.T) {
		d := openHit(t, "a", "")
		d.srv.onPatch = func(s *deskServer, _ string) {
			s.docs["drafts.a"] = deskDoc("post", "drafts.a", "A!")
		}
		d.wantTypingIn("a", "A!")
		d.refresh()
		d.wantOpen("drafts.a")
		d.press("ctrl+p")
		if n := d.wrote("publish"); n != 1 {
			t.Fatalf("%d documents published, want A (status %q)", n, d.m.status)
		}
		delete(d.srv.docs, "drafts.a")
		d.srv.docs["a"] = deskDoc("post", "a", "A!")
		d.refresh()
		d.wantOpen("a")
	})
}

func TestSearchHitIsNotSwappedForSingleDocument(t *testing.T) {
	d := openHit(t, "drafts.a", "site").refresh()
	d.wantTypingIn("drafts.a", "A!")
	d.wantOpen("drafts.a")
}

// A read that did not land says nothing about the document.
func TestSearchHitKeptWhenReadFails(t *testing.T) {
	for name, fail := range map[string]func(*deskServer){
		"refused":        func(s *deskServer) { s.docStatus = http.StatusForbidden },
		"broken":         func(s *deskServer) { s.docStatus = http.StatusInternalServerError },
		"not a document": func(s *deskServer) { s.docs["drafts.a"] = `{}` },
	} {
		for _, over := range []string{"", "site"} {
			t.Run(name+" over "+cmp.Or(over, "root"), func(t *testing.T) {
				d := openHit(t, "drafts.a", over)
				fail(d.srv)
				d.refresh()
				d.wantTypingIn("drafts.a", "A!")
				d.wantOpen("drafts.a")
			})
		}
	}
}

// Under raw both rows can exist, and the open one is the one to read.
func TestRawSearchHitKeepsItsRow(t *testing.T) {
	for name, published := range map[string]bool{"only a draft": false, "both rows": true} {
		t.Run(name, func(t *testing.T) {
			d := openHit(t, "drafts.a", "")
			d.m.ds.Perspective = "raw"
			if published {
				d.srv.docs["a"] = deskDoc("post", "a", "A published")
			}
			d.refresh()
			d.wantOpen("drafts.a")
			d.wantTypingIn("drafts.a", "A!")
		})
	}
}

// The server answers 404 for a deleted document, for one you may no longer read
// and for one that is unpublished, so the message claims none of them.
func TestGoneSearchHitSaysSo(t *testing.T) {
	wantSaid := func(d *deskRun) {
		d.t.Helper()
		if !strings.Contains(d.m.status, "no longer here") || d.m.statusErr {
			d.t.Fatalf("status = %q (error %v), want a notice that the document is no longer here", d.m.status, d.m.statusErr)
		}
	}
	t.Run("deleted", func(t *testing.T) {
		d := openHit(t, "drafts.a", "")
		delete(d.srv.docs, "drafts.a")
		d.refresh()
		d.wantOpen("")
		wantSaid(d)
	})
	t.Run("unpublished while bp reads published", func(t *testing.T) {
		d := openHit(t, "a", "")
		d.m.ds.Perspective = "published"
		d.srv.docs["drafts.a"] = deskDoc("post", "drafts.a", "A")
		delete(d.srv.docs, "a")
		d.refresh()
		d.wantOpen("")
		wantSaid(d)
	})
	// Site lies under it. The hand that was typing in A must not go on in Site.
	t.Run("over a single document", func(t *testing.T) {
		d := openHit(t, "drafts.a", "site")
		delete(d.srv.docs, "drafts.a")
		d.refresh()
		said := *d
		d.wantNoTyping()
		wantSaid(&said)
	})
}

func TestSearchHitHistorySurvivesRefresh(t *testing.T) {
	d := openHit(t, "drafts.a", "").press("H")
	if !d.m.historyOpen {
		t.Fatalf("setup: want the history, status %q", d.m.status)
	}
	d.refresh().press("enter")
	if !d.m.diffOpen {
		t.Fatalf("enter must compare the revision, status %q", d.m.status)
	}
	d.press("esc", "esc")
	d.wantTypingIn("drafts.a", "A!")
}

func TestGoneSearchHitClosesItsWindows(t *testing.T) {
	for name, keys := range map[string][]string{
		"history": {"H"},
		"compare": {"H", "enter"},
		"restore": {"H", "R"},
	} {
		t.Run(name, func(t *testing.T) {
			d := openHit(t, "drafts.a", "site").press(keys...)
			if !d.m.historyOpen {
				t.Fatalf("setup: want the history, status %q", d.m.status)
			}
			delete(d.srv.docs, "drafts.a")
			d.refresh()
			if d.m.historyOpen || d.m.diffOpen || d.m.historyRestoreArmed {
				t.Fatalf("history %v, compare %v, restore %v are still up for a document that is gone",
					d.m.historyOpen, d.m.diffOpen, d.m.historyRestoreArmed)
			}
			d.wantNoTyping()
		})
	}
}

func TestDiscardOfSearchHitStaysOnIt(t *testing.T) {
	d := openHit(t, "drafts.a", "site")
	d.srv.docs["a"] = deskDoc("post", "a", "A published")
	d.press("R")
	delete(d.srv.docs, "drafts.a")
	d.press("R")
	if n := d.wrote("discardDraft"); n != 1 {
		t.Fatalf("%d drafts discarded, want A's (status %q)", n, d.m.status)
	}
	if !strings.Contains(d.m.status, "showing published") {
		t.Errorf("status = %q, want it to say what is shown", d.m.status)
	}
	d.wantTypingIn("a", "A published!")
	d.wantOpen("a")
}

// The draft and the unsaved words are discarded, and then the published version
// cannot be read. The dropped words must not stand there as if they were saved.
func TestDiscardOfSearchHitShowsNoDroppedWords(t *testing.T) {
	d := openHit(t, "drafts.a", "site")
	d.srv.docs["a"] = deskDoc("post", "a", "A published")
	d.press("enter", "!", "enter", "R").wait()
	d.srv.docStatus = http.StatusInternalServerError
	d.press("R")
	if n := d.wrote("discardDraft"); n != 1 {
		t.Fatalf("%d drafts discarded, want A's (status %q)", n, d.m.status)
	}
	if strings.Contains(d.m.status, "showing published") {
		t.Errorf("status = %q, but the published version was not read", d.m.status)
	}
	d.wantOpen("drafts.a")
	if got := d.m.getFieldValue("title"); got != "A" {
		t.Errorf("title = %q, want the stored one", got)
	}
	d.wantNothingToSave()
}

// The copy is in no open list, so A stays open, and the status line says so.
func TestCopyOfSearchHitStaysOnIt(t *testing.T) {
	d := openHit(t, "drafts.a", "site")
	d.srv.nextID = "drafts.c"
	d.press("y")
	if n := d.wrote("create"); n != 1 {
		t.Fatalf("%d documents created, want the copy (status %q)", n, d.m.status)
	}
	status := d.m.status
	d.wantTypingIn("drafts.a", "A!")
	d.wantOpen("drafts.a")
	if !strings.Contains(status, "duplicated as drafts.c") || !strings.Contains(status, "not opened") {
		t.Errorf("status = %q, want it to say that the copy is not the open document", status)
	}
}

// A question about B waits for its second press while A goes. The notice about A
// must not take its place: the second press would then answer a question nobody
// can see.
func TestGoneSearchHitLeavesAnotherQuestionUp(t *testing.T) {
	for key, verb := range map[string]string{"D": "delete", "R": "discardDraft", "U": "unpublish"} {
		t.Run(key, func(t *testing.T) {
			d := openHit(t, "drafts.a", "post")
			d.srv.docs["b"] = deskDoc("post", "b", "B published")
			d.press("esc")
			if key == "U" {
				d.press("space")
			}
			d.press(key)
			question := d.m.status
			if !strings.Contains(question, "press "+key+" again") {
				t.Fatalf("setup: want a question, got %q", question)
			}
			delete(d.srv.docs, "drafts.a")
			d.refresh()
			d.wantOpen("")
			if d.m.status != question {
				t.Fatalf("status = %q while %s waits for an answer to %q", d.m.status, key, question)
			}
			d.press(key)
			if n := d.wrote(verb); n != 1 {
				t.Fatalf("the second %s sent %d writes, want 1", key, n)
			}
		})
	}
}

// A question about A itself goes with A.
func TestGoneSearchHitTakesItsQuestionBack(t *testing.T) {
	for key, verb := range map[string]string{"D": "delete", "R": "discardDraft"} {
		t.Run(key, func(t *testing.T) {
			d := openHit(t, "drafts.a", "post")
			d.srv.docs["a"] = deskDoc("post", "a", "A published")
			d.srv.docs["b"] = deskDoc("post", "b", "B published")
			d.press(key)
			if !strings.Contains(d.m.status, "press "+key+" again") {
				t.Fatalf("setup: want a question, got %q", d.m.status)
			}
			delete(d.srv.docs, "drafts.a")
			delete(d.srv.docs, "a")
			d.refresh().press(key)
			if n := d.wrote(verb); n != 0 {
				t.Fatalf("%s sent %d writes for a document that is gone", key, n)
			}
		})
	}
}
