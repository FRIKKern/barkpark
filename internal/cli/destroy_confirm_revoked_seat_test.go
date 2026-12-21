package cli

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// The roster leaves revoked tokens out by default (task-f9d583b3c3ee530c).
// Removing a revoked token's seat is cleanup an owner does, so the member-rm
// preview asks for revoked rows too — but only from a server whose member-ls
// declares --include. An older server gets the plain read it always got.
func TestMemberRmPreviewFindsARevokedTokenSeat(t *testing.T) {
	const tokenID = "5d0c7a52-6a0a-4b0e-9a57-0d2c9b1f0e11"
	revokedRow := `{"members":[{"identity":"old-ci","principal_id":"` + tokenID +
		`","principal_type":"api_token","role":"member","revoked":true}]}`

	withInclude := `"verb":"member-ls","summary":"Roster.",
     "http":{"method":"GET","path_template":"/v1/members"},
     "auth_tier":"scoped_admin","args":[],"flags":[{"name":"include","type":"string","summary":"revoked"}],`
	plain := `"verb":"member-ls","summary":"Roster.",
     "http":{"method":"GET","path_template":"/v1/members"},
     "auth_tier":"scoped_admin","args":[],"flags":[],`
	if !strings.Contains(destroyManifestJSON, plain) {
		t.Fatal("fixture manifest's member-ls entry changed; update this test's anchor")
	}

	for _, tc := range []struct {
		name      string
		manifest  string
		wantQuery string
		wantFound bool
	}{
		{"server declares include", strings.Replace(destroyManifestJSON, plain, withInclude, 1), "include=revoked", true},
		{"older server without the flag", destroyManifestJSON, "", false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var query string
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.Method != http.MethodGet || !strings.HasSuffix(r.URL.Path, "/v1/members") {
					t.Errorf("unexpected request %s %s", r.Method, r.URL.Path)
				}
				query = r.URL.RawQuery
				w.Header().Set("Content-Type", "application/json")
				// The server's default answer has no revoked rows.
				if r.URL.Query().Get("include") == "revoked" {
					_, _ = w.Write([]byte(revokedRow))
				} else {
					_, _ = w.Write([]byte(`{"members":[]}`))
				}
			}))
			defer srv.Close()

			m, err := manifest.Parse([]byte(strings.Replace(tc.manifest, "http://replaced", srv.URL, 1)))
			if err != nil {
				t.Fatalf("parse manifest: %v", err)
			}
			ctx := manifest.Context{
				Server: srv.URL, Token: "tok", Workspace: "acme", Project: "site",
				Dataset: "production", Output: "json", WorkspaceExplicit: true, ProjectExplicit: true,
			}

			line := destroyPreview(globals{}, ctx, m, destroyTargets["workspace.member-rm"], tokenID)

			if query != tc.wantQuery {
				t.Errorf("roster read query = %q, want %q", query, tc.wantQuery)
			}
			if got := strings.Contains(line, "old-ci"); got != tc.wantFound {
				t.Errorf("preview names the revoked seat = %v, want %v:\n%s", got, tc.wantFound, line)
			}
		})
	}
}
