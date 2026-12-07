package apiclient

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

// A slug's Generate reads the field options.source names, as the desk's
// slug_source_of does: options.source first, then a flat source, else title.
func TestLoadSchemasSlugSource(t *testing.T) {
	fixture := `{"schemas": [{"name": "author", "title": "Author", "fields": [
		{"name": "name", "type": "string", "title": "Name"},
		{"name": "slug", "type": "slug", "title": "Slug", "options": {"source": "name"}},
		{"name": "flat", "type": "slug", "title": "Flat", "source": "name"},
		{"name": "plain", "type": "slug", "title": "Plain"},
		{"name": "blank", "type": "slug", "title": "Blank", "options": {"source": ""}}
	]}]}`
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(fixture))
	}))
	defer srv.Close()

	got, err := New(Config{BaseURL: srv.URL, Token: "t"}).LoadSchemas()
	if err != nil || len(got) != 1 {
		t.Fatalf("LoadSchemas = %v, %v", got, err)
	}
	for field, want := range map[string]string{
		"slug":  "name",
		"flat":  "name",
		"plain": "title",
		"blank": "title",
	} {
		if src := fieldByName(t, got[0], field).SlugSource; src != want {
			t.Errorf("author.%s SlugSource = %q, want %q", field, src, want)
		}
	}
}
