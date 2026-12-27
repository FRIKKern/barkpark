package cli

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// destroyManifestJSON is the four-verb slice of the LIVE manifest this gate
// covers, copied field-for-field from what guerrilla.barkpark.cloud serves at
// GET /v1/capabilities (token.ls / token.revoke / workspace.member-ls /
// workspace.member-rm). Both destroy verbs carry the real scoped_prefix, so the
// URLs the fake server sees are the URLs the CLI sends.
const destroyManifestJSON = `{
  "manifest_version": "1",
  "etag": "test",
  "server": {"name": "test", "base_url": "http://replaced"},
  "nouns": [
    {"name": "token", "summary": "Tokens."},
    {"name": "workspace", "summary": "Tenancy."},
    {"name": "access", "summary": "Airdrop grants."},
    {"name": "ticket-key", "summary": "Ticket keys."},
    {"name": "dataset", "summary": "Datasets."}
  ],
  "commands": [
    {"id":"token.ls","noun":"token","verb":"ls","summary":"Token inventory.",
     "http":{"method":"GET","path_template":"/v1/tokens"},
     "auth_tier":"scoped_admin","args":[],"flags":[],
     "writes":false,"batch":false,"paginated":false,"dry_run":false,
     "default_output":"table","scoped_prefix":"/w/:workspace_slug/p/:project_slug"},
    {"id":"token.revoke","noun":"token","verb":"revoke","summary":"Revoke a token.",
     "http":{"method":"DELETE","path_template":"/v1/tokens/:id"},
     "auth_tier":"scoped_admin",
     "args":[{"name":"id","required":true,"type":"string","summary":"Token id."}],
     "flags":[],"writes":true,"batch":false,"paginated":false,"dry_run":false,
     "default_output":"minimal","scoped_prefix":"/w/:workspace_slug/p/:project_slug"},
    {"id":"workspace.member-ls","noun":"workspace","verb":"member-ls","summary":"Roster.",
     "http":{"method":"GET","path_template":"/v1/members"},
     "auth_tier":"scoped_admin","args":[],"flags":[],
     "writes":false,"batch":false,"paginated":false,"dry_run":false,
     "default_output":"table","scoped_prefix":"/w/:workspace_slug/p/:project_slug"},
    {"id":"workspace.member-rm","noun":"workspace","verb":"member-rm","summary":"Remove a seat.",
     "http":{"method":"DELETE","path_template":"/v1/members/:principal_ref"},
     "auth_tier":"scoped_admin",
     "args":[{"name":"principal_ref","required":true,"type":"string","summary":"E-mail or id."}],
     "flags":[],"writes":true,"batch":false,"paginated":false,"dry_run":false,
     "default_output":"minimal","scoped_prefix":"/w/:workspace_slug/p/:project_slug"},
    {"id":"access.show","noun":"access","verb":"show","summary":"Read one airdrop grant.",
     "http":{"method":"GET","path_template":"/v1/access/:id"},
     "auth_tier":"read",
     "args":[{"name":"id","required":true,"type":"string","summary":"Grant id."}],
     "flags":[],"writes":false,"batch":false,"paginated":false,"dry_run":false,
     "default_output":"json"},
    {"id":"access.revoke","noun":"access","verb":"revoke","summary":"Revoke an airdrop grant by id (idempotent; grantor or admin).",
     "http":{"method":"DELETE","path_template":"/v1/access/:id"},
     "auth_tier":"scoped_admin",
     "args":[{"name":"id","required":true,"type":"string","summary":"Grant id."}],
     "flags":[],"writes":true,"batch":false,"paginated":false,"dry_run":false,
     "default_output":"minimal"},
    {"id":"workspace.dataset-ls","noun":"workspace","verb":"dataset-ls","summary":"List datasets.",
     "http":{"method":"GET","path_template":"/api/workspaces/:workspace_slug/projects/:project_slug/datasets"},
     "auth_tier":"read","args":[],"flags":[],
     "writes":false,"batch":false,"paginated":false,"dry_run":false,
     "default_output":"table"},
    {"id":"dataset.delete","noun":"dataset","verb":"delete","summary":"Delete a dataset.",
     "http":{"method":"DELETE","path_template":"/v1/datasets/:dataset"},
     "auth_tier":"scoped_admin",
     "args":[{"name":"dataset","required":true,"type":"string","summary":"Dataset slug."}],
     "flags":[],"writes":true,"batch":false,"paginated":false,"dry_run":false,
     "default_output":"json","scoped_prefix":"/w/:workspace_slug/p/:project_slug"},
    {"id":"dataset.empty","noun":"dataset","verb":"empty","summary":"Empty a dataset.",
     "http":{"method":"POST","path_template":"/v1/datasets/:dataset/empty"},
     "auth_tier":"scoped_admin",
     "args":[{"name":"dataset","required":true,"type":"string","summary":"Dataset slug."}],
     "flags":[{"name":"confirm-production","type":"string","summary":"The dataset's name again."}],
     "writes":true,"batch":false,"paginated":false,"dry_run":false,
     "default_output":"json","scoped_prefix":"/w/:workspace_slug/p/:project_slug"},
    {"id":"ticket-key.ls","noun":"ticket-key","verb":"ls","summary":"List ticket keys.",
     "http":{"method":"GET","path_template":"/v1/plugins/tickets/keys"},
     "auth_tier":"admin","args":[],"flags":[],
     "writes":false,"batch":false,"paginated":false,"dry_run":false,
     "default_output":"table"},
    {"id":"ticket-key.revoke","noun":"ticket-key","verb":"revoke","summary":"Revoke a key (indistinguishable from missing = 401 on use).",
     "http":{"method":"DELETE","path_template":"/v1/plugins/tickets/keys/:id"},
     "auth_tier":"admin",
     "args":[{"name":"id","required":true,"type":"string","summary":"Key id."}],
     "flags":[],"writes":true,"batch":false,"paginated":false,"dry_run":false,
     "default_output":"minimal"}
  ]
}`

