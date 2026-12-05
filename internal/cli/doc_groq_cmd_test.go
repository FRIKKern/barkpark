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
// read) and records every read's request URI; a POST read also records its
// method, content type and body. Under /v1/data/listen/ it sends a welcome and
// one mutation, then holds the stream open.
type docGroqServer struct {
	srv     *httptest.Server
	mu      sync.Mutex
	uris    []string
	posts   []docGroqPost
	reads   atomic.Int32
	bodyFor func(n int) string
}

type docGroqPost struct{ uri, contentType, body string }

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
		get := r.Method == http.MethodGet && r.URL.Path == "/v1/data/groq/production"
		post := r.Method == http.MethodPost && r.URL.Path == "/v2025-02-19/data/query/production"
		if !get && !post {
			http.NotFound(w, r)
			return
		}
		b, _ := io.ReadAll(r.Body)
		n := int(s.reads.Add(1))
		s.mu.Lock()
		s.uris = append(s.uris, r.URL.RequestURI())
		if post {
			s.posts = append(s.posts, docGroqPost{r.URL.RequestURI(), r.Header.Get("Content-Type"), string(b)})
		}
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

// A short query goes as a GET. A 20 KB query full of quotes and spaces, whose
// encoded GET would pass the server's request-line cap and answer 414, goes as
// a POST on the dated query path with {query, params, perspective} as JSON.
func TestDocGroqSendsAQueryTooLongForAGetAsAPost(t *testing.T) {
	s := newDocGroqServer(t, docGroqBody(`[{"_id":"p1"}]`))
	long := `*[title in [` + strings.Repeat(`"a b c", `, 2200) + `"end"]]`
	if len(long) < 20_000 || len(long) > docGroqMaxQueryBytes {
		t.Fatalf("the long query is %d bytes", len(long))
	}
	file := filepath.Join(t.TempDir(), "long.groq")
	if err := os.WriteFile(file, []byte(long), 0o600); err != nil {
		t.Fatal(err)
	}
	flags := []string{"--params", `{"slug":"intro"}`, "--perspective", "drafts"}

	code, _, stderr := runDocVerb(runDocGroq, s.ctx(), globals{}, append([]string{`*[_type == "post"]`}, flags...)...)
	if code != exitOK {
		t.Fatalf("short query: exit = %d, stderr=%s", code, stderr)
	}
	code, stdout, stderr := runDocVerb(runDocGroq, s.ctx(), globals{}, append([]string{"--query-file", file}, flags...)...)
	if code != exitOK {
		t.Fatalf("long query: exit = %d, stderr=%s", code, stderr)
	}
	if !strings.Contains(stdout, "p1") {
		t.Errorf("the long query's result was not printed: %q", stdout)
	}

	sent := s.sent()
	if len(sent) != 2 || !strings.HasPrefix(sent[0], "/v1/data/groq/production?") {
		t.Fatalf("reads = %v, want the short query as a GET first", sent)
	}
	s.mu.Lock()
	posts := append([]docGroqPost(nil), s.posts...)
	s.mu.Unlock()
	if len(posts) != 1 {
		t.Fatalf("posts = %d, want 1 (the long query)", len(posts))
	}
	p := posts[0]
	if p.uri != "/v2025-02-19/data/query/production" || p.contentType != "application/json" {
		t.Errorf("POST %s with Content-Type %q", p.uri, p.contentType)
	}
	var got struct {
		Query       string            `json:"query"`
		Params      map[string]string `json:"params"`
		Perspective string            `json:"perspective"`
	}
	if err := json.Unmarshal([]byte(p.body), &got); err != nil {
		t.Fatalf("body is not JSON: %v", err)
	}
	if got.Query != long || got.Params["slug"] != "intro" || got.Perspective != "drafts" {
		t.Errorf("body = query of %d bytes, params %v, perspective %q", len(got.Query), got.Params, got.Perspective)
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
