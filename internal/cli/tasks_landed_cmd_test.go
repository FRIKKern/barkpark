package cli

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
)

// `bp task landed`'s ADDITIVE-MANIFEST CLAIM: declaring `task.landed` on the
// server is what makes the verb work, and the generic dispatch must reach the
// right method and path carrying every flag. A manifest whose path_template
// drifted from the route, or a wrapper that SWALLOWED a flag, reds here.
//
// THIS FILE USED TO OPEN "there is no tasks_landed_cmd.go, and that is the
// claim these tests defend." THERE IS ONE NOW (cch-w63), and the reasoning that
// sentence rested on is worth keeping because it is still right about what a
// wrapper may not do: `landed` adjudicates NOTHING client-side — merge-shaped,
// already-met, index-in-range are all server guards on the STORED row, and a
// CLI that second-guessed any of them from the flags it was typed would be the
// mistake `stamp`'s own comment records as measured-refuted.
//
// The wrapper does not do that. It adjudicates nothing; it RESOLVES one value
// no server can see and no caller can be trusted to type — the merge sha. This
// repo squash-merges, so a branch tip is `diverged` from main forever
// (compare/022dc4c44...main on PR #17098) while `mergeCommit.oid` is `ahead`
// (compare/29b6c3e66...main), and the sha an operator has on screen is the tip.
// tasks_landed_merge_commit_test.go covers that arm; the two tests BELOW are
// the original claim, unchanged, and they pass through the wrapper untouched
// because each either supplies `--commit` explicitly or names no `--pr` at all.
const minimalLandedManifest = `{
  "manifest_version": "test",
  "server": {"name": "test", "version": "0", "base_url": "http://example.invalid"},
  "auth_tier": "write",
  "nouns": [{"name": "task", "summary": "tasks"}],
  "commands": [
    {
      "id": "task.landed", "noun": "task", "verb": "landed", "summary": "landing mark",
      "http": {"method": "POST", "path_template": "/v1/tasks/:doc_id/landed"},
      "auth_tier": "write",
      "args": [
        {"name": "doc_id", "required": true, "type": "string", "summary": "id"}
      ],
      "flags": [
        {"name": "commit", "type": "string", "summary": "sha"},
        {"name": "pr", "type": "string", "summary": "pr"},
        {"name": "note", "type": "string", "summary": "sentence"},
        {"name": "criterion", "type": "int", "summary": "idx"},
        {"name": "files", "type": "string", "repeatable": true, "summary": "one changed path per occurrence"}
      ],
      "writes": true, "batch": false, "paginated": false, "dry_run": false,
      "default_output": "minimal"
    }
  ]
}`

// landedTestServer stands up a fake Barkpark that records the method, path and
// query of the landing POST it answers.
type landedCapture struct {
	mu     sync.Mutex
	method string
	path   string
	query  string
	body   string
	hits   int32
}

func landedTestServer(t *testing.T) *landedCapture {
	t.Helper()
	cap := &landedCapture{}

	backend := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if serveDevelopmentMeta(w, r) {
			return
		}
		if r.Method == http.MethodPost && strings.HasSuffix(r.URL.Path, "/landed") {
			atomic.AddInt32(&cap.hits, 1)
			cap.mu.Lock()
			raw, _ := io.ReadAll(r.Body)
			cap.method, cap.path, cap.query, cap.body = r.Method, r.URL.Path, r.URL.RawQuery, string(raw)
			cap.mu.Unlock()
			_, _ = w.Write([]byte(`{"ok":true,"doc":{"doc_id":"bp-task-x"}}`))
			return
		}
		http.NotFound(w, r)
	}))
	t.Cleanup(backend.Close)

	mf := filepath.Join(t.TempDir(), "manifest.json")
	if err := os.WriteFile(mf, []byte(minimalLandedManifest), 0o600); err != nil {
		t.Fatalf("write manifest: %v", err)
	}
	t.Setenv("BARKPARK_MANIFEST", mf)
	t.Setenv("BARKPARK_API_URL", backend.URL)
	t.Setenv("BARKPARK_API_TOKEN", "landed-stub")
	return cap
}

// THE ADDITIVE-MANIFEST CLAIM: declaring `task.landed` on the server is the
// entire CLI change. `bp task landed <id> --commit --pr --note --criterion`
// must reach POST /v1/tasks/<id>/landed with all four values on the wire, with
// no Go command file backing it.
func TestTaskLandedExecute_DispatchesThroughTheManifest(t *testing.T) {
	cap := landedTestServer(t)

	out, code := captureExecuteCode(t, []string{
		"task", "landed", "bp-task-x",
		"--commit", "a1b2c3d", "--pr", "14993",
		"--note", "PR #14993 merged to main", "--criterion", "6",
	})
	if code != exitOK {
		t.Fatalf("exit = %d, want exitOK (%d); out:\n%s", code, exitOK, out)
	}
	if n := atomic.LoadInt32(&cap.hits); n != 1 {
		t.Fatalf("landed POST fired %d times, want 1; out:\n%s", n, out)
	}

	cap.mu.Lock()
	method, path, query := cap.method, cap.path, cap.query
	cap.mu.Unlock()

	if method != http.MethodPost {
		t.Errorf("method = %s, want POST", method)
	}
	if path != "/v1/tasks/bp-task-x/landed" {
		t.Errorf("path = %q, want /v1/tasks/bp-task-x/landed", path)
	}
	for _, want := range []string{"commit=a1b2c3d", "pr=14993", "criterion=6"} {
		if !strings.Contains(query, want) {
			t.Errorf("query %q is missing %q — a flag was dropped on the way to the wire", query, want)
		}
	}
	if !strings.Contains(query, "note=") {
		t.Errorf("query %q carries no note — the note IS the criterion's evidence", query)
	}
}