// destroyHarness stands up a fake instance and the parsed manifest pointed at
// it, and records every request path+method the CLI actually sends — the only
// way to prove the DELETE was withheld rather than merely unrendered.
type destroyHarness struct {
	t        *testing.T
	server   *httptest.Server
	m        *manifest.Manifest
	ctx      manifest.Context
	seen     []string
	tokens   string // JSON body served for GET .../v1/tokens
	members  string // JSON body served for GET .../v1/members
	status   int    // status for the inventory GETs (0 -> 200)
	deletes  []int  // statuses the next DELETEs answer, in order (then 200)
	queries  []string
	accepted string // JSON body the 202s carry ("" -> names ds-1)
}

func newDestroyHarness(t *testing.T) *destroyHarness {
	t.Helper()
	h := &destroyHarness{
		t:       t,
		tokens:  `{"tokens":[{"id":"ac8ff595-deff-4c51-b251-0d05e8414184","label":"ci-deploy","kind":"api","permissions":["read","write"],"dataset":"production","role":"admin","revoked_at":null,"expires_at":null}]}`,
		members: `{"members":[{"identity":"pelle@jarl.no","principal_type":"user","role":"owner"}]}`,
	}
	h.server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if serveDevelopmentMeta(w, r) {
			return
		}
		h.seen = append(h.seen, r.Method+" "+r.URL.Path)
		emptyPost := r.Method == http.MethodPost && strings.HasSuffix(r.URL.Path, "/empty")
		if r.Method == http.MethodDelete || emptyPost {
			h.queries = append(h.queries, r.URL.RawQuery)
		}
		status := h.status
		if status == 0 {
			status = http.StatusOK
		}
		w.Header().Set("Content-Type", "application/json")
		switch {
		case r.Method == http.MethodGet && strings.HasSuffix(r.URL.Path, "/v1/tokens"):
			w.WriteHeader(status)
			_, _ = w.Write([]byte(h.tokens))
		case r.Method == http.MethodGet && strings.HasSuffix(r.URL.Path, "/v1/members"):
			w.WriteHeader(status)
			_, _ = w.Write([]byte(h.members))
		case r.Method == http.MethodGet && r.URL.Path == "/v1/access/"+testGrantID:
			w.WriteHeader(status)
			_, _ = w.Write([]byte(testGrantBody))
		case r.Method == http.MethodGet && r.URL.Path == "/api/workspaces/acme/projects/site/datasets":
			w.WriteHeader(status)
			_, _ = w.Write([]byte(testDatasetsBody))
		case r.Method == http.MethodGet && r.URL.Path == "/v1/plugins/tickets/keys":
			w.WriteHeader(status)
			_, _ = w.Write([]byte(testTicketKeysBody))
		case (r.Method == http.MethodDelete || emptyPost) && len(h.deletes) > 0:
			code := h.deletes[0]
			h.deletes = h.deletes[1:]
			body := h.accepted
			if body == "" {
				body = `{"deleting":true,"dataset":"j10-20261029","dataset_id":"ds-1"}`
			}
			w.WriteHeader(code)
			_, _ = w.Write([]byte(body))
		default:
			w.WriteHeader(http.StatusOK)
			_, _ = w.Write([]byte(`{"revoked":{"id":"ac8ff595-deff-4c51-b251-0d05e8414184"}}`))
		}
	}))
	t.Cleanup(h.server.Close)

	body := strings.Replace(destroyManifestJSON, "http://replaced", h.server.URL, 1)
	m, err := manifest.Parse([]byte(body))
	if err != nil {
		t.Fatalf("parse fixture manifest: %v", err)
	}
	h.m = m
	// The operator STATED this scope (-w acme -p site). Spelling that out is not
	// ceremony: false is the fail-closed zero value, so a Context literal that
	// omits these reads as "scope never stated" and every destroy below refuses.
	// See TestDestroyRefusesAmbientScope, which is that case on purpose.
	h.ctx = manifest.Context{
		Server:            h.server.URL,
		Token:             "tok",
		Workspace:         "acme",
		Project:           "site",
		Dataset:           "production",
		Output:            "json",
		WorkspaceExplicit: true,
		ProjectExplicit:   true,
	}
	return h
}

