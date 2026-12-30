package main

import (
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/FRIKKern/barkpark/internal/apiclient"
)

func TestDeskSaveReceipt(t *testing.T) {
	const receipt = `{"transactionId":"t","results":[{"id":"drafts.a","operation":"update"}]}`
	const withDocument = `{"transactionId":"t","results":[{"id":"drafts.a","operation":"update","document":{"title":"A!","Title":"B"}}]}`
	for _, tc := range []struct {
		name, body string
	}{
		{"html", "<html>sign in</html>"},
		{"empty", ""},
		{"truncated", receipt[:len(receipt)-1]},
		{"trailing", receipt + "{}"},
		{"unrelated", `{"ok":true}`},
		{"no result", `{"transactionId":"t","results":[]}`},
		{"wrong document", strings.Replace(receipt, "drafts.a", "drafts.b", 1)},
		{"wrong operation", strings.Replace(receipt, "update", "delete", 1)},
		{"preview", `{"dryRun":true,` + receipt[1:]},
		{"duplicate flag", `{"dryRun":true,"dryRun":false,` + receipt[1:]},
		{"duplicate id", strings.Replace(receipt, `"id":`, `"id":"drafts.a","id":`, 1)},
		{"mixed case flag", `{"dryRun":true,"DryRun":false,` + receipt[1:]},
		{"mixed case operation", strings.Replace(receipt, `"operation":`, `"Operation":"delete","operation":`, 1)},
		{"document fields", withDocument},
		{"saved", receipt},
	} {
		for _, focus := range []string{"list", "editor"} {
			t.Run(focus+"/"+tc.name, func(t *testing.T) {
				t.Setenv("HOME", t.TempDir())
				t.Setenv("XDG_CONFIG_HOME", t.TempDir())
				d := newDesk(t).editA()
				if focus == "list" {
					d.press("esc")
					if d.m.focus.Target != FocusPane {
						t.Fatal("expected focus on the list")
					}
				}
				var posts atomic.Int64
				s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
					if r.Method == http.MethodPost {
						posts.Add(1)
					}
					_, _ = io.WriteString(w, tc.body)
				}))
				defer s.Close()
				d.m.ds = apiclient.New(apiclient.Config{BaseURL: s.URL, Token: "synthetic"})
				d.press("ctrl+s")
				m := d.m
				if posts.Load() != 1 || m.getFieldValue("title") != "A!" {
					t.Fatalf("posts=%d title=%q", posts.Load(), m.getFieldValue("title"))
				}
				if tc.body == receipt || tc.body == withDocument {
					if m.dirty || m.statusErr || m.status != "saved" {
						t.Fatalf("confirmed save: dirty=%v status=%q", m.dirty, m.status)
					}
					return
				}
				if !m.dirty || m.dirtyValues["title"] != "A!" || m.editOwner != m.openDocKey() ||
					!m.statusErr || !strings.Contains(m.status, "not confirmed") {
					t.Fatalf("unconfirmed save: dirty=%v edits=%v status=%q", m.dirty, m.dirtyValues, m.status)
				}
			})
		}
	}
}
