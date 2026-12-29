package cli

import (
	"bytes"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// The tinker REPL's unknown-command hint reuses the CLI's nearestToken matcher,
// so a mistyped command suggests the closest real one; an unrelated word gets no
// misleading hint.
func TestTinkerSuggest(t *testing.T) {
	for _, c := range []struct{ typed, want string }{
		{"quer", "query"},
		{"muate", "mutate"},
		{"scemas", "schemas"},
		{"prespective", "perspective"},
		{"grq", "groq"},
	} {
		got, ok := tinkerSuggest(c.typed)
		if !ok || got != c.want {
			t.Errorf("tinkerSuggest(%q) = %q,%v; want %q,true", c.typed, got, ok, c.want)
		}
	}

	for _, typed := range []string{"xyzzy", "completelyoff"} {
		if got, ok := tinkerSuggest(typed); ok {
			t.Errorf("tinkerSuggest(%q) = %q,true; want no suggestion", typed, got)
		}
	}
}

// A pasted mutate line far over bufio.Scanner's 64 KB default still reaches the
// server, and a line over the REPL's own cap is refused out loud with a
// non-zero exit instead of being read as EOF.
func TestTinkerLongLines(t *testing.T) {
	var posts, gotLen atomic.Int64
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if serveDevelopmentMeta(w, r) {
			return
		}
		if r.Method == http.MethodPost {
			posts.Add(1)
			b, _ := io.ReadAll(r.Body)
			gotLen.Store(int64(len(b)))
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"transactionId":"tx1","results":[{"id":"big","operation":"create"}]}`))
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"schemas":[]}`))
	}))
	defer srv.Close()
	ctx := manifest.Context{Server: srv.URL, Workspace: "acme", Project: "site", Dataset: "production"}

	run := func(input string) (int, string) {
		old := tinkerStdin
		t.Cleanup(func() { tinkerStdin = old })
		tinkerStdin = strings.NewReader(input)
		var stdout, stderr bytes.Buffer
		code := runTinker(newWriter(&stdout, &stderr), globals{}, ctx, nil)
		return code, stderr.String()
	}

	big := strings.Repeat("x", 100*1024)
	line := `mutate {"_id":"big","_type":"post","body":"` + big + `"}`
	if code, errOut := run(line + "\nexit\n"); code != exitOK {
		t.Fatalf("100 KB line: exit %d; stderr=%q", code, errOut)
	}
	if posts.Load() != 1 || gotLen.Load() < int64(len(big)) {
		t.Fatalf("100 KB line: %d POSTs, body %d bytes; want 1 POST carrying the document", posts.Load(), gotLen.Load())
	}

	posts.Store(0)
	code, errOut := run(strings.Repeat("y", tinkerMaxLine+1) + "\nexit\n")
	if code == exitOK {
		t.Fatalf("over-cap line: exit 0; want non-zero")
	}
	if posts.Load() != 0 || !strings.Contains(errOut, "over 16 MB") {
		t.Fatalf("over-cap line: %d POSTs, stderr=%q; want 0 POSTs and an error", posts.Load(), errOut)
	}
}

// `groq <query>` sends the rest of the line as the query to the dataset's GROQ
// read, in the REPL's active perspective, and prints the answer; a bare `groq`
// prints usage and sends nothing.
func TestTinkerGroq(t *testing.T) {
	var groqHits atomic.Int64
	var gotPath, gotQuery, gotPerspective atomic.Value
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		if strings.Contains(r.URL.Path, "/groq/") {
			groqHits.Add(1)
			gotPath.Store(r.URL.Path)
			gotQuery.Store(r.URL.Query().Get("query"))
			gotPerspective.Store(r.URL.Query().Get("perspective"))
			_, _ = w.Write([]byte(`{"query":"q","result":[{"title":"Hello groq"}],"ms":1}`))
			return
		}
		_, _ = w.Write([]byte(`{"schemas":[]}`))
	}))
	defer srv.Close()
	ctx := manifest.Context{Server: srv.URL, Workspace: "acme", Project: "site", Dataset: "production"}

	run := func(input string) (string, string) {
		old := tinkerStdin
		t.Cleanup(func() { tinkerStdin = old })
		tinkerStdin = strings.NewReader(input)
		var stdout, stderr bytes.Buffer
		if code := runTinker(newWriter(&stdout, &stderr), globals{}, ctx, []string{"--perspective", "drafts"}); code != exitOK {
			t.Fatalf("exit %d; stderr=%q", code, stderr.String())
		}
		return stdout.String(), stderr.String()
	}

	query := `*[_type == "post"]{title}`
	stdout, errOut := run("groq " + query + "\nexit\n")
	if groqHits.Load() != 1 {
		t.Fatalf("groq: %d GROQ requests; want 1 (stderr=%q)", groqHits.Load(), errOut)
	}
	if p, _ := gotPath.Load().(string); !strings.HasSuffix(p, "/v1/data/groq/production") {
		t.Errorf("groq path = %q; want it to end in /v1/data/groq/production", p)
	}
	if q, _ := gotQuery.Load().(string); q != query {
		t.Errorf("groq query = %q; want %q", q, query)
	}
	if p, _ := gotPerspective.Load().(string); p != "drafts" {
		t.Errorf("groq perspective = %q; want drafts", p)
	}
	if !strings.Contains(stdout, "Hello groq") {
		t.Errorf("groq result not printed; stdout=%q", stdout)
	}

	groqHits.Store(0)
	_, errOut = run("groq\nexit\n")
	if groqHits.Load() != 0 || !strings.Contains(errOut, "usage: groq <query>") {
		t.Errorf("bare groq: %d GROQ requests, stderr=%q; want 0 and usage", groqHits.Load(), errOut)
	}
}
