package main

import (
	"strings"
	"testing"

	"github.com/FRIKKern/barkpark/internal/apiclient"
)

// The desk generates a slug from the field its options.source names; the TUI
// used the document title always, so an author's slug came from the wrong text.
func TestSlugGeneratesFromItsSource(t *testing.T) {
	m := model{
		selectedDoc: &Doc{ID: "drafts.ola", Title: "Untitled author", Values: map[string]string{"name": "Ola Nordmann"}},
		editorSchema: &apiclient.Schema{Name: "author", Fields: []Field{
			{Name: "name", Title: "Name", Type: FieldString},
			{Name: "slug", Title: "Slug", Type: FieldSlug, SlugSource: "name"},
		}},
		focus:      focusState{Target: FocusEditor},
		showEditor: true,
		width:      100,
		height:     40,
	}
	slug := m.editorSchema.Fields[1]

	ghost := strings.Join(m.renderField(slug, 80, false, false), "\n")
	if !strings.Contains(ghost, "ola-nordmann") {
		t.Errorf("slug ghost = %q, want ola-nordmann from name", ghost)
	}

	m.fieldCursor = 1
	m.startFieldEdit()
	if got := m.textInput.Value(); got != "ola-nordmann" {
		t.Errorf("Generate pre-filled %q, want ola-nordmann from name", got)
	}

	// No source: the title, as before.
	slug.SlugSource = ""
	if got := m.generatedSlug(slug); got != "untitled-author" {
		t.Errorf("generatedSlug without source = %q, want untitled-author", got)
	}
}
