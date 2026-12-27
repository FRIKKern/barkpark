package cli

// `bp task create --no-retry` sends the create exactly once. The server here
// counts the POSTs that arrive, so a repeat from any layer shows: the create's
// own resend, the 429 wait, or net/http replaying a keyed request by itself.

import (
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"

	"github.com/FRIKKern/barkpark/internal/apiclient"
)

// createDoor answers every create the same way and records the key of each.
type createDoor struct {
	mu   sync.Mutex
	keys []string
}

func (d *createDoor) handler(answer http.HandlerFunc) http.Handler {
	return http.HandlerFunc(func(rw http.ResponseWriter, req *http.Request) {
		if strings.Contains(req.URL.Path, "/v1/data/query/") {
			_, _ = rw.Write([]byte(`{"result":{"documents":[{"_id":"tasks"}],"hasMore":false}}`))
			return
		}
		if req.Method != http.MethodPost || !strings.Contains(req.URL.Path, "/v1/data/mutate/") {
			rw.WriteHeader(http.StatusNotFound)
			return
		}
		_, _ = io.Copy(io.Discard, req.Body)
		d.mu.Lock()
		d.keys = append(d.keys, req.Header.Get(idempotencyHeader))
		d.mu.Unlock()
		answer(rw, req)
	})
}

// assertSends checks the number of sends, and that they all carry one key.
func (d *createDoor) assertSends(t *testing.T, want int, output string) {
	t.Helper()
	d.mu.Lock()
	defer d.mu.Unlock()
	if len(d.keys) != want {
		t.Errorf("the server got %d creates, want %d\n%s", len(d.keys), want, output)
	}
	for _, key := range d.keys {
		if key == "" || key != d.keys[0] {
			t.Errorf("keys = %q, want one key on every send", d.keys)
			break
		}
	}
}

func answerCreate(status int, body string) http.HandlerFunc {
	return func(rw http.ResponseWriter, _ *http.Request) {
		rw.Header().Set("Content-Type", "application/json")
		rw.WriteHeader(status)
		_, _ = rw.Write([]byte(body))
	}
}

func dropCreate(rw http.ResponseWriter, _ *http.Request) { hijackAndClose(rw) }

// retry_after 0 keeps the retrying case from waiting for real.
const throttled429 = `{"error":{"code":"rate_limited","message":"too many requests","details":{"retry_after":0}}}`

// runCreateCommand runs the whole command, so the flag is read where bp reads it.
func runCreateCommand(t *testing.T, server string, args ...string) (string, int) {
	t.Helper()
	noResendSleep(t)
	mf := filepath.Join(t.TempDir(), "manifest.json")
	if err := os.WriteFile(mf, []byte(lwManifest), 0o600); err != nil {
		t.Fatalf("write manifest: %v", err)
	}
	t.Setenv("BARKPARK_MANIFEST", mf)
	t.Setenv("BARKPARK_API_URL", server)
	t.Setenv("BARKPARK_API_TOKEN", "stub")
	t.Cleanup(func() { apiclient.SetNoRetry(false) })
	return captureExecuteCode(t, append([]string{"task", "create", "--yes", "-o", "json"}, args...))
}

func TestTaskCreateSendCount(t *testing.T) {
	for _, tc := range []struct {
		name   string
		answer http.HandlerFunc
		// sends and exit without the flag, then the exit with it.
		sends, exit, onceExit int
		ambiguous             bool
	}{
		{"500", answerCreate(500, fault500), createResendAttempts, exitAmbiguous, exitAmbiguous, true},
		{"dropped connection", dropCreate, createResendAttempts, exitAmbiguous, exitAmbiguous, true},
		{"429", answerCreate(429, throttled429), 4, exitGeneric, exitRateLimit, false},
	} {
		for _, mode := range []struct {
			name, env string
			flag      []string
			once      bool
		}{
			{"default", "", nil, false},
			{"flag", "", []string{"--no-retry"}, true},
			{"environment", "1", nil, true},
		} {
			t.Run(tc.name+"/"+mode.name, func(t *testing.T) {
				t.Setenv("BARKPARK_NO_RETRY", mode.env)
				door := &createDoor{}
				srv := httptest.NewServer(door.handler(tc.answer))
				t.Cleanup(srv.Close)

				output, code := runCreateCommand(t, srv.URL, append(createArgs("A row sent a known number of times"), mode.flag...)...)

				sends, exit := tc.sends, tc.exit
				if mode.once {
					sends, exit = 1, tc.onceExit
				}
				door.assertSends(t, sends, output)
				if code != exit {
					t.Errorf("exit = %d, want %d\n%s", code, exit, output)
				}
				if got := strings.Contains(output, "may have landed"); got != tc.ambiguous {
					t.Errorf("says the task may have landed = %v, want %v\n%s", got, tc.ambiguous, output)
				}
				if tc.ambiguous && !strings.Contains(output, "check with: bp search query --perspective drafts -- ") {
					t.Errorf("the error does not say how to check\n%s", output)
				}
			})
		}
	}
}

// --publish reads the tag registry first, so the create would go out on a
// connection that is already open. When such a connection dies, net/http sends
// a request with an Idempotency-Key again by itself.
func TestTaskCreatePublishNoRetryIsNotReplayedByNetHTTP(t *testing.T) {
	door := &createDoor{}
	srv := httptest.NewServer(door.handler(dropCreate))
	t.Cleanup(srv.Close)

	output, code := runCreateCommand(t, srv.URL, createArgs("A published row sent once", "--publish", "--no-retry")...)

	door.assertSends(t, 1, output)
	if code != exitAmbiguous {
		t.Errorf("exit = %d, want %d\n%s", code, exitAmbiguous, output)
	}
	if !strings.Contains(output, "may have landed") || !strings.Contains(output, "check with: bp task get task-") {
		t.Errorf("the error does not say that the task may exist and how to check\n%s", output)
	}
}

// The same against a server that offers HTTP/2, as bp's servers do.
func TestTaskCreateNoRetrySendsOnceOverTLS(t *testing.T) {
	door := &createDoor{}
	srv := httptest.NewUnstartedServer(door.handler(answerCreate(500, fault500)))
	srv.EnableHTTP2 = true
	srv.StartTLS()
	t.Cleanup(srv.Close)
	prev := http.DefaultTransport
	http.DefaultTransport = srv.Client().Transport
	t.Cleanup(func() { http.DefaultTransport = prev })

	output, code := runCreateCommand(t, srv.URL, createArgs("A row sent once over TLS", "--no-retry")...)

	door.assertSends(t, 1, output)
	if code != exitAmbiguous || !strings.Contains(output, "boom") {
		t.Errorf("exit = %d, want %d with the server's own message\n%s", code, exitAmbiguous, output)
	}
}
