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
