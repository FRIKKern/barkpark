package cli

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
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
// read) and records every GET's request URI and every POST's body. Under
// /v1/data/listen/ it sends a welcome and one mutation, then holds the stream
// open.
type docGroqServer struct {
	srv     *httptest.Server
	mu      sync.Mutex
	uris    []string
	posts   []string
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
		isPost := r.Method == http.MethodPost && r.URL.Path == "/w/ws/p/proj/v2025-02-19/data/query/production" &&
			r.Header.Get("Content-Type") == "application/json"
		if !isPost && (r.Method != http.MethodGet || r.URL.Path != "/v1/data/groq/production") {
			http.NotFound(w, r)
			return
		}
		posted, _ := io.ReadAll(r.Body)
		n := int(s.reads.Add(1))
		s.mu.Lock()
		if isPost {
			s.posts = append(s.posts, string(posted))
		} else {
			s.uris = append(s.uris, r.URL.RequestURI())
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

func (s *docGroqServer) posted() []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return append([]string(nil), s.posts...)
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

// A short query stays one GET. A query whose GET target would pass the
// server's request-line cap (about 22 KB of quotes and spaces, over 40 KB
// encoded) goes as one POST to the dated query route with {query, params,
// perspective} as JSON, and prints the result instead of meeting a 414.
func TestDocGroqSendsAQueryTooLongForAGetAsAPost(t *testing.T) {
	s := newDocGroqServer(t, docGroqBody(`[{"_id":"p1"}]`))
	asJSON := globals{output: "json", outputSet: true}
	if code, _, stderr := runDocVerb(runDocGroq, s.ctx(), asJSON, `*[_type == "post"]`); code != exitOK {
		t.Fatalf("short: exit = %d, stderr=%s", code, stderr)
	}
	if gets, posts := s.sent(), s.posted(); len(gets) != 1 || len(posts) != 0 {
		t.Fatalf("short query: GETs = %d, POSTs = %d; want one GET", len(gets), len(posts))
	}

	long := `*[_type == "post" && title in [` + strings.Repeat(`"a b c", `, 2500) + `"x"]]`
	if len(long) > docGroqMaxQueryBytes {
		t.Fatalf("the fixture is %d bytes, past the file cap", len(long))
	}
	file := filepath.Join(t.TempDir(), "long.groq")
	if err := os.WriteFile(file, []byte(long), 0o600); err != nil {
		t.Fatal(err)
	}
	code, stdout, stderr := runDocVerb(runDocGroq, s.ctx(), asJSON,
		"--query-file", file, "--params", `{"slug":"intro"}`, "--perspective", "drafts")
	if code != exitOK {
		t.Fatalf("long: exit = %d, stderr=%s", code, stderr)
	}
	if !strings.Contains(stdout, "p1") {
		t.Errorf("long: stdout = %q, want the result", stdout)
	}
	if gets := s.sent(); len(gets) != 1 {
		t.Errorf("the long query also sent a GET: %d GETs", len(gets))
	}
	posts := s.posted()
	if len(posts) != 1 {
		t.Fatalf("POSTs = %d, want 1", len(posts))
	}
	var body struct{ Query, Params, Perspective string }
	if err := json.Unmarshal([]byte(posts[0]), &body); err != nil {
		t.Fatalf("the body is not the JSON object: %v", err)
	}
	if body.Query != long || body.Params != `{"slug":"intro"}` || body.Perspective != "drafts" {
		t.Errorf("body = query of %d bytes, params %q, perspective %q", len(body.Query), body.Params, body.Perspective)
	}
}

// --explain sends explain=true on the GET and in a POST's body. -o json prints
// the whole answer with its explain list; -o table prints the result, then a
// plan line per read on stderr.
func TestDocGroqExplainPrintsTheServersPlan(t *testing.T) {
	const plan = `[{"filter":"_type == \"post\" && title match \"x\"","read":"narrowed",` +
		`"sql":["_type == \"post\""],"memory":["title match \"x\""]}]`
	s := newDocGroqServer(t, func(int) string {
		return `{"query":"q","result":[{"_id":"p1","title":"Hello"}],"ms":1,"syncTags":[],"explain":` + plan + `}`
	})
	const query = `*[_type == "post" && title match "x"]`

	code, stdout, stderr := runDocVerb(runDocGroq, s.ctx(), globals{output: "json", outputSet: true}, query, "--explain")
	if code != exitOK {
		t.Fatalf("json: exit = %d, stderr=%s", code, stderr)
	}
	sent := s.sent()
	if len(sent) != 1 {
		t.Fatalf("GETs = %d, want 1", len(sent))
	}
	if u, err := url.Parse(sent[0]); err != nil || u.Query().Get("explain") != "true" {
		t.Errorf("the GET %s does not ask for explain=true", sent[0])
	}
	var got struct {
		Result  []map[string]any
		Explain []docGroqPlan
	}
	if err := json.Unmarshal([]byte(stdout), &got); err != nil {
		t.Fatalf("-o json is not the whole answer: %v\n%s", err, stdout)
	}
	if len(got.Result) != 1 || len(got.Explain) != 1 || got.Explain[0].Read != "narrowed" {
		t.Errorf("-o json = %s, want the result and the explain list", stdout)
	}

	code, stdout, stderr = runDocVerb(runDocGroq, s.ctx(), globals{output: "table", outputSet: true}, query, "--explain")
	if code != exitOK {
		t.Fatalf("table: exit = %d, stderr=%s", code, stderr)
	}
	if !strings.Contains(stdout, "Hello") || strings.Contains(stdout, "plan:") {
		t.Errorf("table stdout = %q, want the result only", stdout)
	}
	const line = `plan: *[_type == "post" && title match "x"] read narrowed, sql _type == "post", memory title match "x"`
	if !strings.Contains(stderr, line) {
		t.Errorf("table stderr = %q\nwant the line %q", stderr, line)
	}

	long := `*[_type == "post" && title in [` + strings.Repeat(`"a b c", `, 2500) + `"x"]]`
	file := filepath.Join(t.TempDir(), "long.groq")
	if err := os.WriteFile(file, []byte(long), 0o600); err != nil {
		t.Fatal(err)
	}
	if code, _, stderr := runDocVerb(runDocGroq, s.ctx(), globals{output: "json", outputSet: true},
		"--query-file", file, "--explain"); code != exitOK {
		t.Fatalf("post: exit = %d, stderr=%s", code, stderr)
	}
	posts := s.posted()
	var body struct{ Explain bool }
	if len(posts) != 1 || json.Unmarshal([]byte(posts[0]), &body) != nil || !body.Explain {
		t.Errorf("the POST body does not carry explain: true (%d POSTs)", len(posts))
	}
}
