package cli

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/FRIKKern/barkpark/internal/manifest"
	"github.com/modelcontextprotocol/go-sdk/mcp"
)

// doc.publish and doc.schedule as the server declares them (capabilities.ex).
const publishReviewManifestJSON = `{
  "manifest_version": "1", "etag": "test",
  "server": {"name": "test", "base_url": "http://replaced"},
  "nouns": [{"name": "doc", "summary": "Documents."}],
  "commands": [
    {"id":"doc.publish","noun":"doc","verb":"publish","summary":"Publish a document's draft.",
     "http":{"method":"POST","path_template":"/v1/data/mutate/:dataset"},"auth_tier":"write",
     "args":[{"name":"type","required":true,"type":"string"},{"name":"id","required":true,"type":"string"}],
     "flags":[],"writes":true,"default_output":"minimal","mutation_op":"publish",
     "scoped_prefix":"/w/:workspace_slug/p/:project_slug"},
    {"id":"doc.schedule","noun":"doc","verb":"schedule","summary":"Schedule a document's draft.",
     "http":{"method":"POST","path_template":"/v1/data/schedules/:dataset"},"auth_tier":"write",
     "args":[{"name":"type","required":true,"type":"string"},{"name":"id","required":true,"type":"string"},
             {"name":"publishAt","required":true,"type":"string"},{"name":"ifRevisionID","required":false,"type":"string"}],
     "flags":[],"writes":true,"default_output":"json","scoped_prefix":"/w/:workspace_slug/p/:project_slug"},
    {"id":"doc.unpublish","noun":"doc","verb":"unpublish","summary":"Unpublish a document.",
     "http":{"method":"POST","path_template":"/v1/data/mutate/:dataset"},"auth_tier":"write",
     "args":[{"name":"type","required":true,"type":"string"},{"name":"id","required":true,"type":"string"}],
     "flags":[],"writes":true,"default_output":"minimal","mutation_op":"unpublish",
     "scoped_prefix":"/w/:workspace_slug/p/:project_slug"}
  ]
}`

const signedReview = "SFMyNTY.signed-review"

// The review as PublishApproval.review/4 answers it: another person changed the
// venue and removed the price in the same draft.
const reviewBody = `{"id":"havlys","publicId":"havlys","type":"event","draftRevision":"d2","draftHash":"H","publishedRevision":"p1",
 "diffDigest":"D","review":"` + signedReview + `",
 "before":{"title":"Havlys","content":{"venue":"Sal A","price":120,"note":null,"tags":["x"]}},
 "result":{"title":"Havlys 2027","content":{"venue":"Sal C","note":"","tags":["x"]}}}`

type sentRequest struct {
	path string
	body map[string]any
	key  string
}

// reviewServer keeps the server's rule: a publish or a schedule needs the
// signed review, or it answers 428. old is a server from before the rule.
type reviewServer struct {
	t      *testing.T
	m      *manifest.Manifest
	ctx    manifest.Context
	old    bool
	stale  bool
	review string
	status int // of the review route, 0 is 200
	sent   []sentRequest
}

