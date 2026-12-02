package cli

import (
	"bytes"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// listenRecorder answers every connect with 403 (so runListen returns at once)
// and keeps the last request's query and Last-Event-ID.
func listenRecorder(t *testing.T) (*httptest.Server, *int32, *http.Request) {
	t.Helper()
	var calls int32
	last := &http.Request{}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&calls, 1)
		*last = *r.Clone(r.Context())
		w.WriteHeader(http.StatusForbidden)
		_, _ = w.Write([]byte(`{"error":{"code":"forbidden","message":"stop"}}`))
	}))
	t.Cleanup(srv.Close)
	return srv, &calls, last
}

// Each bp listen flag builds the URL parameter or header the listen API reads.
func TestRunListenFlagsBuildTheRequest(t *testing.T) {
	srv, calls, last := listenRecorder(t)
	args := []string{
		"post",
		"--query", `*[_type == $t]`,
		"--params", `{"t": "post", "n": [1, 2]}`,
		"--ids=a,b",
		"--perspective", "published",
		"--no-result",
		"--since", "42",
	}
	var stdout, stderr bytes.Buffer
	runListen(newWriter(&stdout, &stderr), globals{}, manifest.Context{Server: srv.URL, Dataset: "production"}, args)
	if atomic.LoadInt32(calls) != 1 {
		t.Fatalf("connects = %d, want 1; stderr=%s", *calls, stderr.String())
	}
	q := last.URL.Query()
	want := map[string]string{
		"types":         "post",
		"query":         `*[_type == $t]`,
		"$t":            `"post"`,
		"$n":            `[1, 2]`,
		"ids":           "a,b",
		"perspective":   "published",
		"includeResult": "false",
	}
	for k, v := range want {
		if q.Get(k) != v {
			t.Errorf("%s = %q, want %q (query %s)", k, q.Get(k), v, last.URL.RawQuery)
		}
	}
	if len(q) != len(want) {
		t.Errorf("query = %s, want exactly %d parameters", last.URL.RawQuery, len(want))
	}
	if got := last.Header.Get("Last-Event-ID"); got != "42" {
		t.Errorf("Last-Event-ID = %q, want %q", got, "42")
	}
}

// Bad input exits with the usage code before any request is made.
func TestRunListenRefusesBadFlagsBeforeConnecting(t *testing.T) {
	cases := []struct {
		name string
		args []string
		want string
	}{
		{"params not JSON", []string{"--query", `*[_type == $t]`, "--params", `{t: post}`}, "--params must be one JSON object"},
		{"params an array", []string{"--query", `*[_type == $t]`, "--params", `["post"]`}, "--params must be one JSON object"},
		{"params null", []string{"--query", `*[_type == $t]`, "--params", `null`}, "--params must be one JSON object"},
		{"params with no query", []string{"--params", `{"t":"post"}`}, "--params needs --query"},
		{"unknown perspective", []string{"--perspective", "previewDrafts"}, `invalid --perspective "previewDrafts"`},
		{"since not an id", []string{"--since", "yesterday"}, `--since "yesterday" is not an event id`},
		{"flag with no value", []string{"--query"}, "flag --query needs a value"},
		{"no-result with a value", []string{"--no-result=yes"}, "--no-result takes no value"},
	}
	srv, calls, _ := listenRecorder(t)
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			atomic.StoreInt32(calls, 0)
			var stdout, stderr bytes.Buffer
			code := runListen(newWriter(&stdout, &stderr), globals{}, manifest.Context{Server: srv.URL, Dataset: "production"}, tc.args)
			if code != exitUsage {
				t.Fatalf("exit = %d, want %d; stderr=%s", code, exitUsage, stderr.String())
			}
			if n := atomic.LoadInt32(calls); n != 0 {
				t.Errorf("made %d request(s), want none", n)
			}
			if !strings.Contains(stderr.String(), tc.want) {
				t.Errorf("stderr = %q, want to contain %q", stderr.String(), tc.want)
			}
		})
	}
}

// With --query the transition the server adds stays in the printed frame.
func TestRunListenQueryKeepsTheTransition(t *testing.T) {
	var calls int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		if atomic.AddInt32(&calls, 1) > 1 {
			w.WriteHeader(http.StatusForbidden)
			return
		}
		w.Header().Set("Content-Type", "text/event-stream")
		_, _ = w.Write([]byte("id: 5\nevent: mutation\ndata: {\"type\":\"post\",\"documentId\":\"p1\",\"transition\":\"disappear\"}\n\n"))
	}))
	defer srv.Close()

	var stdout, stderr bytes.Buffer
	runListen(newWriter(&stdout, &stderr), globals{}, manifest.Context{Server: srv.URL, Dataset: "production"},
		[]string{"--query", `*[_type == "post"]`})
	if !strings.Contains(stdout.String(), `"transition":"disappear"`) {
		t.Errorf("stdout = %q, want the frame with its transition", stdout.String())
	}
}
