package cli

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// docGroqServer answers the GROQ read with body (or bodyFor(n) for the n-th
// read) and records every read's request URI. Under /v1/data/listen/ it sends
// a welcome and one mutation, then holds the stream open.
type docGroqServer struct {
	srv     *httptest.Server
	mu      sync.Mutex
	uris    []string
	reads   atomic.Int32
	bodyFor func(n int) string
}

func newDocGroqServer(t *testing.T, bodyFor func(n int) string) *docGroqServer {
	t.Helper()
	s := &docGroqServer{bodyFor: bodyFor}
	s.srv = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasPrefix(r.URL.Path, "/w/ws/p/proj/v1/data/listen/production") {
			w.Header().Set("Content-Type", "text/event-stream")
			_, _ = w.Write([]byte("event: welcome\ndata: {\"type\":\"welcome\"}\n\nevent: mutation\ndata: {\"type\":\"mutation\"}\n\n"))
			w.(http.Flusher).Flush()
			<-r.Context().Done()
			return
		}
		if r.URL.Path != "/v1/data/groq/production" {
			http.NotFound(w, r)
			return
		}
		n := int(s.reads.Add(1))
		s.mu.Lock()
		s.uris = append(s.uris, r.URL.RequestURI())
		body := s.bodyFor(n)
		s.mu.Unlock()
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(body))
	}))
	t.Cleanup(s.srv.Close)
	return s
}

func (s *docGroqServer) sent() []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return append([]string(nil), s.uris...)
}

func (s *docGroqServer) answer(bodyFor func(n int) string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.bodyFor = bodyFor
}

func (s *docGroqServer) ctx() manifest.Context {
	return manifest.Context{Server: s.srv.URL, Workspace: "ws", Project: "proj", Dataset: "production"}
}

func docGroqBody(result string) func(int) string {
	return func(int) string { return `{"query":"q","result":` + result + `,"ms":1,"syncTags":[]}` }
}