func (h *destroyHarness) lookup(noun, verb string) manifest.Command {
	h.t.Helper()
	cmd, ok := h.m.Tree().Lookup(noun, verb)
	if !ok {
		h.t.Fatalf("fixture manifest has no %s %s", noun, verb)
	}
	return *cmd
}

// sent reports whether the harness saw the given "METHOD /path" request.
func (h *destroyHarness) sent(want string) bool {
	for _, got := range h.seen {
		if got == want {
			return true
		}
	}
	return false
}

// runDestroy drives the real runCommand — the whole guarded path, not
// confirmDestroy in isolation — so a future edit that moves or drops the gate
// call site reds these tests instead of passing on a bypassed helper.
func (h *destroyHarness) runDestroy(g globals, noun, verb string, tail ...string) (code int, stdout, stderr string) {
	h.t.Helper()
	var so, se bytes.Buffer
	w := newWriter(&so, &se)
	w.applyGlobals(g)
	code = runCommand(w, g, h.ctx, h.m, h.lookup(noun, verb), tail)
	return code, so.String(), se.String()
}

// forceNonTTY pins the non-interactive shape — which is what `go test` already
// has (stdin is /dev/null) and, more to the point, what every CI script has.
// Pinning it explicitly keeps the test honest on a runner that holds a terminal.
func forceNonTTY(t *testing.T) {
	t.Helper()
	prev := destroyStdinIsTTY
	destroyStdinIsTTY = func(io.Reader) bool { return false }
	t.Cleanup(func() { destroyStdinIsTTY = prev })
}

func forceTTYAnswer(t *testing.T, answer string) {
	t.Helper()
	prevTTY, prevIn := destroyStdinIsTTY, destroyStdin
	destroyStdinIsTTY = func(io.Reader) bool { return true }
	destroyStdin = strings.NewReader(answer)
	t.Cleanup(func() { destroyStdinIsTTY, destroyStdin = prevTTY, prevIn })
}

// THE DEFECT. Before this gate, `bp token revoke <id>` against a non-prod
// target sent the DELETE with no prompt, no --yes, and no word about which
// credential was dying. The prod write-guard could not catch it: it is keyed on
// the target being prod, and this harness is 127.0.0.1.
func TestTokenRevokeNonTTYWithoutYesSendsNothing(t *testing.T) {
	h := newDestroyHarness(t)
	forceNonTTY(t)

	code, _, stderr := h.runDestroy(globals{}, "token", "revoke", "ac8ff595-deff-4c51-b251-0d05e8414184")

	if code == exitOK {
		t.Errorf("exit = %d (ok) — an unconfirmed credential destroy must not succeed", code)
	}
	if h.sent("DELETE /w/acme/p/site/v1/tokens/ac8ff595-deff-4c51-b251-0d05e8414184") {
		t.Error("the DELETE was sent without confirmation — the gate did not hold")
	}
	if !strings.Contains(stderr, "--yes") {
		t.Errorf("refusal never names the flag that unblocks it:\n%s", stderr)
	}
}

// The preview is the whole point: an operator must not be asked to approve a
// UUID they cannot see. Every identifying field the inventory carries has to
// reach stderr BEFORE the request goes out.
func TestTokenRevokePreviewNamesTheCredential(t *testing.T) {
	h := newDestroyHarness(t)
	forceNonTTY(t)

	_, stdout, stderr := h.runDestroy(globals{}, "token", "revoke", "ac8ff595-deff-4c51-b251-0d05e8414184")

	for _, want := range []string{"ci-deploy", "read,write", "production", "admin"} {
		if !strings.Contains(stderr, want) {
			t.Errorf("preview omits %q — the operator cannot see what dies:\n%s", want, stderr)
		}
	}
	// The preview is diagnostics, not the answer: stdout must stay parseable
	// for `bp token revoke … -o json | jq`.
	if strings.Contains(stdout, "ci-deploy") {
		t.Errorf("preview leaked onto stdout, which must stay machine-clean:\n%s", stdout)
	}
	if !h.sent("GET /w/acme/p/site/v1/tokens") {
		t.Errorf("preview never read the inventory; requests seen: %v", h.seen)
	}
}

