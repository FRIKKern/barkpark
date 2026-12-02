package cli

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// docValidateServer answers the validate route with status and body, and
// keeps the last query string.
func docValidateServer(t *testing.T, status int, body string, query *string) manifest.Context {
	t.Helper()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/w/ws/p/proj/v1/data/validate/production" {
			w.WriteHeader(http.StatusNotFound)
			return
		}
		*query = r.URL.RawQuery
		w.WriteHeader(status)
		_, _ = w.Write([]byte(body))
	}))
	t.Cleanup(srv.Close)
	return manifest.Context{Server: srv.URL, Workspace: "ws", Project: "proj", Dataset: "production"}
}

const (
	dvMissing = `{"_id":"drafts.p1","_type":"post","errors":[{"path":"/slug","code":"required","message":"Required"}],"warnings":[],"cut":0}`
	dvWarn    = `{"_id":"p2","_type":"post","errors":[],"warnings":[{"path":"/summary","code":"required","message":"Required"}],"cut":0}`
	dvCut     = `{"_id":"p3","_type":"post","errors":[{"path":"/a","code":"required","message":"Required"}],"warnings":[],"cut":7}`
	dvSummary = `{"_barkpark_validate":"summary","checked":9,"failing":3,"errors":2,"warnings":1,"stopped":false,"complete":true}`
)

// A missing required field is listed with its path and rule, --type reaches
// the server, a cut is counted, and an error exits 1.
func TestDocValidateListsErrorsAndExitsOne(t *testing.T) {
	var q string
	ctx := docValidateServer(t, 200, strings.Join([]string{dvMissing, dvWarn, dvCut, dvSummary}, "\n"), &q)

	code, stdout, stderr := runDocVerb(runDocValidate, ctx, globals{}, "--type", "post")
	if code != exitDocValidate {
		t.Fatalf("exit = %d, want %d; stdout=%s stderr=%s", code, exitDocValidate, stdout, stderr)
	}
	for _, want := range []string{"post drafts.p1", "error    /slug  Required (required)", "warning  /summary", "… and 7 more findings", "9 checked, 3 failing: 2 errors, 1 warnings"} {
		if !strings.Contains(stdout, want) {
			t.Errorf("output is missing %q:\n%s", want, stdout)
		}
	}
	if q != "type=post" {
		t.Errorf("query = %q, want type=post", q)
	}

	code, stdout, _ = runDocVerb(runDocValidate, ctx, globals{output: "json"}, "--type", "post,author", "--perspective", "published")
	if code != exitDocValidate || (!strings.Contains(stdout, `"cut": 7`) && !strings.Contains(stdout, `"cut":7`)) {
		t.Errorf("json: exit = %d, stdout=%s", code, stdout)
	}
	if q != "perspective=published&type=post%2Cauthor" {
		t.Errorf("query = %q", q)
	}
}

// --level error hides a warning-only document, and with no error the exit
// is 0. Without it the warning shows and still exits 0.
func TestDocValidateLevelErrorHidesWarningOnlyDocuments(t *testing.T) {
	var q string
	ctx := docValidateServer(t, 200, dvWarn+"\n"+dvSummary+"\n", &q)

	code, stdout, _ := runDocVerb(runDocValidate, ctx, globals{}, "--level", "error")
	if code != exitOK || strings.Contains(stdout, "p2") || !strings.Contains(stdout, "9 checked, 0 failing") {
		t.Errorf("--level error: exit = %d, stdout=%s", code, stdout)
	}
	code, stdout, _ = runDocVerb(runDocValidate, ctx, globals{})
	if code != exitOK || !strings.Contains(stdout, "post p2") {
		t.Errorf("no level: exit = %d, stdout=%s", code, stdout)
	}
}

// No summary, or one saying the server failed, is never a clean exit 0; a
// refusal keeps its own exit code, never 1.
func TestDocValidateIncompleteAndRefused(t *testing.T) {
	var q string
	for _, body := range []string{"", `{"_barkpark_validate":"summary","checked":3,"complete":false}`} {
		ctx := docValidateServer(t, 200, body, &q)
		if code, _, _ := runDocVerb(runDocValidate, ctx, globals{}); code != exitServer {
			t.Errorf("body %q: exit = %d, want %d", body, code, exitServer)
		}
	}
	ctx := docValidateServer(t, 400, `{"error":{"code":"invalid_filter","message":"too many types"}}`, &q)
	for _, args := range [][]string{{"--type", "x"}, {"--level", "info"}} {
		if code, _, _ := runDocVerb(runDocValidate, ctx, globals{}, args...); code == exitOK || code == exitDocValidate {
			t.Errorf("%v: exit = %d, want neither 0 nor 1", args, code)
		}
	}
}