func newReviewServer(t *testing.T) *reviewServer {
	t.Helper()
	s := &reviewServer{t: t, review: reviewBody}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/v1/meta" {
			_ = json.NewEncoder(w).Encode(map[string]bool{"production": s.m.Server.Name == "production"})
			return
		}
		raw, _ := io.ReadAll(r.Body)
		var body map[string]any
		_ = json.Unmarshal(raw, &body)
		s.sent = append(s.sent, sentRequest{r.URL.Path, body, r.Header.Get("Idempotency-Key")})
		w.Header().Set("Content-Type", "application/json")
		answer := func(status int, text string) {
			w.WriteHeader(status)
			_, _ = io.WriteString(w, text)
		}
		if strings.Contains(r.URL.Path, "/v1/data/publish-review/") {
			switch {
			case s.old:
				answer(404, `{"error":{"code":"not_found","message":"document not found"}}`)
			case s.status == 404:
				answer(404, `{"error":{"code":"not_found","message":"workspace \"acme\" not found"}}`)
			case s.status != 0:
				answer(s.status, `{"error":{"code":"forbidden","message":"you cannot read the whole document"}}`)
			default:
				answer(200, s.review)
			}
			return
		}
		op := body
		if muts, ok := body["mutations"].([]any); ok {
			op, _ = muts[0].(map[string]any)["publish"].(map[string]any)
		}
		approval, _ := op["publishApproval"].(map[string]any)
		switch {
		case !s.old && (approval["review"] != signedReview || approval["confirm"] != true):
			answer(428, `{"error":{"code":"publish_approval_required","message":"Review the full document and confirm publication.","hint":"Show the full publish review and ask the publisher to confirm."}}`)
		case s.stale:
			answer(409, `{"error":{"code":"publish_review_stale","message":"Review the current draft and published version again.","hint":"Request a fresh review and confirm the current changes."}}`)
		case strings.Contains(r.URL.Path, "/schedules/"):
			answer(201, `{"schedule":{"_id":"s1","documentId":"havlys","status":"scheduled"}}`)
		default:
			answer(200, `{"transactionId":"tx1","results":[{"id":"havlys","operation":"publish","document":{"_id":"havlys","_rev":"p2","_type":"event"}}]}`)
		}
	}))
	t.Cleanup(srv.Close)
	m, err := manifest.Parse([]byte(strings.Replace(publishReviewManifestJSON, "http://replaced", srv.URL, 1)))
	if err != nil {
		t.Fatal(err)
	}
	s.m = m
	s.ctx = manifest.Context{Server: srv.URL, Token: "tok", Workspace: "acme", Project: "site", Dataset: "production",
		WorkspaceExplicit: true, ProjectExplicit: true}
	return s
}

// terminal answers bp's question with answer, as a person would.
func terminal(t *testing.T, answer string) {
	t.Helper()
	in, tty := destroyStdin, destroyStdinIsTTY
	destroyStdin, destroyStdinIsTTY = strings.NewReader(answer), func(io.Reader) bool { return true }
	t.Cleanup(func() { destroyStdin, destroyStdinIsTTY = in, tty })
}

func (s *reviewServer) run(g globals, verb string, tail ...string) (code int, stdout, stderr string) {
	s.t.Helper()
	cmd, ok := s.m.Tree().Lookup("doc", verb)
	if !ok {
		s.t.Fatalf("no doc %s", verb)
	}
	var so, se bytes.Buffer
	w := newWriter(&so, &se)
	w.applyGlobals(g)
	code = runCommand(w, g, s.ctx, s.m, *cmd, tail)
	return code, so.String(), se.String()
}

func (s *reviewServer) paths() string {
	var p []string
	for _, r := range s.sent {
		p = append(p, strings.TrimPrefix(r.path, "/w/acme/p/site/v1/data/"))
	}
	return strings.Join(p, " ")
}

func wantText(t *testing.T, where, text string, wants ...string) {
	t.Helper()
	for _, w := range wants {
		if !strings.Contains(text, w) {
			t.Errorf("%s: missing %q in:\n%s", where, w, text)
		}
	}
}

var human = globals{output: "minimal", outputSet: true}

func TestDocPublishAtATerminalShowsTheChangeAndPublishesExactlyThat(t *testing.T) {
	s := newReviewServer(t)
	terminal(t, "y\n")
	code, stdout, stderr := s.run(human, "publish", "event", "havlys")
	if code != exitOK {
		t.Fatalf("exit %d\n%s", code, stderr)
	}
	if got := s.paths(); got != "publish-review/production mutate/production" {
		t.Fatalf("requests: %s", got)
	}
	if got := s.sent[0].body; got["id"] != "havlys" || got["type"] != "event" {
		t.Errorf("review request = %v", got)
	}
	op := s.sent[1].body["mutations"].([]any)[0].(map[string]any)["publish"].(map[string]any)
	if op["id"] != "havlys" || op["type"] != "event" || op["publishApproval"].(map[string]any)["review"] != signedReview {
		t.Errorf("publish request = %v", op)
	}
	wantText(t, "the change", stderr, "event havlys: what changes for readers", `"Havlys 2027"`,
		"~ venue", `-     "Sal A"`, `+     "Sal C"`, "- price  120", "~ note", "-     null", `+     ""`,
		"3 changed, 0 added, 1 removed", "changes other people made", "Publish exactly this to "+s.ctx.Server+"? [y/N]")
	if strings.Contains(stdout, "venue") || strings.Contains(stdout+stderr, signedReview) {
		t.Error("the change is on stdout, or the signed review was printed")
	}
}

