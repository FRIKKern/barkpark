package cli

import (
	"strings"
	"testing"
)

// The older file is checked against what the target stores: a schema the
// target does not hold has nothing to lose, and a target that sends only the
// served form gets the check `bp schema push` makes.
func TestSchemaCopyCutFields(t *testing.T) {
	stored := map[string]any{"name": "page", "fields": []any{
		map[string]any{"name": "sections", "type": "array", "of": []any{map[string]any{"type": "object", "name": "hero", "fields": []any{}}}},
		map[string]any{"name": "tags", "type": "array", "of": []any{map[string]any{"type": "string"}}},
		map[string]any{"name": "owner", "type": "reference", "to": []any{map[string]any{"type": "person"}}},
	}}
	cut := map[string]any{"name": "page", "fields": schemaServedMembers(stored["fields"].([]any))}
	if got := strings.Join(schemaCopyCutFields(cut, stored, true), ","); got != "sections.of" {
		t.Errorf("cut fields = %q, want sections.of alone: tags and owner have nothing beyond type, to and name", got)
	}
	if got := schemaCopyCutFields(stored, stored, true); len(got) != 0 {
		t.Errorf("whole members named %v", got)
	}
	served := map[string]any{"name": "page", "fields": []any{map[string]any{"name": "seo", "type": "object", "namedType": "seo", "fields": []any{}}}}
	if got := strings.Join(schemaCopyCutFields(served, stored, true), ","); got != "seo" {
		t.Errorf("namedType copy: cut fields = %q, want seo", got)
	}
	if got := strings.Join(schemaCopyCutFields(cut, cut, false), ","); got != "sections" {
		t.Errorf("served-form target: cut fields = %q, want sections", got)
	}
}
