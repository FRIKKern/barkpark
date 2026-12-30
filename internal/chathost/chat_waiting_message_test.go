package chathost

// A message sent while the conversation's first is answered, with the host's own Handler and Runner. The server keeps it
// back until the first turn is over (`ChatHosts.WaitingMessage`), but the host says `turn_completed` before `claude` has
// exited, and refuses the next turn until it has. So the server gives a refused message again, a little later, as a new
// lease. `claude` is a script that takes a second to exit after its result, and must be given both messages, once each,
// in the order they were sent. The server is a stand-in with the same rule; the real one is tested in
// api/test/barkpark/chat_hosts/chat_waiting_message_test.exs.

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"
)

type waitingLease struct {
	id, words string
	from      time.Time // not given before
	done      bool
}

func TestWaitingMessageIsGivenOnceBetweenTurnCompletedAndTheExit(t *testing.T) {
	bin, root := t.TempDir(), t.TempDir()
	script := `#!/bin/sh
IFS= read -r line || exit 0
printf '%s\n' "$line" >> "` + bin + `/heard"
echo '{"type":"system","subtype":"init","session_id":"c"}'
echo '{"type":"stream_event","event":{"type":"message_start"}}'
echo '{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Working on it."}}}'
while [ ! -f "` + bin + `/go" ]; do sleep 0.05; done
echo '{"type":"result","subtype":"success","is_error":false}'
sleep 1
`
	if err := os.WriteFile(filepath.Join(bin, "claude"), []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", bin+":/usr/bin:/bin")

	var mu sync.Mutex
	var lines []string
	refusals := 0
	leases := []*waitingLease{{id: "lease-1", words: "the first message"}}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		defer mu.Unlock()
		w.Header().Set("Content-Type", "application/json")
		if strings.HasSuffix(r.URL.Path, "/commands") {
			out := []any{}
			// The oldest that is not over, alone.
			for _, l := range leases {
				if l.done {
					continue
				}
				if time.Now().After(l.from) {
					out = append(out, map[string]any{"lease_id": l.id, "epoch": 1, "last_cursor": 0, "command": map[string]any{
						"provider": "claude", "operation": "send_turn", "session_id": "conversation", "provider_session_id": "c",
						"payload": map[string]any{"cwd": root, "content": l.words, "mode": "plan"}}})
				}
				break
			}
			_ = json.NewEncoder(w).Encode(map[string]any{"commands": out})
			return
		}
		if strings.Contains(r.URL.Path, "/events") {
			var body map[string]any
			_ = json.NewDecoder(r.Body).Decode(&body)
			event, _ := body["event"].(map[string]any)
			raw, _ := json.Marshal(event)
			id, _ := body["lease_id"].(string)
			lines = append(lines, id+" "+string(raw))
			kind, _ := event["kind"].(string)
			for i, l := range leases {
				if l.id != id || l.done || (kind != "terminal" && kind != "turn_completed") {
					continue
				}
				l.done = true
				if strings.Contains(string(raw), "already has an active turn") {
					refusals++
					again := &waitingLease{id: fmt.Sprintf("lease-2:%d", refusals+1), words: l.words, from: time.Now().Add(100 * time.Millisecond << refusals)}
					leases = slices.Insert(leases, i+1, again)
				}
				break
			}
		}
		_, _ = w.Write([]byte(`{"host":{"id":"host-1"},"ok":true}`))
	}))
	defer server.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
	defer cancel()
	client := &Client{BaseURL: server.URL, Credential: "stand-in", HTTPClient: server.Client(), AllowInsecureLoopback: true}
	runner := &Runner{Client: client, Handler: NewLocalHandler([]string{root}), PollInterval: 50 * time.Millisecond, HeartbeatInterval: 100 * time.Millisecond}
	stopped := make(chan struct{})
	go func() { defer close(stopped); _ = runner.Run(ctx) }()
	defer func() { cancel(); <-stopped }()

	wait := func(what string, ok func() bool) {
		t.Helper()
		for {
			mu.Lock()
			yes, said := ok(), strings.Join(lines, "\n")
			mu.Unlock()
			if yes {
				return
			}
			if ctx.Err() != nil {
				t.Fatalf("no %s; the host said:\n%s", what, said)
			}
			time.Sleep(20 * time.Millisecond)
		}
	}
	wait("first answer", func() bool { return strings.Contains(strings.Join(lines, "\n"), "Working on it.") })
	mu.Lock()
	leases = append(leases, &waitingLease{id: "lease-2", words: "the second message"})
	mu.Unlock()
	time.Sleep(300 * time.Millisecond) // several polls while the first runs
	if err := os.WriteFile(filepath.Join(bin, "go"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	over := func() bool { return !slices.ContainsFunc(leases, func(l *waitingLease) bool { return !l.done }) }
	wait("end of both messages", over)
	time.Sleep(300 * time.Millisecond) // and none of them again

	mu.Lock()
	defer mu.Unlock()
	raw, _ := os.ReadFile(filepath.Join(bin, "heard"))
	var heard []string
	for _, line := range strings.Split(strings.TrimSpace(string(raw)), "\n") {
		for _, words := range []string{"the first message", "the second message"} {
			if strings.Contains(line, words) {
				heard = append(heard, words)
			}
		}
	}
	if want := []string{"the first message", "the second message"}; !slices.Equal(heard, want) {
		t.Fatalf("claude was given %q, want %q; the host said:\n%s", heard, want, strings.Join(lines, "\n"))
	}
	// When the host itself waits for a turn that is ending, this fails: then the server need not try again.
	if refusals == 0 {
		t.Fatalf("the host refused nothing, so the time between turn_completed and the exit was not tried:\n%s", strings.Join(lines, "\n"))
	}
}