// --yes proceeds AND still previews. A script that revokes deliberately still
// gets a record of what it destroyed — the guarantee must not evaporate off-TTY.
func TestTokenRevokeYesProceedsAndStillPreviews(t *testing.T) {
	h := newDestroyHarness(t)
	forceNonTTY(t)

	code, _, stderr := h.runDestroy(globals{yes: true}, "token", "revoke", "ac8ff595-deff-4c51-b251-0d05e8414184")

	if code != exitOK {
		t.Errorf("exit = %d with --yes, want %d", code, exitOK)
	}
	if !h.sent("DELETE /w/acme/p/site/v1/tokens/ac8ff595-deff-4c51-b251-0d05e8414184") {
		t.Errorf("--yes did not reach the API; requests seen: %v", h.seen)
	}
	if !strings.Contains(stderr, "ci-deploy") {
		t.Errorf("--yes silenced the preview — WHAT was destroyed went unrecorded:\n%s", stderr)
	}
}

// Interactive: anything but y/yes aborts, and NOTHING is sent.
func TestTokenRevokeInteractiveAnswers(t *testing.T) {
	cases := []struct {
		name       string
		answer     string
		wantSent   bool
		wantExitOK bool
	}{
		{name: "y", answer: "y\n", wantSent: true, wantExitOK: true},
		{name: "yes", answer: "yes\n", wantSent: true, wantExitOK: true},
		{name: "uppercase Y", answer: "Y\n", wantSent: true, wantExitOK: true},
		{name: "n", answer: "n\n", wantSent: false, wantExitOK: false},
		{name: "bare newline", answer: "\n", wantSent: false, wantExitOK: false},
		{name: "EOF", answer: "", wantSent: false, wantExitOK: false},
		// A near-miss must NOT count as consent.
		{name: "yeah", answer: "yeah\n", wantSent: false, wantExitOK: false},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			h := newDestroyHarness(t)
			forceTTYAnswer(t, tc.answer)

			code, _, _ := h.runDestroy(globals{}, "token", "revoke", "ac8ff595-deff-4c51-b251-0d05e8414184")

			gotSent := h.sent("DELETE /w/acme/p/site/v1/tokens/ac8ff595-deff-4c51-b251-0d05e8414184")
			if gotSent != tc.wantSent {
				t.Errorf("answer %q: DELETE sent = %v, want %v", tc.answer, gotSent, tc.wantSent)
			}
			if (code == exitOK) != tc.wantExitOK {
				t.Errorf("answer %q: exit = %d, wantOK = %v", tc.answer, code, tc.wantExitOK)
			}
		})
	}
}

// The seat destroy is gated on the same terms. Its arg is already readable, so
// what the preview owes the operator is the ROLE — removing an owner and
// removing a member are the same command line.
func TestMemberRmIsGatedAndNamesTheRole(t *testing.T) {
	h := newDestroyHarness(t)
	forceNonTTY(t)

	code, _, stderr := h.runDestroy(globals{}, "workspace", "member-rm", "pelle@jarl.no")

	if code == exitOK {
		t.Errorf("exit = %d (ok) — an unconfirmed seat removal must not succeed", code)
	}
	if h.sent("DELETE /w/acme/p/site/v1/members/pelle@jarl.no") {
		t.Error("the DELETE was sent without confirmation — the gate did not hold")
	}
	if !strings.Contains(stderr, "owner") {
		t.Errorf("preview never named the role being removed:\n%s", stderr)
	}
}

// A verb NOT in the registry keeps its old path exactly: no preview read, no
// prompt, no extra request. The gate must cost nothing everywhere else.
func TestNonDestroyVerbIsUntouched(t *testing.T) {
	h := newDestroyHarness(t)
	forceNonTTY(t)

	code, _, stderr := h.runDestroy(globals{}, "token", "ls")

	if code != exitOK {
		t.Errorf("exit = %d for token ls, want %d", code, exitOK)
	}
	if strings.Contains(stderr, "about to destroy") {
		t.Errorf("a read verb ran the destroy preview:\n%s", stderr)
	}
	if len(h.seen) != 1 {
		t.Errorf("token ls sent %d requests (%v), want exactly 1", len(h.seen), h.seen)
	}
}