// NO worker_id, NO observed_epoch — the absence is the feature, and it is
// declared, not merely tolerated. `landed` takes exactly ONE positional arg, so
// a caller who types the stamp/close shape (`<id> <worker> <epoch>`) is a usage
// error that SENDS NOTHING, rather than a POST that quietly drops two values.
// A manifest that grew the holder args back would red here.
func TestTaskLandedExecute_TakesNoWorkerOrEpoch(t *testing.T) {
	cap := landedTestServer(t)

	out, code := captureExecuteCode(t, []string{
		"task", "landed", "bp-task-x", "some-worker", "3", "--note", "merged to main",
	})
	if code == exitOK {
		t.Fatalf("the stamp/close positional shape must NOT be accepted; exit = %d, out:\n%s", code, out)
	}
	if n := atomic.LoadInt32(&cap.hits); n != 0 {
		t.Fatalf("landed POST fired %d times on a usage error; want 0 (nothing sent)", n)
	}
}

// ─── THE FILES MANIFEST ───────────────────────────────────────────────────────
//
// THE DEFECT THESE TWO TESTS CLOSE (task-074f50e46e4c926c). The server has
// stored `content.landed.files` since PR #17475 and NO caller could populate it:
// the Go client read only --pr and --commit, so every landing recorded the sha
// and left WHAT it changed to the --note PROSE. Measured on the row that shipped
// the server half, task-726717ba693eb424, whose own landing reads
//
//	"notes": ["PR #17475 landed on main as 3e873e6e5… (files: api/lib/…/landed.ex, …)"]
//	           ^ five paths, inside a sentence — and no "files" key at all
//
// which is the exact absent-vs-prose collapse the structured key exists to end:
// a later reader deciding whether a merge covers a row's criteria has to parse
// English, and the server's own overlap guard (409 landing_files_outside_row)
// has nothing to measure.
//
// WHAT MUST HOLD, AND WHERE EACH HALF LIVES:
//   - the manifest DECLARES `files` repeatable (api/lib/barkpark/plugins/tasks.ex)
//     — without the declaration splitArgs refuses `--files` as an unknown flag
//     and the invocation sends NOTHING;
//   - commandFlagBelongsInBody routes it to the JSON BODY (run.go), and buildBody
//     emits the whole slice — so it arrives as a LIST at every arity.
//
// Delete either half and one of these two tests reds naming the missing manifest.
func TestTaskLandedExecute_FilesManifestRidesTheBodyAsAList(t *testing.T) {
	cap := landedTestServer(t)

	out, code := captureExecuteCode(t, []string{
		"task", "landed", "bp-task-x",
		"--commit", "a1b2c3d", "--pr", "14993",
		"--note", "PR #14993 merged to main",
		"--files", "api/lib/barkpark/tasks/landed.ex",
		"--files", "internal/cli/tasks_landed_cmd.go",
	})
	if code != exitOK {
		t.Fatalf("exit = %d, want exitOK (%d) — --files must be a DECLARED flag on task.landed; without the manifest declaration splitArgs refuses it and the landing sends nothing. out:\n%s", code, exitOK, out)
	}

	cap.mu.Lock()
	body, query := cap.body, cap.query
	cap.mu.Unlock()

	var got map[string]any
	if err := json.Unmarshal([]byte(body), &got); err != nil {
		t.Fatalf("body %q is not JSON: %v", body, err)
	}
	files, ok := got["files"].([]any)
	if !ok {
		t.Fatalf("the POST body carries no files LIST (body = %s) — the changed-path manifest never left the client, so the landing records the sha and not what it changed", body)
	}
	if len(files) != 2 || files[0] != "api/lib/barkpark/tasks/landed.ex" || files[1] != "internal/cli/tasks_landed_cmd.go" {
		t.Fatalf("files = %v, want both paths in order; a landing manifest that drops or reorders paths is worse than none", files)
	}
	// The body is the point: on the request line a 40-path manifest meets the
	// measured ~9.9KB URI wall as an unattributable stream error.
	if strings.Contains(query, "files") {
		t.Errorf("query = %q still carries files — the manifest must ride the BODY, not the request line", query)
	}
}

// ARITY ONE IS THE TRAP. `files` rides as a JSON array even when exactly one
// path is given. The query-string spelling could not do this: applyQuery gives a
// repeated flag the bracket form `files[]=a&files[]=b` only from the SECOND
// occurrence, so a single `--files x` would have gone as the scalar `files=x`,
// Plug would decode the STRING "x", and Landed.check_files/1 refuses a non-list
// — a flag that worked at two paths and 400'd at one.
func TestTaskLandedExecute_OneFileIsStillAList(t *testing.T) {
	cap := landedTestServer(t)

	out, code := captureExecuteCode(t, []string{
		"task", "landed", "bp-task-x",
		"--commit", "a1b2c3d",
		"--files", "internal/cli/run.go",
	})
	if code != exitOK {
		t.Fatalf("exit = %d, want exitOK (%d); out:\n%s", code, exitOK, out)
	}

	cap.mu.Lock()
	body := cap.body
	cap.mu.Unlock()

	var got map[string]any
	if err := json.Unmarshal([]byte(body), &got); err != nil {
		t.Fatalf("body %q is not JSON: %v", body, err)
	}
	if _, isString := got["files"].(string); isString {
		t.Fatalf("a single --files went out as a STRING (body = %s); the server types files as a list and refuses this with a 400, so the flag would work at two paths and fail at one", body)
	}
	files, ok := got["files"].([]any)
	if !ok || len(files) != 1 || files[0] != "internal/cli/run.go" {
		t.Fatalf("files = %#v, want the one-element LIST [\"internal/cli/run.go\"] (body = %s)", got["files"], body)
	}
}