// The argument, --query-file and stdin (`-`, with echo's newline) send the
// same GET, with --params and --perspective beside the query.
func TestDocGroqThreeQuerySourcesSendTheSameRequest(t *testing.T) {
	s := newDocGroqServer(t, docGroqBody(`[]`))
	const query = `*[_type == "post"]{_id, title}`
	flags := []string{"--params", `{"slug":"intro"}`, "--perspective", "drafts"}

	file := filepath.Join(t.TempDir(), "q.groq")
	if err := os.WriteFile(file, []byte(query+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	old := docGroqStdin
	t.Cleanup(func() { docGroqStdin = old })
	docGroqStdin = strings.NewReader(query + "\n")

	for _, tail := range [][]string{
		append([]string{query}, flags...),
		append([]string{"--query-file", file}, flags...),
		append([]string{"-"}, flags...),
	} {
		if code, _, stderr := runDocVerb(runDocGroq, s.ctx(), globals{}, tail...); code != exitOK {
			t.Fatalf("%v: exit = %d, stderr=%s", tail, code, stderr)
		}
	}
	want := "/v1/data/groq/production?params=%7B%22slug%22%3A%22intro%22%7D&perspective=drafts&query=%2A%5B_type+%3D%3D+%22post%22%5D%7B_id%2C+title%7D"
	sent := s.sent()
	if len(sent) != 3 {
		t.Fatalf("reads = %d, want 3: %v", len(sent), sent)
	}
	for i, got := range sent {
		if got != want {
			t.Errorf("source %d sent %s\nwant %s", i, got, want)
		}
	}
}

// A file or stdin over the read's cap is refused before anything is sent, and
// so are a query given twice and no query at all.
func TestDocGroqRefusesBadQuerySources(t *testing.T) {
	s := newDocGroqServer(t, docGroqBody(`[]`))
	old := docGroqStdin
	t.Cleanup(func() { docGroqStdin = old })
	docGroqStdin = strings.NewReader(strings.Repeat("x", docGroqMaxQueryBytes+1))

	for _, tail := range [][]string{{"-"}, {}, {"*", "--query-file", "q.groq"}, {"*", "extra"}} {
		if code, _, _ := runDocVerb(runDocGroq, s.ctx(), globals{}, tail...); code != exitUsage {
			t.Errorf("%v: exit = %d, want %d", tail, code, exitUsage)
		}
	}
	if n := s.reads.Load(); n != 0 {
		t.Errorf("reads = %d, want 0", n)
	}
}

// -o json prints what the manifest verb printed: renderSuccess's json form of
// the result.
func TestDocGroqJSONOutputIsUnchanged(t *testing.T) {
	const result = `[{"_id":"p1","title":"Hello","tags":["a","b"]}]`
	s := newDocGroqServer(t, docGroqBody(result))
	code, stdout, stderr := runDocVerb(runDocGroq, s.ctx(), globals{output: "json", outputSet: true}, "*")
	if code != exitOK {
		t.Fatalf("exit = %d, stderr=%s", code, stderr)
	}
	var want strings.Builder
	exp := newWriter(&want, &strings.Builder{})
	exp.output = "json"
	renderSuccess(exp, manifest.Command{ID: "doc.groq", Noun: "doc", Verb: "groq"}, []byte(docGroqBody(result)(1)))
	if stdout != want.String() {
		t.Errorf("stdout = %q\nwant %q", stdout, want.String())
	}
}

// -o table draws a list of objects with a column per key and nested values as
// compact JSON; a result that is not a list prints as JSON.
func TestDocGroqTable(t *testing.T) {
	s := newDocGroqServer(t, docGroqBody(`[{"_id":"p1","title":"Hello","tags":["a","b"]},{"_id":"p2","title":"Bye"}]`))
	table := globals{output: "table", outputSet: true}
	code, stdout, stderr := runDocVerb(runDocGroq, s.ctx(), table, `*[_type == "post"]{_id, title, tags}`)
	if code != exitOK {
		t.Fatalf("exit = %d, stderr=%s", code, stderr)
	}
	lines := strings.Split(strings.TrimRight(stdout, "\n"), "\n")
	if len(lines) != 4 || strings.Fields(lines[0])[0] != "_id" || !strings.Contains(lines[0], "title") {
		t.Fatalf("table =\n%s", stdout)
	}
	if !strings.Contains(lines[2], `["a","b"]`) || !strings.Contains(lines[3], "Bye") {
		t.Errorf("rows =\n%s", stdout)
	}

	s.answer(docGroqBody(`42`))
	if _, stdout, _ := runDocVerb(runDocGroq, s.ctx(), table, "count(*)"); strings.TrimSpace(stdout) != "42" {
		t.Errorf("a number under -o table printed %q, want 42", stdout)
	}
}

// Past 1,000 rows the table draws the first 1,000 and says how many it left out.
func TestDocGroqTableCapsRows(t *testing.T) {
	rows := make([]string, docGroqMaxTableRows+2)
	for i := range rows {
		rows[i] = fmt.Sprintf(`{"_id":"p%d"}`, i)
	}
	s := newDocGroqServer(t, docGroqBody("["+strings.Join(rows, ",")+"]"))
	_, stdout, stderr := runDocVerb(runDocGroq, s.ctx(), globals{output: "table", outputSet: true}, "*")
	if n := strings.Count(stdout, "\n"); n != docGroqMaxTableRows+2 {
		t.Errorf("lines = %d, want %d (header, separator, rows)", n, docGroqMaxTableRows+2)
	}
	if !strings.Contains(stderr, "2 more rows left out") {
		t.Errorf("stderr = %q", stderr)
	}
}

// --watch runs the read, runs it again after a change on the listen stream,
// and ends with exit 0 when it is stopped.
func TestDocGroqWatchRunsAgainOnAChange(t *testing.T) {
	s := newDocGroqServer(t, func(n int) string { return docGroqBody(fmt.Sprintf(`{"run":%d}`, n))(n) })
	oldGap, oldCtx := docGroqWatchGap, docGroqWatchContext
	t.Cleanup(func() { docGroqWatchGap, docGroqWatchContext = oldGap, oldCtx })
	docGroqWatchGap = 0
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	docGroqWatchContext = func() (context.Context, context.CancelFunc) { return ctx, cancel }
	go func() {
		for ctx.Err() == nil && s.reads.Load() < 2 {
			time.Sleep(10 * time.Millisecond)
		}
		cancel()
	}()

	code, stdout, stderr := runDocVerb(runDocGroq, s.ctx(), globals{output: "json", outputSet: true}, "*[0]", "--watch")
	if code != exitOK {
		t.Fatalf("exit = %d, stderr=%s", code, stderr)
	}
	if !strings.Contains(stdout, `"run": 1`) && !strings.Contains(stdout, `"run":1`) {
		t.Errorf("the first run is missing: %s", stdout)
	}
	if !strings.Contains(stdout, `"run": 2`) && !strings.Contains(stdout, `"run":2`) {
		t.Errorf("the change did not run the query again: %s", stdout)
	}
}

// A short query goes as the GET. A 20 KB query full of quotes and spaces,
// whose encoded GET would pass the server's cap on a request target, goes as
// Sanity's POST with {query, params, perspective} in a JSON body.
func TestDocGroqLongQueryGoesAsPost(t *testing.T) {
	type seen struct{ method, uri, contentType, body string }
	var mu sync.Mutex
	var got []seen
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		b, _ := io.ReadAll(r.Body)
		mu.Lock()
		got = append(got, seen{r.Method, r.URL.RequestURI(), r.Header.Get("Content-Type"), string(b)})
		mu.Unlock()
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(docGroqBody(`[{"_id":"p1"}]`)(1)))
	}))
	t.Cleanup(srv.Close)
	ctx := manifest.Context{Server: srv.URL, Workspace: "ws", Project: "proj", Dataset: "production"}

	long := `*[title in [` + strings.Repeat(`"x y", `, 2900) + `"z"]]`
	file := filepath.Join(t.TempDir(), "long.groq")
	if err := os.WriteFile(file, []byte(long), 0o600); err != nil {
		t.Fatal(err)
	}
	flags := []string{"--params", `{"slug":"intro"}`, "--perspective", "drafts"}
	for _, tail := range [][]string{
		append([]string{"*[0]"}, flags...),
		append([]string{"--query-file", file}, flags...),
	} {
		code, stdout, stderr := runDocVerb(runDocGroq, ctx, globals{output: "json", outputSet: true}, tail...)
		if code != exitOK || !strings.Contains(stdout, "p1") {
			t.Fatalf("%v: exit = %d, stdout=%s stderr=%s", tail[0], code, stdout, stderr)
		}
	}

	if len(got) != 2 {
		t.Fatalf("requests = %d, want 2: %+v", len(got), got)
	}
	if got[0].method != "GET" || !strings.HasPrefix(got[0].uri, "/v1/data/groq/production?") || got[0].body != "" {
		t.Errorf("short query sent %s %s body=%q, want a GET on /v1/data/groq/production", got[0].method, got[0].uri, got[0].body)
	}
	post := got[1]
	if post.method != "POST" || post.uri != "/w/ws/p/proj/v2025-02-19/data/query/production" {
		t.Fatalf("long query sent %s %.120s, want POST /w/ws/p/proj/v2025-02-19/data/query/production", post.method, post.uri)
	}
	if post.contentType != "application/json" {
		t.Errorf("Content-Type = %q, want application/json", post.contentType)
	}
	var body struct {
		Query       string            `json:"query"`
		Params      map[string]string `json:"params"`
		Perspective string            `json:"perspective"`
	}
	if err := json.Unmarshal([]byte(post.body), &body); err != nil {
		t.Fatalf("POST body is not JSON: %v", err)
	}
	if body.Query != long || body.Params["slug"] != "intro" || body.Perspective != "drafts" {
		t.Errorf("POST body = query %d bytes (want %d), params %v, perspective %q", len(body.Query), len(long), body.Params, body.Perspective)
	}
}