// A preview that cannot resolve must SAY it could not, and must still gate. The
// failure mode this forbids is silence being read as "found it, looks fine".
func TestPreviewFailuresAreNamedAndStillGate(t *testing.T) {
	t.Run("id absent from the inventory", func(t *testing.T) {
		h := newDestroyHarness(t)
		forceNonTTY(t)

		code, _, stderr := h.runDestroy(globals{}, "token", "revoke", "00000000-0000-0000-0000-000000000000")

		if code == exitOK {
			t.Error("an unresolvable target still succeeded — the gate opened on a failed preview")
		}
		if !strings.Contains(stderr, "no matching row") {
			t.Errorf("preview failure was not named:\n%s", stderr)
		}
	})

	t.Run("inventory read denied", func(t *testing.T) {
		h := newDestroyHarness(t)
		h.status = http.StatusForbidden
		forceNonTTY(t)

		_, _, stderr := h.runDestroy(globals{}, "token", "revoke", "ac8ff595-deff-4c51-b251-0d05e8414184")

		if !strings.Contains(stderr, "403") {
			t.Errorf("a denied inventory read was not reported:\n%s", stderr)
		}
	})

	t.Run("server has no sibling list verb", func(t *testing.T) {
		h := newDestroyHarness(t)
		forceNonTTY(t)
		// A stale server that serves the destroy verb but not the inventory.
		var raw map[string]any
		if err := json.Unmarshal([]byte(strings.Replace(destroyManifestJSON, "http://replaced", h.server.URL, 1)), &raw); err != nil {
			t.Fatalf("unmarshal fixture: %v", err)
		}
		var kept []any
		for _, c := range raw["commands"].([]any) {
			if c.(map[string]any)["id"] != "token.ls" {
				kept = append(kept, c)
			}
		}
		raw["commands"] = kept
		trimmed, err := json.Marshal(raw)
		if err != nil {
			t.Fatalf("marshal fixture: %v", err)
		}
		m, err := manifest.Parse(trimmed)
		if err != nil {
			t.Fatalf("parse trimmed fixture: %v", err)
		}
		h.m = m

		_, _, stderr := h.runDestroy(globals{yes: true}, "token", "revoke", "ac8ff595-deff-4c51-b251-0d05e8414184")

		if !strings.Contains(stderr, "token ls") {
			t.Errorf("a missing inventory verb was not reported:\n%s", stderr)
		}
	})
}

// --dry-run must stay a pure preview: it prints the request and sends nothing,
// including no confirmation prompt and no inventory read. The gate sits after
// the dry-run branch in runCommand; this pins that ordering.
func TestDryRunSkipsTheDestroyGate(t *testing.T) {
	h := newDestroyHarness(t)
	forceNonTTY(t)

	code, _, _ := h.runDestroy(globals{dryRun: true}, "token", "revoke", "ac8ff595-deff-4c51-b251-0d05e8414184")

	if code != exitOK {
		t.Errorf("--dry-run exit = %d, want %d", code, exitOK)
	}
	if len(h.seen) != 0 {
		t.Errorf("--dry-run made %d requests (%v), want none", len(h.seen), h.seen)
	}
}

// previewScalar must render a LIST, which run.go's scalarString cannot — and
// `permissions` is the field that decides whether revoking this token breaks a
// deploy or a read-only dashboard.
func TestPreviewScalarRendersEveryJSONShape(t *testing.T) {
	cases := []struct {
		name string
		in   any
		want string
	}{
		{"null", nil, ""},
		{"string", "ci-deploy", "ci-deploy"},
		{"list", []any{"read", "write"}, "read,write"},
		{"empty list", []any{}, ""},
		{"bool", true, "true"},
		{"int-valued float", float64(5), "5"},
		{"fractional float", 1.5, "1.5"},
		{"object", map[string]any{"a": float64(1)}, `{"a":1}`},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := previewScalar(tc.in); got != tc.want {
				t.Errorf("previewScalar(%#v) = %q, want %q", tc.in, got, tc.want)
			}
		})
	}
}

// A field the server adds tomorrow must reach the preview, not be dropped by a
// client-side allowlist — the preview's job is to show what is there.
func TestDescribeDestroyRowKeepsUndeclaredFields(t *testing.T) {
	row := map[string]any{
		"label":      "ci-deploy",
		"revoked_at": nil,
		"zzz_new":    "surprise",
		"aaa_new":    "also",
	}
	got := describeDestroyRow(row, []string{"label", "revoked_at"})

	if !strings.HasPrefix(got, "label=ci-deploy") {
		t.Errorf("declared columns lost their order: %q", got)
	}
	if strings.Contains(got, "revoked_at=") {
		t.Errorf("a null rendered as an empty pair: %q", got)
	}
	for _, want := range []string{"aaa_new=also", "zzz_new=surprise"} {
		if !strings.Contains(got, want) {
			t.Errorf("undeclared field %q was dropped: %q", want, got)
		}
	}
	if strings.Index(got, "aaa_new") > strings.Index(got, "zzz_new") {
		t.Errorf("undeclared fields are not sorted, so the line is unstable: %q", got)
	}
}

// ── The scope must be STATED, not inherited ────────────────────────────────
//
// `bp token revoke <id>` with no -w resolved to /w/default/p/default/... and
// sent the DELETE there. The server's cross-tenant rail turns that into a 404
// — but only while `default` is empty or unreachable. On a local instance
// `default` is THE real, populated workspace, which is exactly the shape an
// operator develops against, so the mechanism making the misfire harmless is
// the last remaining layer AND the layer that varies by environment.