func TestDocPublishNoAtTheTerminalSendsNoPublish(t *testing.T) {
	for _, answer := range []string{"n\n", "\n", "", "yes please\n"} {
		s := newReviewServer(t)
		terminal(t, answer)
		code, _, stderr := s.run(human, "publish", "event", "havlys")
		if code == exitOK || s.paths() != "publish-review/production" {
			t.Errorf("answer %q: exit %d, requests %s", answer, code, s.paths())
		}
		wantText(t, "the refusal", stderr, "not published: nothing was sent")
	}
}

// --yes answers the production question. It never approves a publication.
func TestYesDoesNotApproveAPublication(t *testing.T) {
	s := newReviewServer(t)
	terminal(t, "n\n")
	g := human
	g.yes = true
	if code, _, _ := s.run(g, "publish", "event", "havlys"); code == exitOK || s.paths() != "publish-review/production" {
		t.Errorf("at a terminal: exit %d, requests %s", code, s.paths())
	}

	s = newReviewServer(t)
	code, stdout, _ := s.run(globals{output: "json", outputSet: true, yes: true}, "publish", "event", "havlys")
	if code != exitConflict || s.paths() != "mutate/production" {
		t.Errorf("in a script: exit %d, requests %s", code, s.paths())
	}
	var env struct {
		Error struct{ Code, Hint string }
	}
	if err := json.Unmarshal([]byte(stdout), &env); err != nil || env.Error.Code != "publish_approval_required" {
		t.Fatalf("stdout = %s", stdout)
	}
	wantText(t, "the way on", env.Error.Hint, "Nothing was published", "--yes does not do that",
		"`bp doc publish event havlys --yes --review -o json > review.json`", "`bp doc publish event havlys --yes --confirm-review review.json`")
}

