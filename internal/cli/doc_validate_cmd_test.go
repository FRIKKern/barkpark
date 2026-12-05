package cli

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// validateFake answers GET /v1/data/validate/production with body and keeps
// the query it was asked.
func validateFake(t *testing.T, body string) (manifest.Context, *string) {
	t.Helper()
	var query string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/w/ws/p/proj/v1/data/validate/production" {
			w.WriteHeader(http.StatusNotFound)
			_, _ = w.Write([]byte(`{"error":{"code":"not_found","message":"not found"}}`))
			return
		}
		query = r.URL.RawQuery
		w.Header().Set("Content-Type", "application/x-ndjson")
		_, _ = w.Write([]byte(body))
	}))
	t.Cleanup(srv.Close)
	return manifest.Context{Server: srv.URL, Workspace: "ws", Project: "proj", Dataset: "production"}, &query
}

const validateMissing = `{"_id":"drafts.p1","_type":"post","errors":[{"path":"/body","code":"required","message":"is required"}],"warnings":[],"cut":0}
{"_id":"drafts.p2","_type":"post","errors":[],"warnings":[{"path":"/body","code":"too_long","message":"is too long"}],"cut":0}
{"_barkpark_validate":"summary","checked":3,"failing":2,"errors":1,"warnings":1,"stopped":false}
`

// A missing required field is printed under its document and exits 1; the
// --type list reaches the server.
func TestDocValidateListsErrorsAndExitsOne(t *testing.T) {
	ctx, query := validateFake(t, validateMissing)
	code, stdout, stderr := runDocVerb(runDocValidate, ctx, globals{}, "--type", "post")
	if code != exitDocValidate {
		t.Fatalf("exit = %d, want %d; stdout=%s stderr=%s", code, exitDocValidate, stdout, stderr)
	}
	if *query != "type=post" {
		t.Errorf("query = %q, want type=post", *query)
	}
	for _, want := range []string{"post drafts.p1", "error    /body  required  is required", "warning  /body  too_long", "checked 3 documents"} {
		if !strings.Contains(stdout, want) {
			t.Errorf("stdout is missing %q:\n%s", want, stdout)
		}
	}
}

// --level error hides warnings and the documents that only have warnings.
func TestDocValidateLevelErrorHidesWarningOnlyDocuments(t *testing.T) {
	ctx, _ := validateFake(t, validateMissing)
	code, stdout, _ := runDocVerb(runDocValidate, ctx, globals{output: "json"}, "--level", "error")
	if code != exitDocValidate {
		t.Fatalf("exit = %d, want %d", code, exitDocValidate)
	}
	var got struct {
		Documents []docValidateDoc `json:"documents"`
	}
	if err := json.Unmarshal([]byte(stdout), &got); err != nil {
		t.Fatalf("-o json did not parse: %v\n%s", err, stdout)
	}
	if len(got.Documents) != 1 || got.Documents[0].ID != "drafts.p1" || len(got.Documents[0].Warnings) != 0 {
		t.Fatalf("documents = %+v, want only drafts.p1 with no warnings", got.Documents)
	}
}

// No error anywhere exits 0, even with warnings; a cut count is printed.
func TestDocValidateWithoutErrorsExitsZero(t *testing.T) {
	ctx, _ := validateFake(t, `{"_id":"w1","_type":"wide","errors":[],"warnings":[{"path":"/a","code":"too_long","message":"m"}],"cut":7}
{"_barkpark_validate":"summary","checked":1,"failing":1,"errors":0,"warnings":8,"stopped":true}
`)
	code, stdout, stderr := runDocVerb(runDocValidate, ctx, globals{})
	if code != exitOK {
		t.Fatalf("exit = %d, want 0; stdout=%s stderr=%s", code, stdout, stderr)
	}
	for _, want := range []string{"(7 more not shown)", "stopped after 1 documents"} {
		if !strings.Contains(stdout, want) {
			t.Errorf("stdout is missing %q:\n%s", want, stdout)
		}
	}
}

// An answer with no summary, or one that says it broke off, never reads as
// a clean dataset.
func TestDocValidateIncompleteAnswerFails(t *testing.T) {
	for _, body := range []string{
		`{"_id":"p1","_type":"post","errors":[],"warnings":[],"cut":0}` + "\n",
		`{"_barkpark_validate":"summary","incomplete":true}` + "\n",
	} {
		ctx, _ := validateFake(t, body)
		if code, stdout, _ := runDocVerb(runDocValidate, ctx, globals{}); code == exitOK || code == exitDocValidate {
			t.Errorf("exit = %d for %q, want a server error; stdout=%s", code, body, stdout)
		}
	}
}

func TestDocValidateRefusesABadLevel(t *testing.T) {
	ctx, _ := validateFake(t, validateMissing)
	if code, _, _ := runDocVerb(runDocValidate, ctx, globals{}, "--level", "info"); code != exitUsage {
		t.Fatalf("exit = %d, want %d", code, exitUsage)
	}
}