// ambient returns the harness context as it looks when the operator stated no
// scope at all: the values are the baked floor, and provenance says so.
func (h *destroyHarness) ambient() manifest.Context {
	c := h.ctx
	c.Workspace, c.Project = "default", "default"
	c.WorkspaceExplicit, c.ProjectExplicit = false, false
	return c
}

func TestDestroyRefusesAmbientScope(t *testing.T) {
	for _, verb := range []struct{ noun, verb, arg, path string }{
		{"token", "revoke", "ac8ff595-deff-4c51-b251-0d05e8414184",
			"DELETE /w/default/p/default/v1/tokens/ac8ff595-deff-4c51-b251-0d05e8414184"},
		{"workspace", "member-rm", "pelle@jarl.no",
			"DELETE /w/default/p/default/v1/members/pelle@jarl.no"},
	} {
		t.Run(verb.noun+" "+verb.verb, func(t *testing.T) {
			h := newDestroyHarness(t)
			h.ctx = h.ambient()
			forceNonTTY(t)

			code, _, stderr := h.runDestroy(globals{}, verb.noun, verb.verb, verb.arg)

			if code == exitOK {
				t.Errorf("exit = %d (ok) — a destroy with an unstated scope must not succeed", code)
			}
			if h.sent(verb.path) {
				t.Error("the DELETE went to the ambient workspace — the scope gate did not hold")
			}
			// It must refuse BEFORE the preview: with no defensible workspace
			// there is nothing to preview against, and reading an ambient
			// inventory would put credentials on screen nobody asked for.
			if len(h.seen) != 0 {
				t.Errorf("refusal still made %d requests (%v), want none", len(h.seen), h.seen)
			}
			for _, want := range []string{"-w <workspace>", "-p <project>"} {
				if !strings.Contains(stderr, want) {
					t.Errorf("refusal does not name %q — it must say how to proceed:\n%s", want, stderr)
				}
			}
		})
	}
}

// --yes must NOT buy past an unstated scope. --yes answers "do you mean it?";
// it cannot answer "which workspace?", because the operator was never asked.
func TestAmbientScopeRefusalSurvivesYes(t *testing.T) {
	h := newDestroyHarness(t)
	h.ctx = h.ambient()
	forceNonTTY(t)

	code, _, stderr := h.runDestroy(globals{yes: true}, "token", "revoke", "ac8ff595-deff-4c51-b251-0d05e8414184")

	if code == exitOK {
		t.Errorf("exit = %d — --yes bought past an unstated scope", code)
	}
	if len(h.seen) != 0 {
		t.Errorf("--yes sent %d requests (%v) with no stated scope, want none", len(h.seen), h.seen)
	}
	if !strings.Contains(stderr, "stated scope") {
		t.Errorf("refusal did not name the reason:\n%s", stderr)
	}
}

// PROVENANCE, NOT VALUE. A workspace genuinely NAMED `default` is a real
// workspace, and naming it explicitly must keep working — that is the case a
// `ctx.Workspace == "default"` check would have broken, and the reason the
// provenance flags exist at all.
func TestExplicitlyNamedDefaultWorkspaceIsAllowed(t *testing.T) {
	h := newDestroyHarness(t)
	h.ctx.Workspace, h.ctx.Project = "default", "default"
	h.ctx.WorkspaceExplicit, h.ctx.ProjectExplicit = true, true
	forceNonTTY(t)

	_, _, stderr := h.runDestroy(globals{yes: true}, "token", "revoke", "ac8ff595-deff-4c51-b251-0d05e8414184")

	if strings.Contains(stderr, "stated scope") {
		t.Errorf("`-w default` was refused as if it were the ambient floor:\n%s", stderr)
	}
	if !h.sent("DELETE /w/default/p/default/v1/tokens/ac8ff595-deff-4c51-b251-0d05e8414184") {
		t.Errorf("an explicitly-named `default` workspace was blocked; requests: %v", h.seen)
	}
}

// One half stated and the other not: name only the half that is missing.
func TestPartialScopeNamesOnlyTheMissingHalf(t *testing.T) {
	h := newDestroyHarness(t)
	h.ctx.ProjectExplicit = false // -w given, -p omitted
	forceNonTTY(t)

	_, _, stderr := h.runDestroy(globals{}, "token", "revoke", "ac8ff595-deff-4c51-b251-0d05e8414184")

	if !strings.Contains(stderr, "-p <project>") {
		t.Errorf("the missing half was not named:\n%s", stderr)
	}
	if strings.Contains(stderr, "-w <workspace>") {
		t.Errorf("a scope that WAS stated was reported missing:\n%s", stderr)
	}
}

