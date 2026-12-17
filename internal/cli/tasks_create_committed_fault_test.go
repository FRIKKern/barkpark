package cli

// task-dbee0d3a56ab4459. Since #26855 the server replays a 5xx for a write that
// COMMITTED, and marks it `Idempotency-Committed: true`. On the publish leg bp
// already knows the id, so a committed fault is a published task: print the
// receipt and exit 0, never "may have landed" (exit 9), never a discard.

import (
	"bytes"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// publishAnswer is one scripted answer to a publish attempt.
type publishAnswer struct {
	status    int
	committed bool // send Idempotency-Committed: true
	body      string
}

// committedPublishDoor accepts the create and answers every publish with a 500
// marked committed (or not, when committed is false). It records mutation kinds.
func committedPublishDoor(t *testing.T, committed bool) (*httptest.Server, func() []string) {
	t.Helper()
	return committedScriptDoor(t, publishAnswer{status: http.StatusInternalServerError, committed: committed, body: fault500})
}

// committedScriptDoor accepts the create and answers the Nth publish with
// script[N]; the last answer repeats. It records mutation kinds.
func committedScriptDoor(t *testing.T, script ...publishAnswer) (*httptest.Server, func() []string) {
	t.Helper()
	publishes := 0
	var mu sync.Mutex
	var kinds []string
	ts := httptest.NewServer(http.HandlerFunc(func(rw http.ResponseWriter, req *http.Request) {
		if strings.Contains(req.URL.Path, "/v1/data/query/") {
			_, _ = rw.Write([]byte(`{"result":{"documents":[{"_id":"tasks"}],"hasMore":false}}`))
			return
		}
		var body struct {
			Mutations []map[string]json.RawMessage `json:"mutations"`
		}
		_ = json.NewDecoder(req.Body).Decode(&body)
		kind := "other"
		if len(body.Mutations) > 0 {
			for k := range body.Mutations[0] {
				kind = k
			}
		}
		mu.Lock()
		kinds = append(kinds, kind)
		mu.Unlock()
		rw.Header().Set("Content-Type", "application/json")
		switch kind {
		case "create":
			_, _ = rw.Write([]byte(`{"results":[{"id":"drafts.task-950","document":{"_id":"drafts.task-950","_draft":true}}]}`))
		case "publish":
			mu.Lock()
			a := script[min(publishes, len(script)-1)]
			publishes++
			mu.Unlock()
			if a.committed {
				rw.Header().Set("Idempotency-Committed", "true")
			}
			rw.WriteHeader(a.status)
			_, _ = rw.Write([]byte(a.body))
		default:
			_, _ = rw.Write([]byte(`{"results":[{"id":"drafts.task-950","operation":"discardDraft"}]}`))
		}
	}))
	t.Cleanup(ts.Close)
	return ts, func() []string {
		mu.Lock()
		defer mu.Unlock()
		return append([]string(nil), kinds...)
	}
}

func runCommittedPublish(t *testing.T, committed bool, output string) (int, string, string, []string) {
	t.Helper()
	return runCommittedScript(t, output, publishAnswer{status: http.StatusInternalServerError, committed: committed, body: fault500})
}

func runCommittedScript(t *testing.T, output string, script ...publishAnswer) (int, string, string, []string) {
	t.Helper()
	noResendSleep(t)
	ts, kinds := committedScriptDoor(t, script...)
	var so, se bytes.Buffer
	w := &writer{stdout: &so, stderr: &se, output: output}
	ctx := manifest.Context{Server: ts.URL, Dataset: "production", Token: "tok"}
	code := runTaskCreate(w, globals{yes: true}, ctx, createArgs("A publish that committed and answered 500", "--publish"))
	return code, so.String(), se.String(), kinds()
}

func TestTaskCreatePublishCommittedFaultIsAPublishedReceipt(t *testing.T) {
	code, so, se, kinds := runCommittedPublish(t, true, "json")
	if code != exitOK {
		t.Fatalf("exit = %d, want exitOK (a committed publish landed)\nstdout=%s\nstderr=%s", code, so, se)
	}
	var receipt struct {
		ID      string `json:"id"`
		Status  string `json:"status"`
		OnBoard bool   `json:"on_board"`
	}
	if err := json.Unmarshal([]byte(so), &receipt); err != nil {
		t.Fatalf("stdout is not a receipt: %v\n%s", err, so)
	}
	if receipt.ID != "task-950" || receipt.Status != "published" || !receipt.OnBoard {
		t.Fatalf("receipt = %+v, want task-950 published on_board", receipt)
	}
	if sentDiscard(kinds) {
		t.Fatalf("discarded the draft of a publish that committed: %v", kinds)
	}
	if strings.Contains(se, "may have landed") {
		t.Fatalf("a committed publish is called may-have-landed:\n%s", se)
	}
}

func TestTaskCreatePublishCommittedFaultHumanSaysItLanded(t *testing.T) {
	code, so, se, _ := runCommittedPublish(t, true, "")
	if code != exitOK {
		t.Fatalf("exit = %d, want exitOK\nstdout=%s\nstderr=%s", code, so, se)
	}
	if !strings.Contains(so, "task-950") {
		t.Fatalf("the receipt does not name the id:\n%s", so)
	}
	if !strings.Contains(se, "COMMITTED") {
		t.Fatalf("stderr does not say the publish committed despite the fault:\n%s", se)
	}
}

// Pin: a 5xx WITHOUT the header is still ambiguous, exactly as before.
func TestTaskCreatePublishUnmarkedFaultIsStillAmbiguous(t *testing.T) {
	code, _, se, kinds := runCommittedPublish(t, false, "json")
	if code != exitAmbiguous {
		t.Fatalf("exit = %d, want exitAmbiguous\nstderr=%s", code, se)
	}
	if sentDiscard(kinds) {
		t.Fatalf("discarded after an ambiguous publish: %v", kinds)
	}
}

func countKind(kinds []string, want string) int {
	n := 0
	for _, k := range kinds {
		if k == want {
			n++
		}
	}
	return n
}

const fault502 = `{"error":{"code":"bad_gateway","message":"upstream gone"}}`

// task-4f5bd0d01b878d81 (2). The publish committed and said so on its first
// answer; the two resends met a proxy 502 that carries no header. The commit
// is a fact about the key, not about the last answer: published, exit 0.
func TestTaskCreatePublishCommittedFaultSurvivesLaterBareFaults(t *testing.T) {
	code, so, se, kinds := runCommittedScript(t, "json",
		publishAnswer{status: http.StatusInternalServerError, committed: true, body: fault500},
		publishAnswer{status: http.StatusBadGateway, body: fault502},
	)
	if n := countKind(kinds, "publish"); n != createResendAttempts {
		t.Fatalf("publish attempts = %d, want %d (500 marked, then 502, 502): %v", n, createResendAttempts, kinds)
	}
	if code != exitOK {
		t.Fatalf("exit = %d, want exitOK (an earlier attempt said COMMITTED)\nstdout=%s\nstderr=%s", code, so, se)
	}
	var receipt struct {
		ID     string `json:"id"`
		Status string `json:"status"`
	}
	if err := json.Unmarshal([]byte(so), &receipt); err != nil {
		t.Fatalf("stdout is not a receipt: %v\n%s", err, so)
	}
	if receipt.ID != "task-950" || receipt.Status != "published" {
		t.Fatalf("receipt = %+v, want task-950 published", receipt)
	}
	if sentDiscard(kinds) {
		t.Fatalf("discarded the draft of a publish that committed: %v", kinds)
	}
}

// task-4f5bd0d01b878d81 (1). Only a 5xx can be a committed fault. A 4xx is the
// server refusing the write, so a header on it is ignored: still a refusal
// (draft discarded, exit generic), never a published receipt.
func TestTaskCreatePublish4xxCarryingCommittedIsStillARefusal(t *testing.T) {
	code, so, se, kinds := runCommittedScript(t, "json",
		publishAnswer{status: http.StatusUnprocessableEntity, committed: true, body: duplicateOfOther422},
	)
	if code == exitOK {
		t.Fatalf("a 4xx marked committed was printed as published\nstdout=%s\nstderr=%s", so, se)
	}
	if code != exitGeneric {
		t.Fatalf("exit = %d, want exitGeneric (a refusal)\nstdout=%s\nstderr=%s", code, so, se)
	}
	if !sentDiscard(kinds) {
		t.Fatalf("a refused publish kept its draft: %v", kinds)
	}
	if strings.Contains(se+so, "COMMITTED") {
		t.Fatalf("a 4xx is called committed:\nstdout=%s\nstderr=%s", so, se)
	}
}

// The unit seam under both. Each case is a sequence of attempts; want is
// whether committedFault holds for what sendMutationsIdempotentFull returns.
func TestSendMutationsIdempotentFullCommittedAcrossAttempts(t *testing.T) {
	noResendSleep(t)
	type att struct {
		status    int
		committed bool
		body      string
		err       error
	}
	lost := errors.New("connection reset")
	inUse := `{"error":{"code":"idempotency_key_in_use","message":"busy"}}`
	cases := []struct {
		name       string
		attempts   []att
		want       bool
		wantStatus int
	}{
		{"marked 500 then 502 502", []att{{500, true, fault500, nil}, {502, false, fault502, nil}, {502, false, fault502, nil}}, true, 500},
		{"502 then marked 500 then 502", []att{{502, false, fault502, nil}, {500, true, fault500, nil}, {502, false, fault502, nil}}, true, 500},
		{"marked 500 then 200 wins", []att{{500, true, fault500, nil}, {200, false, `{"results":[]}`, nil}}, false, 200},
		{"unmarked 500 x3", []att{{500, false, fault500, nil}, {500, false, fault500, nil}, {500, false, fault500, nil}}, false, 500},
		{"marked 409 in_use then 502 502", []att{{409, true, inUse, nil}, {502, false, fault502, nil}, {502, false, fault502, nil}}, false, 502},
		{"marked 4xx refusal", []att{{422, true, duplicateOfOther422, nil}}, false, 422},
		{"marked 500 then lost, lost", []att{{500, true, fault500, nil}, {0, false, "", lost}, {0, false, "", lost}}, true, 500},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			i := 0
			send := func(manifest.Context, []map[string]any, string) (int, []byte, http.Header, error) {
				a := tc.attempts[i]
				i++
				h := http.Header{}
				if a.committed {
					h.Set(idempotencyCommittedHeader, "true")
				}
				return a.status, []byte(a.body), h, a.err
			}
			status, _, header, attempts, err := sendMutationsIdempotentFull(send, manifest.Context{}, nil, "k")
			if err != nil {
				t.Fatalf("err = %v", err)
			}
			if attempts != len(tc.attempts) {
				t.Fatalf("attempts = %d, want %d", attempts, len(tc.attempts))
			}
			if got := committedFault(status, header); got != tc.want {
				t.Fatalf("committedFault = %v, want %v (status %d)", got, tc.want, status)
			}
			if status != tc.wantStatus {
				t.Fatalf("status = %d, want %d", status, tc.wantStatus)
			}
		})
	}
}

