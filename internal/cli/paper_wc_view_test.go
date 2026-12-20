package cli

// The view fingerprint: pull keeps x-bpml-view with the anchor, push sends it
// back as bpmlView, and an applied push stores the fingerprint the server
// answers. A copy pulled from a server without it sends none.

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func pullEditPush(t *testing.T, fake *fakePaperServer) string {
	t.Helper()
	srv := httptest.NewServer(fake.handler())
	t.Cleanup(srv.Close)
	dir, g := paperTestEnv(t, srv.URL)

	var so, se bytes.Buffer
	out := newWriter(&so, &se)
	if code := runPaper(out, g, []string{"pull", "p1"}); code != exitOK {
		t.Fatalf("pull exit = %d; stderr=%s", code, se.String())
	}

	local := filepath.Join(dir, "p1.bpml")
	raw, _ := os.ReadFile(local)
	if err := os.WriteFile(local, []byte(strings.Replace(string(raw), "hello", "hello edited", 1)), 0o644); err != nil {
		t.Fatal(err)
	}
	if code := runPaper(out, g, []string{"push", "p1"}); code != exitOK {
		t.Fatalf("push exit = %d; stderr=%s", code, se.String())
	}
	return dir
}

const viewTestBpml = "<paper slug=\"p1\" title=\"T\">\n  <p id=\"a\">hello</p>\n</paper>\n"

func TestPaperPushSendsTheViewItPulledAndKeepsTheAnsweredOne(t *testing.T) {
	fake := &fakePaperServer{rev: "7", view: "v1", nextView: "v2", bpml: viewTestBpml}
	dir := pullEditPush(t, fake)

	if !fake.sentView || fake.lastView != "v1" {
		t.Fatalf("push sent bpmlView=%q (sent=%v), want the pulled v1", fake.lastView, fake.sentView)
	}
	st, err := loadPaperWCState(dir)
	if err != nil {
		t.Fatal(err)
	}
	if got := st.Papers["p1"].View; got != "v2" {
		t.Fatalf("anchor view after push = %q, want the answered v2", got)
	}
}

func TestPaperPushFromAPullWithoutAViewSendsNone(t *testing.T) {
	fake := &fakePaperServer{rev: "7", bpml: viewTestBpml}
	pullEditPush(t, fake)

	if fake.sentView {
		t.Fatalf("push sent bpmlView=%q from a copy pulled without one", fake.lastView)
	}
}

func TestPaperPushCheckUsesPulledViewAndLeavesAnchorAlone(t *testing.T) {
	for _, tc := range []struct {
		name, view, verdict string
		want                int
	}{
		{"current", "v1", `{"valid":true,"violations":[]}`, exitOK},
		{"missing", "", `{"valid":false,"violations":[{"code":"precondition_failed","message":"pull again"}]}`, exitGeneric},
		{"stale", "old", `{"valid":false,"violations":[{"code":"precondition_failed","message":"pull again"}]}`, exitGeneric},
	} {
		t.Run(tc.name, func(t *testing.T) {
			paper := &fakePaperServer{rev: "7", view: tc.view, bpml: viewTestBpml}
			check := &fakeValidateServer{verdict: tc.verdict}
			mux := http.NewServeMux()
			mux.Handle("/papers/", paper.handler())
			mux.Handle("/v1/plugins/bulldocs/papers/", check.handler())
			srv := httptest.NewServer(mux)
			defer srv.Close()
			dir, g := paperTestEnv(t, srv.URL)
			var so, se bytes.Buffer
			out := newWriter(&so, &se)
			if code := runPaper(out, g, []string{"pull", "p1"}); code != exitOK {
				t.Fatal(se.String())
			}
			anchor := readAnchor(t, dir, "p1")
			edited := strings.Replace(viewTestBpml, "hello", "replacement", 1)
			if err := os.WriteFile(paperWCFile(dir, "p1"), []byte(edited), 0o644); err != nil {
				t.Fatal(err)
			}
			if code := runPaper(out, g, []string{"push", "p1", "--check"}); code != tc.want {
				t.Fatalf("exit = %d, want %d: %s", code, tc.want, se.String())
			}
			var body map[string]string
			if err := json.Unmarshal([]byte(check.lastBody), &body); err != nil {
				t.Fatal(err)
			}
			if v, sent := body["bpmlView"]; v != tc.view || sent != (tc.view != "") || body["bpml"] != edited {
				t.Fatalf("validate sent %v, want edited copy with pulled view %q", body, tc.view)
			}
			if tc.want != exitOK && !strings.Contains(se.String(), "precondition_failed") {
				t.Fatalf("missing refusal: %s", se.String())
			}
			if check.syncCalls != 0 || readAnchor(t, dir, "p1") != anchor {
				t.Fatal("--check wrote to sync or changed the anchor")
			}
		})
	}
}

func TestPaperPushCheckSendsTargetForSluglessCopy(t *testing.T) {
	check := &fakeValidateServer{verdict: `{"valid":false,"violations":[{"code":"precondition_failed","message":"pull again"}]}`}
	srv := httptest.NewServer(check.handler())
	defer srv.Close()
	dir, g := paperTestEnv(t, srv.URL)
	var so, se bytes.Buffer
	out := newWriter(&so, &se)
	const copy = `<paper title="T"><p id="a">replacement</p></paper>`
	if err := os.WriteFile(paperWCFile(dir, "p1"), []byte(copy), 0o644); err != nil {
		t.Fatal(err)
	}
	if code := runPaper(out, g, []string{"push", "p1", "--check"}); code != exitGeneric {
		t.Fatalf("exit = %d, want a refusal: %s", code, se.String())
	}
	var body map[string]string
	if err := json.Unmarshal([]byte(check.lastBody), &body); err != nil {
		t.Fatalf("validate request: %v, stderr: %s", err, se.String())
	}
	if body["slug"] != "p1" || body["bpml"] != copy || check.syncCalls != 0 {
		t.Fatalf("want validation of slugless copy at p1, got %v and %d sync calls", body, check.syncCalls)
	}
}