// The gate costs non-destroy verbs nothing: a read with no stated scope keeps
// the ambient floor exactly as before. This is the blast-radius pin — if it
// ever reds, the change stopped being destroy-tier-only.
func TestAmbientScopeStillFineForReads(t *testing.T) {
	h := newDestroyHarness(t)
	h.ctx = h.ambient()
	forceNonTTY(t)

	code, stdout, stderr := h.runDestroy(globals{}, "token", "ls")

	if code != exitOK {
		t.Errorf("exit = %d — a READ with an unstated scope must still work, want %d", code, exitOK)
	}
	if strings.Contains(stderr, "stated scope") {
		t.Errorf("the scope gate fired on a read:\n%s", stderr)
	}
	if !strings.Contains(stdout, "ci-deploy") {
		t.Errorf("the read did not answer:\n%s", stdout)
	}
}

// commandReadsPlaceholder must look at the URL the command actually BUILDS —
// the scoped_prefix plus the flat template — since :workspace_slug lives in the
// prefix for every command in the registry. Reading only the flat template
// would find nothing and silently disarm the whole gate.
func TestCommandReadsPlaceholderSeesTheScopedPrefix(t *testing.T) {
	prefix := "/w/:workspace_slug/p/:project_slug"
	scoped := manifest.Command{
		HTTP:         manifest.HTTP{Method: "DELETE", PathTemplate: "/v1/tokens/:id"},
		ScopedPrefix: &prefix,
	}
	if !commandReadsPlaceholder(scoped, "workspace_slug", "workspace", "ws") {
		t.Error("did not see :workspace_slug in the scoped_prefix — the gate would be dead")
	}
	if !commandReadsPlaceholder(scoped, "project_slug", "project", "p") {
		t.Error("did not see :project_slug in the scoped_prefix")
	}

	// A command with no prefix and no scope placeholder reads neither.
	flat := manifest.Command{HTTP: manifest.HTTP{Method: "DELETE", PathTemplate: "/v1/thing/:id"}}
	if commandReadsPlaceholder(flat, "workspace_slug", "workspace", "ws") {
		t.Error("claimed a flat command reads a workspace placeholder it does not have")
	}
}

const (
	testGrantID        = "5b0e7c1a-2f4d-4e8a-9c1b-7d3e2a6f9b10"
	testGrantBody      = `{"grant":{"id":"5b0e7c1a-2f4d-4e8a-9c1b-7d3e2a6f9b10","grantee_email":"reviewer@example.com","capabilities":["read","comment"],"dataset":"production","type":"post","doc_id":"launch-notes","claimed_at":"2026-09-20T10:00:00Z","revoked_at":null}}`
	testTicketKeyID    = "9d4c2b1e-6a7f-4c3d-8e2b-1f0a9c8d7e6b"
	testTicketKeysBody = `{"keys":[{"id":"9d4c2b1e-6a7f-4c3d-8e2b-1f0a9c8d7e6b","name":"support-widget","dataset":"production","status":"active","last_used_at":"2026-09-28T08:00:00Z"}]}`
)

// newUnscopedDestroyHarness is the harness with NO stated -w/-p: access and
// ticket-key routes advertise no scoped_prefix, and the CLI refuses to carry a
// stated scope onto a route that cannot honour it.
func newUnscopedDestroyHarness(t *testing.T) *destroyHarness {
	h := newDestroyHarness(t)
	h.ctx.WorkspaceExplicit = false
	h.ctx.ProjectExplicit = false
	return h
}

