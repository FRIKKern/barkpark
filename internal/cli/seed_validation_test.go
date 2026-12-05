package cli

import (
	"io"
	"net/http"
	"net/http/httptest"
	"regexp"
	"testing"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// A field's validation may be one rule map or a list of rule maps (the server
// takes both). bp seed decodes every schema in the dataset, so a list-form
// validation on ANY type must not fail the parse, and a pattern inside a list
// must still drive the generated value.
func TestSeedFetchSchemaAcceptsListFormValidation(t *testing.T) {
	const body = `{"schemas": [
	  {"name": "book", "fields": [
	    {"name": "isbn", "type": "string",
	     "validation": [{"required": true}, {"pattern": "^[a-z]+-[0-9]+$"}]}
	  ]},
	  {"name": "post", "fields": [
	    {"name": "title", "type": "string", "validation": {"required": true}},
	    {"name": "code", "type": "string",
	     "validation": [{"required": true}, {"pattern": "^[a-z]+-[0-9]+$", "level": "warning"}]}
	  ]}
	]}`
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(w, body)
	}))
	defer srv.Close()

	ctx := manifest.Context{Server: srv.URL, Dataset: "production"}
	s, err := seedFetchSchema(ctx, "production", "post")
	if err != nil {
		t.Fatalf("seedFetchSchema: %v", err)
	}
	if s.Name != "post" || len(s.Fields) != 2 {
		t.Fatalf("schema = %+v, want post with 2 fields", s)
	}

	code, ok := fakeValue(s.Fields[1], 1).(string)
	if !ok {
		t.Fatalf("code value is not a string")
	}
	if !regexp.MustCompile(`^[a-z]+-[0-9]+$`).MatchString(code) {
		t.Errorf("code = %q, does not match the list-form pattern", code)
	}
	if _, has := s.Fields[1].Validation["required"]; !has {
		t.Errorf("merged validation lost the first map's required rule: %v", s.Fields[1].Validation)
	}
}