func TestDocPublishInTwoSteps(t *testing.T) {
	s := newReviewServer(t)
	code, stdout, _ := s.run(globals{output: "json", outputSet: true}, "publish", "event", "havlys", "--review")
	if code != exitOK || s.paths() != "publish-review/production" {
		t.Fatalf("step 1: exit %d, requests %s", code, s.paths())
	}
	file := filepath.Join(t.TempDir(), "review.json")
	if err := os.WriteFile(file, []byte(stdout), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, piped, _ := s.run(globals{}, "publish", "event", "havlys", "--review"); piped != stdout {
		t.Error("--review into a file without -o json is not the review")
	}
	s.sent = s.sent[:1]
	if code, _, stderr := s.run(globals{output: "json", outputSet: true}, "publish", "event", "drafts.havlys", "--confirm-review", file); code != exitOK {
		t.Fatalf("step 2: exit %d %s", code, stderr)
	}
	publishReviewStdin = strings.NewReader(stdout)
	t.Cleanup(func() { publishReviewStdin = os.Stdin })
	if code, _, stderr := s.run(globals{output: "json", outputSet: true}, "publish", "event", "havlys", "--confirm-review=-"); code != exitOK {
		t.Fatalf("step 2 from stdin: exit %d %s", code, stderr)
	}
	if got := s.paths(); got != "publish-review/production mutate/production mutate/production" {
		t.Errorf("requests: %s", got)
	}
}

func TestConfirmReviewRefusesTheWrongFileBeforeSending(t *testing.T) {
	dir := t.TempDir()
	write := func(name, text string) string {
		p := filepath.Join(dir, name)
		if err := os.WriteFile(p, []byte(text), 0o600); err != nil {
			t.Fatal(err)
		}
		return p
	}
	for name, c := range map[string]struct{ file, want string }{
		"another document": {write("other", strings.Replace(reviewBody, `"id":"havlys"`, `"id":"other"`, 1)), "is for event other, not for event havlys"},
		"not a review":     {write("junk", `{"ok":true}`), "is not a publish review"},
		"not JSON":         {write("text", "event havlys: what changes"), "is not JSON"},
		"no such file":     {filepath.Join(dir, "missing"), "cannot read the review"},
	} {
		s := newReviewServer(t)
		code, _, stderr := s.run(human, "publish", "event", "havlys", "--confirm-review", c.file)
		if code != exitValidation || len(s.sent) != 0 {
			t.Errorf("%s: exit %d, requests %s", name, code, s.paths())
		}
		wantText(t, name, stderr, c.want, "Nothing was published")
	}
	s := newReviewServer(t)
	if code, _, _ := s.run(human, "publish", "event", "havlys", "--review", "--confirm-review", "x"); code != exitUsage || len(s.sent) != 0 {
		t.Errorf("both flags: exit %d, requests %s", code, s.paths())
	}
}

// A stale review stops there. bp must not fetch another one and go on.
func TestStaleReviewIsNeverRenewed(t *testing.T) {
	s := newReviewServer(t)
	s.stale = true
	terminal(t, "y\n")
	code, _, stderr := s.run(human, "publish", "event", "havlys")
	if code != exitConflict || s.paths() != "publish-review/production mutate/production" {
		t.Errorf("exit %d, requests %s", code, s.paths())
	}
	wantText(t, "the refusal", stderr, "Nothing was published", "more than 30 minutes old", "bp doc publish event havlys --review")
}

// A draft older than the published text: the review asks for exactly the
// published version the caller named, and every command bp prints keeps it.
func TestOverPublishedGoesOnTheReview(t *testing.T) {
	s := newReviewServer(t)
	terminal(t, "y\n")
	if code, _, stderr := s.run(human, "publish", "event", "havlys", "--over-published", "r9"); code != exitOK || s.paths() != "publish-review/production mutate/production" {
		t.Fatalf("exit %d, requests %s\n%s", code, s.paths(), stderr)
	}
	if got := s.sent[0].body["overPublished"]; got != "r9" {
		t.Errorf("the review request names %v", got)
	}
	s = newReviewServer(t)
	if code, _, _ := s.run(human, "publish", "event", "havlys", "--over-published=r9", "--confirm-review", "x"); code != exitUsage || len(s.sent) != 0 {
		t.Errorf("with --confirm-review: exit %d, requests %s", code, s.paths())
	}
	if code, _, _ := s.run(human, "publish", "event", "havlys", "--over-published"); code != exitUsage || len(s.sent) != 0 {
		t.Errorf("with no revision: exit %d, requests %s", code, s.paths())
	}
}

func TestAnOlderServerPublishesAsBefore(t *testing.T) {
	s := newReviewServer(t)
	s.old = true
	terminal(t, "")
	if code, _, stderr := s.run(human, "publish", "event", "havlys"); code != exitOK || s.paths() != "publish-review/production mutate/production" {
		t.Errorf("at a terminal: exit %d, requests %s\n%s", code, s.paths(), stderr)
	}
	s = newReviewServer(t)
	s.old = true
	if code, _, _ := s.run(globals{output: "json", outputSet: true}, "publish", "event", "havlys"); code != exitOK || s.paths() != "mutate/production" {
		t.Errorf("in a script: exit %d, requests %s", code, s.paths())
	}
}

func TestAReviewTheCallerMayNotReadStopsThePublish(t *testing.T) {
	s := newReviewServer(t)
	s.status = 403
	terminal(t, "y\n")
	if code, _, _ := s.run(human, "publish", "event", "havlys"); code != exitAuth || s.paths() != "publish-review/production" {
		t.Errorf("exit %d, requests %s", code, s.paths())
	}
}

func TestAFirstPublicationSaysSo(t *testing.T) {
	s := newReviewServer(t)
	s.review = `{"id":"n","type":"event","review":"` + signedReview + `","before":null,"result":{"title":"New","content":{"venue":"Sal A","title":"inner"}}}`
	terminal(t, "n\n")
	_, _, stderr := s.run(human, "publish", "event", "n")
	wantText(t, "the review", stderr, "never published before", `+ title  "New"`, `venue`, `"Sal A"`, `+ content.title  "inner"`)
	s.review = strings.Replace(s.review, `"title":"inner"`, `"content":"inner","titles":"both"`, 1)
	terminal(t, "n\n")
	_, _, stderr = s.run(human, "publish", "event", "n")
	wantText(t, "a field named content", stderr, `+ content.content  "inner"`, `+ titles  "both"`)
}

// A 404 that names a wrong address is shown. It is not an older server.
func TestAWrongWorkspaceIsNamedAndNothingIsSent(t *testing.T) {
	for _, tail := range [][]string{{"event", "havlys"}, {"event", "havlys", "--review"}} {
		s := newReviewServer(t)
		s.status = 404
		terminal(t, "y\n")
		code, stdout, stderr := s.run(human, "publish", tail...)
		if code != exitNotFound || s.paths() != "publish-review/production" {
			t.Errorf("%v: exit %d, requests %s", tail, code, s.paths())
		}
		wantText(t, "the server's message", stdout+stderr, `workspace "acme" not found`)
		if strings.Contains(stdout+stderr, "before reviews") {
			t.Errorf("%v blames an older server:\n%s", tail, stdout+stderr)
		}
	}
}

func TestReviewAsYAML(t *testing.T) {
	s := newReviewServer(t)
	code, stdout, _ := s.run(globals{output: "yaml", outputSet: true}, "publish", "event", "havlys", "--review")
	if code != exitOK {
		t.Fatalf("exit %d", code)
	}
	wantText(t, "yaml", stdout, "type: event", "id: havlys", "review: ")
}

func TestDryRunShowsNoSignedReview(t *testing.T) {
	s := newReviewServer(t)
	file := filepath.Join(t.TempDir(), "review.json")
	if err := os.WriteFile(file, []byte(s.review), 0o600); err != nil {
		t.Fatal(err)
	}
	g := globals{dryRun: true}
	_, stdout, stderr := s.run(g, "publish", "event", "havlys", "--confirm-review", file)
	wantText(t, "the publish", stdout+stderr, "/v1/data/mutate/", "publishApproval", "****")
	if strings.Contains(stdout+stderr, signedReview) {
		t.Errorf("the signed review is printed:\n%s", stdout+stderr)
	}
	_, stdout, stderr = s.run(g, "publish", "event", "havlys", "--review")
	wantText(t, "the review", stdout+stderr, "/v1/data/publish-review/")
	if strings.Contains(stdout+stderr, "/v1/data/mutate/") || len(s.sent) != 0 {
		t.Errorf("sent %d request(s):\n%s", len(s.sent), stdout+stderr)
	}
}

// echo y | bp doc publish: no person read anything, so nothing is published.
func TestAPipedYesIsNotAPerson(t *testing.T) {
	s := newReviewServer(t)
	in, tty := destroyStdin, destroyStdinIsTTY
	destroyStdin, destroyStdinIsTTY = strings.NewReader("y\n"), func(io.Reader) bool { return false }
	defer func() { destroyStdin, destroyStdinIsTTY = in, tty }()
	if code, _, _ := s.run(human, "publish", "event", "havlys"); code != exitConflict || s.paths() != "mutate/production" {
		t.Errorf("exit %d, requests %s, want the server's 428", code, s.paths())
	}
}

func TestMCPNeverCutsAReview(t *testing.T) {
	s := newReviewServer(t)
	cs := newBridgeSession(t, globals{yes: true}, s.ctx, s.m)
	call := func(args map[string]any) (string, bool) {
		args["type"], args["id"] = "event", "havlys"
		res, err := cs.CallTool(context.Background(), &mcp.CallToolParams{Name: "bp_doc_publish", Arguments: args})
		if err != nil {
			t.Fatal(err)
		}
		return res.Content[0].(*mcp.TextContent).Text, res.IsError
	}
	good := s.review
	s.review = strings.Replace(good, `"result":{`, `"result":{"long":"`+strings.Repeat("x", mcpToolResultMaxBytes)+`",`, 1)
	text, isErr := call(map[string]any{"review": true})
	if !isErr || len(text) > 1000 || strings.Contains(text, signedReview) {
		t.Errorf("error=%v, %d bytes", isErr, len(text))
	}
	wantText(t, "too large", text, "never cut", "bp doc publish event havlys")
	for _, bad := range []string{`{"ok":true}`, strings.Replace(good, `"havlys"`, `"other"`, 1)} {
		s.review = bad
		if text, isErr := call(map[string]any{"review": true}); !isErr {
			t.Errorf("%s passed as a review", text)
		}
	}
	if text, isErr := call(map[string]any{"confirm_review": 7}); !isErr || !strings.Contains(text, "must be") {
		t.Errorf("a number was taken as a review: %s", text)
	}
}

func TestDocScheduleNeedsTheSameReview(t *testing.T) {
	s := newReviewServer(t)
	terminal(t, "y\n")
	code, _, stderr := s.run(globals{}, "schedule", "event", "havlys", "2030-06-10T12:00:00Z")
	if code != exitOK || s.paths() != "publish-review/production schedules/production" {
		t.Fatalf("exit %d, requests %s\n%s", code, s.paths(), stderr)
	}
	wantText(t, "the question", stderr, "Schedule exactly this on")
	body := s.sent[1].body
	if body["publishAt"] != "2030-06-10T12:00:00Z" || body["publishApproval"].(map[string]any)["confirm"] != true {
		t.Errorf("schedule request = %v", body)
	}
	s = newReviewServer(t)
	_, stdout, _ := s.run(globals{output: "json", outputSet: true}, "schedule", "event", "havlys", "2030-06-10T12:00:00Z")
	wantText(t, "without a review", stdout, "Nothing was scheduled", "2030-06-10T12:00:00Z --confirm-review review.json")
}

// The review a person reads with --review names the next step and is text.
func TestReviewAsText(t *testing.T) {
	s := newReviewServer(t)
	code, stdout, _ := s.run(human, "publish", "event", "havlys", "--review")
	if code != exitOK || s.paths() != "publish-review/production" {
		t.Fatalf("exit %d, requests %s", code, s.paths())
	}
	wantText(t, "--review", stdout, "~ venue", "- price  120", "Nothing was published. To go on, run `bp doc publish event havlys`.")
	if strings.Contains(stdout, signedReview) {
		t.Error("the signed review was printed as text")
	}
}

func TestOnlyPublishAndScheduleTakeTheReviewFlags(t *testing.T) {
	s := newReviewServer(t)
	if code, _, _ := s.run(human, "unpublish", "event", "havlys", "--review"); code != exitUsage || len(s.sent) != 0 {
		t.Errorf("unpublish --review: exit %d, requests %s", code, s.paths())
	}
	h := apiError{code: "publish_approval_required", serverHint: "Show the full publish review and ask the publisher to confirm."}.hint()
	wantText(t, "another command's 428", h, "bp doc publish <type> <id>", "--yes does not do that")
}

func TestMCPPublishTakesTwoCalls(t *testing.T) {
	s := newReviewServer(t)
	cs := newBridgeSession(t, globals{yes: true}, s.ctx, s.m)
	call := func(args map[string]any) (string, bool) {
		args["type"], args["id"] = "event", "havlys"
		res, err := cs.CallTool(context.Background(), &mcp.CallToolParams{Name: "bp_doc_publish", Arguments: args})
		if err != nil {
			t.Fatal(err)
		}
		return res.Content[0].(*mcp.TextContent).Text, res.IsError
	}
	text, isErr := call(map[string]any{})
	if !isErr {
		t.Error("a publish without a review did not fail")
	}
	wantText(t, "without a review", text, "Nothing was published", "review: true", "confirm_review")
	if text, isErr = call(map[string]any{"review": true}); isErr {
		t.Fatalf("review: %s", text)
	}
	r, err := parsePublishReview([]byte(text))
	if err != nil {
		t.Fatalf("step 1 did not return the whole review: %v", err)
	}
	if text, isErr = call(map[string]any{"confirm_review": r.Review}); isErr {
		t.Fatalf("confirm: %s", text)
	}
	if got := s.paths(); got != "mutate/production publish-review/production mutate/production" {
		t.Errorf("requests: %s", got)
	}
	s.stale = true
	text, isErr = call(map[string]any{"confirm_review": r.Review})
	if !isErr {
		t.Error("a stale review did not fail")
	}
	wantText(t, "stale", text, "do not confirm it for them")
	schema, _ := json.Marshal(listAllTools(t, cs)["bp_doc_unpublish"].InputSchema)
	if strings.Contains(string(schema), "confirm_review") {
		t.Error("unpublish offers a review")
	}
}

// One digit apart, and past what a float64 can tell apart.
const bigNumberReview = `{"id":"havlys","type":"event","review":"` + signedReview + `",
 "before":{"title":"Havlys","content":{"code":9007199254740992,"note":"Jazz"}},
 "result":{"title":"Havlys","content":{"code":9007199254740993,"note":"Ja\u200bzz \udb40\udc41"}}}`

func TestReviewForAProgramKeepsEveryDigitAndShowsHiddenCharacters(t *testing.T) {
	for _, as := range []string{"json", "yaml"} {
		s := newReviewServer(t)
		s.review = bigNumberReview
		code, stdout, _ := s.run(globals{output: as, outputSet: true}, "publish", "event", "havlys", "--review")
		if code != exitOK {
			t.Fatalf("%s: exit %d", as, code)
		}
		wantText(t, as, stdout, "9007199254740992", "9007199254740993", `Ja\u200bzz \udb40\udc41`)
		if strings.ContainsAny(stdout, "\u200b\U000e0041") {
			t.Errorf("%s holds a character nobody can see:\n%q", as, stdout)
		}
		if as == "json" {
			var v struct {
				Result struct{ Content struct{ Note string } }
			}
			if err := json.Unmarshal([]byte(stdout), &v); err != nil || v.Result.Content.Note != "Ja\u200bzz \U000e0041" {
				t.Errorf("read back: %q, %v", v.Result.Content.Note, err)
			}
			if _, err := readFetchedReview([]byte(stdout), publishTarget{id: "havlys", typ: "event"}); err != nil {
				t.Errorf("--confirm-review cannot read what --review wrote: %v", err)
			}
		}
	}
}

// Without a review to show, a production server still asks before it writes.
func TestAnOlderProductionServerStillAsks(t *testing.T) {
	s := newReviewServer(t)
	s.old = true
	s.m.Server.Name = "production"
	terminal(t, "y\n")
	code, _, stderr := s.run(human, "publish", "event", "havlys")
	if code != exitUsage || strings.Contains(s.paths(), "mutate/") {
		t.Errorf("exit %d, requests %s\n%s", code, s.paths(), stderr)
	}
	wantText(t, "stderr", stderr, "prod write not confirmed")
	s.sent = nil
	if code, _, stderr := s.run(globals{output: "minimal", outputSet: true, yes: true}, "publish", "event", "havlys"); code != exitOK || !strings.Contains(s.paths(), "mutate/production") {
		t.Errorf("with --yes: exit %d, requests %s\n%s", code, s.paths(), stderr)
	}
}

// The key belongs to the publish: on the review it would make the publish a repeat.
func TestTheReviewRequestCarriesNoIdempotencyKey(t *testing.T) {
	s := newReviewServer(t)
	req := &manifestRequest{url: "http://x/v1/data/mutate/production", headers: map[string]string{"idempotency-key": "k1", "Authorization": "Bearer t"}}
	cmd, _ := s.m.Tree().Lookup("doc", "publish")
	_, headers, _, err := publishReviewRequest(req, publishTarget{cmd: *cmd, id: "havlys", typ: "event"})
	if err != nil {
		t.Fatal(err)
	}
	for k := range headers {
		if strings.EqualFold(k, "Idempotency-Key") {
			t.Errorf("the review request carries %s", k)
		}
	}
	if headers["Authorization"] != "Bearer t" {
		t.Errorf("headers = %v", headers)
	}
}
