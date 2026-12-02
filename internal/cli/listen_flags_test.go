package cli

import (
	"bytes"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// Each `bp listen` flag builds the listen API's own parameter, and --since
// rides the first connect as Last-Event-ID. The server refuses, so the
// command returns at once with the request recorded.
func TestRunListenFlagsBuildTheRequest(t *testing.T) {
	cases := []struct {
		name       string
		args       []string
		wantQuery  url.Values
		wantResume string
	}{
		{"query", []string{"--query", `*[_type == "post"]`},
			url.Values{"query": {`*[_type == "post"]`}}, ""},
		{"query with params", []string{"--query=*[_type == $t]", "--params", `{"t": "post", "$n": [1, 2]}`},
			url.Values{"query": {`*[_type == $t]`}, "$t": {`"post"`}, "$n": {`[1,2]`}}, ""},
		{"ids", []string{"--ids", "a, drafts.b"}, url.Values{"ids": {"a,drafts.b"}}, ""},
		{"perspective", []string{"--perspective", "published"}, url.Values{"perspective": {"published"}}, ""},
		{"no result", []string{"--no-result"}, url.Values{"includeResult": {"false"}}, ""},
		{"since", []string{"--since", "41"}, url.Values{}, "41"},
		{"type list with flags", []string{"post", "--since=7", "--no-result"},
			url.Values{"types": {"post"}, "includeResult": {"false"}}, "7"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			var gotQuery url.Values
			var gotResume string
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				gotQuery = r.URL.Query()
				gotResume = r.Header.Get("Last-Event-ID")
				w.WriteHeader(http.StatusForbidden)
				_, _ = w.Write([]byte(`{"error":{"code":"forbidden","message":"stop"}}`))
			}))
			defer srv.Close()

			var stdout, stderr bytes.Buffer
			ctx := manifest.Context{Server: srv.URL, Dataset: "production"}
			if code := runListen(newWriter(&stdout, &stderr), globals{}, ctx, tc.args); code != exitAuth {
				t.Fatalf("runListen(%q) exit = %d, want %d; stderr=%s", tc.args, code, exitAuth, stderr.String())
			}
			if gotQuery.Encode() != tc.wantQuery.Encode() {
				t.Errorf("query = %q, want %q", gotQuery.Encode(), tc.wantQuery.Encode())
			}
			if gotResume != tc.wantResume {
				t.Errorf("Last-Event-ID = %q, want %q", gotResume, tc.wantResume)
			}
		})
	}
}

// Bad --params JSON, an unknown perspective and the other malformed flags exit
// with the usage code before any request reaches the server.
func TestRunListenBadFlagsExitBeforeAnyRequest(t *testing.T) {
	var requests int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		atomic.AddInt32(&requests, 1)
		w.WriteHeader(http.StatusForbidden)
	}))
	defer srv.Close()

	cases := []struct {
		name string
		args []string
		want string
	}{
		{"params not JSON", []string{"--query", "*", "--params", "{t:"}, "--params must be a JSON object"},
		{"params not an object", []string{"--query", "*", "--params", `["post"]`}, "--params must be a JSON object"},
		{"params null", []string{"--query", "*", "--params", "null"}, "--params must be a JSON object"},
		{"params without query", []string{"--params", `{"t":"post"}`}, "--params needs --query"},
		{"unknown perspective", []string{"--perspective", "previewDrafts"}, `unknown --perspective "previewDrafts"`},
		{"since not an id", []string{"--since", "yesterday"}, `--since "yesterday" is not an event id`},
		{"missing value", []string{"--query"}, "--query needs a value"},
		{"empty ids", []string{"--ids", " , "}, "--ids needs at least one document id"},
		{"no-result with a value", []string{"--no-result=false"}, "--no-result takes no value"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			var stdout, stderr bytes.Buffer
			ctx := manifest.Context{Server: srv.URL, Dataset: "production"}
			if code := runListen(newWriter(&stdout, &stderr), globals{}, ctx, tc.args); code != exitUsage {
				t.Fatalf("runListen(%q) exit = %d, want %d; stderr=%s", tc.args, code, exitUsage, stderr.String())
			}
			if !strings.Contains(stderr.String(), tc.want) {
				t.Errorf("stderr = %q, want to contain %q", stderr.String(), tc.want)
			}
		})
	}
	if n := atomic.LoadInt32(&requests); n != 0 {
		t.Errorf("%d request(s) reached the server; a usage error must stop before connecting", n)
	}
}

// With --query the server sends Sanity's `transition` in each mutation frame;
// bp listen prints the frame as is, so the key stays in its output.
func TestRunListenQueryKeepsTheTransition(t *testing.T) {
	var calls int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if atomic.AddInt32(&calls, 1) > 1 {
			w.WriteHeader(http.StatusForbidden)
			_, _ = w.Write([]byte(`{"error":{"code":"forbidden","message":"stop"}}`))
			return
		}
		w.Header().Set("Content-Type", "text/event-stream")
		_, _ = w.Write([]byte("event: welcome\ndata: {\"type\":\"welcome\"}\n\n" +
			"id: 5\nevent: mutation\ndata: {\"type\":\"post\",\"documentId\":\"p1\",\"transition\":\"appear\"}\n\n" +
			"id: 6\nevent: mutation\ndata: {\"type\":\"post\",\"documentId\":\"p1\",\"transition\":\"disappear\"}\n\n"))
	}))
	defer srv.Close()

	var stdout, stderr bytes.Buffer
	ctx := manifest.Context{Server: srv.URL, Dataset: "production"}
	runListen(newWriter(&stdout, &stderr), globals{}, ctx, []string{"--query", `*[_type == "post"]`})
	got := stdout.String()
	if !strings.Contains(got, `"transition":"appear"`) || !strings.Contains(got, `"transition":"disappear"`) {
		t.Errorf("bp listen --query lost the transition:\n%s", got)
	}
}