// task-4f5bd0d01b878d81 (3). bp reads Idempotency-Committed off a mutate
// answer, so the published spec declares it as a RESPONSE header there, not
// only inside the Idempotency-Key parameter's prose.
func TestOpenAPIDeclaresIdempotencyCommittedResponseHeader(t *testing.T) {
	raw, err := os.ReadFile(filepath.Join("..", "..", "docs", "openapi.json"))
	if err != nil {
		t.Fatal(err)
	}
	var spec struct {
		Paths map[string]map[string]struct {
			Responses map[string]struct {
				Headers map[string]json.RawMessage `json:"headers"`
			} `json:"responses"`
		} `json:"paths"`
	}
	if err := json.Unmarshal(raw, &spec); err != nil {
		t.Fatal(err)
	}
	for _, path := range []string{"/v1/data/mutate/{dataset}", "/w/{workspace_slug}/p/{project_slug}/v1/data/mutate/{dataset}"} {
		op, ok := spec.Paths[path]["post"]
		if !ok {
			t.Fatalf("no POST %s in docs/openapi.json", path)
		}
		found := false
		for status, resp := range op.Responses {
			if _, ok := resp.Headers[idempotencyCommittedHeader]; ok {
				if !strings.HasPrefix(status, "5") {
					t.Fatalf("POST %s declares %s on %s; only a 5xx carries it", path, idempotencyCommittedHeader, status)
				}
				found = true
			}
		}
		if !found {
			t.Fatalf("POST %s declares no %s response header", path, idempotencyCommittedHeader)
		}
	}
}
