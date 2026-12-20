package cli

import (
	"bytes"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// Captured by BarkparkWeb.Contract.SaveContractTest. Review the wire diff before repinning.
const saveContractSHA = "c3e8462e95a8b35a477e7b3b118d3b238bd56385fd3ecb653f24900f1c81206c"

type savePull struct{ Path, BPML, Rev, View string }

type saveExchange struct {
	Request struct {
		Method, Path string
		Body         map[string]any
	}
	Response struct {
		Status int
		Body   map[string]any
	}
}

func TestSaveContract(t *testing.T) {
	raw, err := os.ReadFile("../../api/test/fixtures/save_contract.json")
	if err != nil {
		t.Fatal(err)
	}
	if got := fmt.Sprintf("%x", sha256.Sum256(raw)); got != saveContractSHA {
		t.Fatalf("Core save contract changed: got %s, want %s", got, saveContractSHA)
	}
	var fixture struct {
		CLI struct {
			Pull                    savePull
			Check, WrongScope, Push saveExchange
		}
		CLIOps struct {
			Pull                     savePull
			MissingView, Stale, Save saveExchange
		}
		PatchCommand manifest.Command
	}
	if err := json.Unmarshal(raw, &fixture); err != nil {
		t.Fatal(err)
	}

	wc := fixture.CLI
	steps := []saveExchange{wc.Check, wc.WrongScope, wc.Push, fixture.CLIOps.MissingView, fixture.CLIOps.Stale, fixture.CLIOps.Save}
	pulls := []savePull{wc.Pull, fixture.CLIOps.Pull}
	var calls, reads atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == "GET" {
			n := int(reads.Add(1)) - 1
			if n >= len(pulls) || r.RequestURI != pulls[n].Path {
				t.Errorf("unexpected pull %d: %s", n, r.RequestURI)
				w.WriteHeader(http.StatusBadRequest)
				return
			}
			pull := pulls[n]
			w.Header().Set("X-Paper-Rev", pull.Rev)
			w.Header().Set("X-Bpml-View", pull.View)
			io.WriteString(w, pull.BPML)
			return
		}
		index := int(calls.Add(1))
		if index < 1 || index > len(steps) {
			t.Errorf("unexpected request %d: %s %s", index, r.Method, r.RequestURI)
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		step := steps[index-1]
		want := step.Request
		var got map[string]any
		if err := json.NewDecoder(r.Body).Decode(&got); err != nil {
			t.Errorf("decode request: %v", err)
		}
		if r.Method != want.Method || r.RequestURI != want.Path || r.Header.Get("Content-Type") != "application/json" || !reflect.DeepEqual(got, want.Body) {
			t.Errorf("save %d got %s %s %s %#v, want %s %s application/json %#v", index, r.Method, r.RequestURI, r.Header.Get("Content-Type"), got, want.Method, want.Path, want.Body)
		}
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(step.Response.Status)
		if err := json.NewEncoder(w).Encode(step.Response.Body); err != nil {
			t.Error(err)
		}
	}))
	defer server.Close()
	dir, g := paperTestEnv(t, server.URL)
	g.workspace, g.project = "default", "default"
	g.token = "synthetic"
	var stderr bytes.Buffer
	out := newWriter(io.Discard, &stderr)
	paper := func(want int, args ...string) {
		t.Helper()
		stderr.Reset()
		if code := runPaper(out, g, args); code != want {
			t.Fatalf("paper %v exit %d, want %d: %s", args, code, want, stderr.String())
		}
	}
	anchor := func(rev, view string) {
		t.Helper()
		state, err := loadPaperWCState(dir)
		if err != nil {
			t.Fatal(err)
		}
		got := state.Papers["copy"]
		if got.Rev != rev || got.View != view {
			t.Fatalf("anchor %q/%q, want %q/%q", got.Rev, got.View, rev, view)
		}
	}

	paper(exitOK, "pull", "copy")
	local := filepath.Join(dir, "copy.bpml")
	source, err := os.ReadFile(local)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(local, bytes.Replace(source, []byte("Before"), []byte("After"), 1), 0600); err != nil {
		t.Fatal(err)
	}
	paper(exitOK, "push", "copy", "--check")
	anchor(wc.Pull.Rev, wc.Pull.View)
	paper(exitGeneric, "push", "copy")
	if !strings.Contains(stderr.String(), "paper_not_in_scope (409)") {
		t.Fatalf("lost Core error: %s", stderr.String())
	}
	anchor(wc.Pull.Rev, wc.Pull.View)
	paper(exitOK, "push", "copy")
	receipt := wc.Push.Response.Body
	anchor(receipt["rev"].(string), receipt["bpmlView"].(string))

	// The manifest patch command takes the read's fingerprint in --file.
	// Its --if-rev flag supplies the separate revision guard.
	paper(exitOK, "pull", "cli-ops")
	state, err := loadPaperWCState(dir)
	if err != nil {
		t.Fatal(err)
	}
	base := state.Papers["cli-ops"]
	ops := `[
		{"op":"replace-block","id":"p1","block":{"id":"p1","type":"paragraph","content":[{"type":"text","value":"After"}]}},
		{"op":"remove-block","id":"p2"}
	]`
	withView := fmt.Sprintf(`{"bpmlView":%q,"ops":%s}`, base.View, ops)
	path := filepath.Join(dir, "ops.json")
	cmd := fixture.PatchCommand
	m := &manifest.Manifest{Commands: []manifest.Command{cmd}}
	g.yes = true
	for _, tc := range []struct {
		rev, input string
		wantExit   int
	}{
		{base.Rev, `{"ops":` + ops + `}`, exitConflict},
		{"6", withView, exitConflict},
		{base.Rev, withView, exitOK},
	} {
		if err := os.WriteFile(path, []byte(tc.input), 0600); err != nil {
			t.Fatal(err)
		}
		stderr.Reset()
		code := runCommand(out, g, resolveContext(g), m, cmd, []string{"cli-ops", "--file", path, "--if-rev", tc.rev})
		if code != tc.wantExit || (code == exitConflict && !strings.Contains(stderr.String(), "precondition_failed")) {
			t.Fatalf("patch --if-rev %s exit %d, want %d: %s", tc.rev, code, tc.wantExit, stderr.String())
		}
	}
	if n, m := int(reads.Load()), int(calls.Load()); n != len(pulls) || m != len(steps) {
		t.Fatalf("got %d pulls and %d posts, want %d and %d", n, m, len(pulls), len(steps))
	}
}
