package cli

import (
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
)

func TestBarkparksRemoveRegistryOnly(t *testing.T) {
	for _, tc := range []struct {
		name, reply string
		flags       []string
		tty         bool
		wantForce   string
		wantCalls   int32
		wantCode    int
	}{
		{name: "requires registry-only", flags: []string{"--force-live", "--yes"}, wantCode: exitUsage},
		{name: "requires confirmation in scripts", flags: []string{"--registry-only"}, wantCode: exitUsage},
		{name: "declines", flags: []string{"--registry-only"}, tty: true, reply: "n\n"},
		{name: "confirms", flags: []string{"--registry-only"}, tty: true, reply: "y\n", wantCalls: 1},
		{name: "yes skips prompt", flags: []string{"--registry-only", "--yes"}, wantCalls: 1},
		{name: "passes force live", flags: []string{"--registry-only", "--force-live", "--yes"}, wantForce: "true", wantCalls: 1},
	} {
		t.Run(tc.name, func(t *testing.T) {
			withTempConfigHome(t)
			t.Setenv("BARKPARK_NO_UPDATE_NOTICE", "1")
			prevTTY, prevIn := destroyStdinIsTTY, destroyStdin
			destroyStdinIsTTY = func(_ io.Reader) bool { return tc.tty }
			destroyStdin = strings.NewReader(tc.reply)
			t.Cleanup(func() { destroyStdinIsTTY, destroyStdin = prevTTY, prevIn })

			const id = "38d316a3-53ae-472b-b2d5-873a22e70932"
			var calls atomic.Int32
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				calls.Add(1)
				if r.Method != http.MethodDelete || r.URL.Path != "/v1/operator/barkparks/"+id+"/registry" ||
					r.URL.Query().Get("force_live") != tc.wantForce {
					t.Errorf("unexpected request %s %s", r.Method, r.URL)
				}
				w.WriteHeader(http.StatusOK)
			}))
			defer srv.Close()
			seedCloudLogin(t, srv.URL)

			args := append([]string{"barkparks", "remove", id}, tc.flags...)
			_, stderr, code := captureExecuteArgv(t, args...)
			if code != tc.wantCode || calls.Load() != tc.wantCalls {
				t.Fatalf("exit=%d calls=%d, want exit=%d calls=%d; stderr=%s", code, calls.Load(), tc.wantCode, tc.wantCalls, stderr)
			}
			if tc.wantCalls > 0 && !strings.Contains(stderr, "Plan to remove registry row") {
				t.Errorf("missing plan in %q", stderr)
			}
		})
	}
}
