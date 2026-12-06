package cli

import (
	"bytes"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// TestRunListenExitsByTheErrorTable: a refused first connect used to exit 1
// whatever the server said, so a script wrapping `bp listen` could not tell a
// bad token from a server blip. The exit now follows docs/cli/error-exit-table.md:
// the envelope's code first, the HTTP status when the body has none.
func TestRunListenExitsByTheErrorTable(t *testing.T) {
	cases := []struct {
		name   string
		status int
		body   string
		want   int
	}{
		{"forbidden", http.StatusForbidden, `{"error":{"code":"forbidden","message":"no read access"}}`, exitAuth},
		{"not_found", http.StatusNotFound, `{"error":{"code":"not_found","message":"no such dataset"}}`, exitNotFound},
		{"503", http.StatusServiceUnavailable, `Service Unavailable`, exitServer},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
				w.WriteHeader(tc.status)
				_, _ = w.Write([]byte(tc.body))
			}))
			defer srv.Close()

			var stdout, stderr bytes.Buffer
			w := newWriter(&stdout, &stderr)
			ctx := manifest.Context{Server: srv.URL, Dataset: "production"}

			if code := runListen(w, globals{}, ctx, nil); code != tc.want {
				t.Fatalf("runListen exit = %d, want %d; stderr=%s", code, tc.want, stderr.String())
			}
			if n := strings.Count(stderr.String(), "listen: "); n != 1 {
				t.Errorf("stderr = %q, want exactly one %q prefix (got %d)", stderr.String(), "listen: ", n)
			}
		})
	}
}