// task-0495a21db5e4ad41: access.revoke and ticket-key.revoke are credential
// destroys of the token.revoke class (opaque id, instant 401 for whoever holds
// it) and were ungated. The harness target is 127.0.0.1 — not prod — which is
// exactly the case the prod write-guard never covers: only registry membership
// gates it. Each preview must name the THING, not echo the id.
func TestCredentialRevokesAreGatedAndNamed(t *testing.T) {
	cases := []struct {
		noun, id, deletePath, readPath string
		wantNamed                      []string
	}{
		{"access", testGrantID, "DELETE /v1/access/" + testGrantID, "GET /v1/access/" + testGrantID,
			[]string{"reviewer@example.com", "read,comment", "launch-notes"}},
		{"ticket-key", testTicketKeyID, "DELETE /v1/plugins/tickets/keys/" + testTicketKeyID, "GET /v1/plugins/tickets/keys",
			[]string{"support-widget", "production", "active"}},
	}
	for _, tc := range cases {
		t.Run(tc.noun+"/non-tty refuses and sends nothing", func(t *testing.T) {
			h := newUnscopedDestroyHarness(t)
			forceNonTTY(t)

			code, stdout, stderr := h.runDestroy(globals{}, tc.noun, "revoke", tc.id)

			if code == exitOK {
				t.Errorf("exit = %d (ok) — an unconfirmed %s revoke must not succeed", code, tc.noun)
			}
			if h.sent(tc.deletePath) {
				t.Errorf("the DELETE was sent without confirmation; requests seen: %v", h.seen)
			}
			if !strings.Contains(stderr, "--yes") {
				t.Errorf("refusal never names --yes:\n%s", stderr)
			}
			if !h.sent(tc.readPath) {
				t.Errorf("preview never read %q; requests seen: %v", tc.readPath, h.seen)
			}
			for _, want := range tc.wantNamed {
				if !strings.Contains(stderr, want) {
					t.Errorf("preview omits %q — the operator is confirming a string, not a decision:\n%s", want, stderr)
				}
			}
			if strings.Contains(stdout, tc.wantNamed[0]) {
				t.Errorf("preview leaked onto stdout:\n%s", stdout)
			}
		})
		t.Run(tc.noun+"/--yes proceeds and still previews", func(t *testing.T) {
			h := newUnscopedDestroyHarness(t)
			forceNonTTY(t)

			code, _, stderr := h.runDestroy(globals{yes: true}, tc.noun, "revoke", tc.id)

			if code != exitOK {
				t.Errorf("exit = %d with --yes, want %d", code, exitOK)
			}
			if !h.sent(tc.deletePath) {
				t.Errorf("--yes did not reach the API; requests seen: %v", h.seen)
			}
			if !strings.Contains(stderr, tc.wantNamed[0]) {
				t.Errorf("--yes silenced the preview:\n%s", stderr)
			}
		})
		t.Run(tc.noun+"/interactive n aborts", func(t *testing.T) {
			h := newUnscopedDestroyHarness(t)
			forceTTYAnswer(t, "n\n")

			code, _, _ := h.runDestroy(globals{}, tc.noun, "revoke", tc.id)

			if code == exitOK || h.sent(tc.deletePath) {
				t.Errorf("answer n: exit=%d sent=%v — nothing may be sent", code, h.sent(tc.deletePath))
			}
		})
	}
}

const testDatasetsBody = `{"datasets":[{"id":"7d1f0a52-3c1e-4d0b-9a55-2f4f1c2b9e10","slug":"j10-20261029","name":"j10-20261029"},{"id":"0c9b7d14-8e2a-4f61-b3c7-5a1d2e3f4b6c","slug":"production","name":"Production"}]}`

func TestDatasetDeleteIsGatedAndNamed(t *testing.T) {
	const deletePath = "DELETE /w/acme/p/site/v1/datasets/j10-20261029"
	const readPath = "GET /api/workspaces/acme/projects/site/datasets"

	t.Run("non-tty refuses and sends nothing", func(t *testing.T) {
		h := newDestroyHarness(t)
		forceNonTTY(t)

		code, _, stderr := h.runDestroy(globals{}, "dataset", "delete", "j10-20261029")

		if code == exitOK || h.sent(deletePath) {
			t.Errorf("exit=%d sent=%v — an unconfirmed dataset delete must send nothing", code, h.sent(deletePath))
		}
		if !strings.Contains(stderr, "--yes") {
			t.Errorf("refusal never names --yes:\n%s", stderr)
		}
		if !h.sent(readPath) || !strings.Contains(stderr, "7d1f0a52-3c1e-4d0b-9a55-2f4f1c2b9e10") {
			t.Errorf("preview did not name the dataset row; requests %v:\n%s", h.seen, stderr)
		}
	})

	t.Run("--yes proceeds", func(t *testing.T) {
		h := newDestroyHarness(t)
		forceNonTTY(t)

		code, _, _ := h.runDestroy(globals{yes: true}, "dataset", "delete", "j10-20261029")

		if code != exitOK || !h.sent(deletePath) {
			t.Errorf("exit=%d sent=%v, want the DELETE sent; requests %v", code, h.sent(deletePath), h.seen)
		}
	})

	t.Run("the positional name wins over the active --dataset", func(t *testing.T) {
		h := newDestroyHarness(t)
		forceNonTTY(t)
		h.ctx.Dataset = "production"

		code, _, _ := h.runDestroy(globals{yes: true}, "dataset", "delete", "j10-20261029")

		if code != exitOK || !h.sent(deletePath) || h.sent("DELETE /w/acme/p/site/v1/datasets/production") {
			t.Errorf("exit=%d — the DELETE must name j10-20261029, never the context dataset; requests %v", code, h.seen)
		}
	})

	t.Run("ambient scope refuses even with --yes", func(t *testing.T) {
		h := newDestroyHarness(t)
		h.ctx.WorkspaceExplicit = false

		code, _, _ := h.runDestroy(globals{yes: true}, "dataset", "delete", "j10-20261029")

		if code == exitOK || h.sent(deletePath) {
			t.Errorf("exit=%d sent=%v — a dataset delete must name its workspace", code, h.sent(deletePath))
		}
	})
}
