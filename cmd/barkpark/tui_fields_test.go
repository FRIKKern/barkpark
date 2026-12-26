package main

import (
	"encoding/json"
	"io"
	"math"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/FRIKKern/barkpark/internal/apiclient"
)

// numberFieldAccepts mirrors the finite-number guard in commitFieldEdit's
// FieldNumber branch: a value is accepted only if it parses as a float AND is
// finite (ParseFloat returns +Inf/NaN with a nil error for "inf"/"nan"/"1e999",
// which json.Marshal later rejects — so the guard must reject them at input).
func numberFieldAccepts(t string) bool {
	f, err := strconv.ParseFloat(t, 64)
	return err == nil && !math.IsInf(f, 0) && !math.IsNaN(f)
}

func TestNumberFieldFiniteGuard(t *testing.T) {
	cases := []struct {
		in   string
		want bool
	}{
		{"inf", false},
		{"nan", false},
		{"1e999", false},
		{"Inf", false},
		{"NaN", false},
		{"42", true},
		{"3.14", true},
		{"-1", true},
	}
	for _, c := range cases {
		if got := numberFieldAccepts(c.in); got != c.want {
			t.Errorf("numberFieldAccepts(%q) = %v, want %v", c.in, got, c.want)
		}
	}
}

// An author renamed in Studio keeps its old title (the title column is derived
// from the name only while blank). The desk must show and save the stored
// name, never the title, and an edit to the name must leave the title alone.
func TestNameFieldReadsAndSavesTheStoredName(t *testing.T) {
	var captured []byte
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodGet {
			_, _ = w.Write([]byte(`{"result":{"documents":[],"count":0}}`))
			return
		}
		captured, _ = io.ReadAll(r.Body)
		_, _ = w.Write([]byte(`{}`))
	}))
	defer srv.Close()

	m := model{
		selectedDoc: &Doc{ID: "drafts.a1", Title: "Old", Values: map[string]string{"name": "New"}},
		editorSchema: &apiclient.Schema{Name: "author", Fields: []Field{
			{Name: "name", Title: "Name", Type: FieldString},
		}},
		ds: apiclient.New(apiclient.Config{BaseURL: srv.URL, Token: "t"}),
	}
	if got := m.getFieldValue("name"); got != "New" {
		t.Fatalf("Name shows %q, want the stored name \"New\"", got)
	}

	m.dirty = true
	m.editOwner = m.openDocKey()
	m.dirtyValues = map[string]string{"name": "Newer"}
	m.applyDirtyToDoc()
	if m.selectedDoc.Title != "Old" {
		t.Errorf("editing name changed Doc.Title to %q, want it left \"Old\"", m.selectedDoc.Title)
	}
	m.saveDocument()

	var body struct {
		Mutations []struct {
			Patch struct {
				Set map[string]json.RawMessage `json:"set"`
			} `json:"patch"`
		} `json:"mutations"`
	}
	if err := json.Unmarshal(captured, &body); err != nil || len(body.Mutations) != 1 {
		t.Fatalf("bad captured body: %v %s", err, captured)
	}
	set := body.Mutations[0].Patch.Set
	if string(set["name"]) != `"Newer"` {
		t.Errorf("save body name = %s, want \"Newer\"", set["name"])
	}
	if _, ok := set["title"]; ok {
		t.Errorf("save body must not set title, got %s", set["title"])
	}
	if got := m.getFieldValue("name"); got != "Newer" {
		t.Errorf("after save Name shows %q, want \"Newer\"", got)
	}
}

// A name field with no stored value is an empty box, not the title; a schema
// with no name field still reads the title for "name".
func TestNameFieldFallsBackToTitleOnlyWithoutANameField(t *testing.T) {
	doc := &Doc{ID: "a1", Title: "Old", Values: map[string]string{}}
	withName := model{selectedDoc: doc, editorSchema: &apiclient.Schema{Name: "author", Fields: []Field{{Name: "name", Type: FieldString}}}}
	if got := withName.getFieldValue("name"); got != "" {
		t.Errorf("unset name shows %q, want an empty box", got)
	}
	withoutName := model{selectedDoc: doc, editorSchema: &apiclient.Schema{Name: "post", Fields: []Field{{Name: "title", Type: FieldString}}}}
	if got := withoutName.getFieldValue("name"); got != "Old" {
		t.Errorf("schema without name reads %q for name, want the title", got)
	}
}

// A single-line field holds a value of any length, with or without typing.
// Number, datetime and color have format checks and are not covered here.
func TestSingleLineFieldHoldsAnyLength(t *testing.T) {
	long := strings.Repeat("0123456789", 60)
	url := "https://img.test/" + long
	cases := []struct {
		name  string
		typ   apiclient.FieldType
		value string // in Doc.Values
		extra string // in Doc.Extra
		read  string // what getFieldValue gives before and after an untouched edit
		wire  string // the JSON saved after typing "z"
	}{
		{"string", FieldString, long, "", long, `"` + long + `z"`},
		{"slug", FieldSlug, long, "", long, `"` + long + `z"`},
		{"object slug", FieldSlug, "", `{"_type":"slug","current":"` + long + `"}`, long, `{"_type":"slug","current":"` + long + `z"}`},
		{"image", FieldImage, url, "", url, `"` + url + `z"`},
		{"image with asset", FieldImage, `{"url":"` + url + `","assetId":"a1"}`, "", `{"url":"` + url + `","assetId":"a1"}`, `"` + url + `z"`},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			var captured []byte
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.Method == http.MethodGet {
					_, _ = w.Write([]byte(`{"result":{"documents":[],"count":0}}`))
					return
				}
				captured, _ = io.ReadAll(r.Body)
				_, _ = w.Write([]byte(`{}`))
			}))
			defer srv.Close()

			open := func() model {
				values := map[string]string{}
				if c.value != "" {
					values["f"] = c.value
				}
				m := typedModel([]Field{{Name: "f", Title: "F", Type: c.typ}}, values)
				if c.extra != "" {
					m.selectedDoc.Extra = map[string]json.RawMessage{"f": json.RawMessage(c.extra)}
				}
				m.ds = apiclient.New(apiclient.Config{BaseURL: srv.URL, Token: "t"})
				m.startFieldEdit()
				return m
			}
			press := func(m model, msg tea.KeyMsg) model {
				next, _ := m.handleKey(msg)
				return next.(model)
			}

			m := press(open(), tea.KeyMsg{Type: tea.KeyEnter})
			if got := m.getFieldValue("f"); got != c.read {
				t.Errorf("without typing: %d bytes, want %d", len(got), len(c.read))
			}

			m = press(open(), tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune("z")})
			m = press(m, tea.KeyMsg{Type: tea.KeyEnter})
			m.saveDocument()
			var body struct {
				Mutations []struct {
					Patch struct {
						Set map[string]json.RawMessage `json:"set"`
					} `json:"patch"`
				} `json:"mutations"`
			}
			if err := json.Unmarshal(captured, &body); err != nil || len(body.Mutations) != 1 {
				t.Fatalf("bad captured body: %v %s", err, captured)
			}
			if got := string(body.Mutations[0].Patch.Set["f"]); got != c.wire {
				t.Errorf("saved %d bytes, want %d", len(got), len(c.wire))
			}
		})
	}
}
