package cli

import (
	"io"
	"net/http"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// `task next --frontier` and tinker's `mutate` are two more built-in writes that
// ask before they write to production. prod_confirm_test.go runs them with the
// others; what is special to these two is here.

const tinkerMutateLine = `mutate {"_id":"post-1","_type":"post","title":"Synthetic"}` + "\n"

// frontierBoard answers with two ready tasks and lets the first be claimed.
func frontierBoard(t *testing.T) http.Handler {
	t.Helper()
	return nextFrontierServer(t, map[string]claimReply{
		"task-a": {body: `{"ok":true,"doc":{"claim":{"epoch":7}}}`},
	}, nil).Config.Handler
}

// runRegisteredTaskNext runs the command the way Execute finds it.
func runRegisteredTaskNext(out *writer, g globals, ctx manifest.Context, tail []string) int {
	b, ok := lookupNounBuiltin("task", "next", g, tail)
	if !ok {
		return -1
	}
	return b.Run(out, g, ctx, tail)
}

func tinkerAnswers(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	switch {
	case r.Method != http.MethodGet:
		_, _ = io.WriteString(w, `{"transactionId":"tx1","results":[{"id":"post-1","operation":"create"}]}`)
	case strings.Contains(r.URL.Path, "/data/"):
		_, _ = io.WriteString(w, `{"documents":[]}`)
	default:
		_, _ = io.WriteString(w, `{"schemas":[]}`)
	}
}

// tinkerTyping runs tinker with lines piped to it, so with no terminal.
func tinkerTyping(lines string) func(*writer, globals, manifest.Context, []string) int {
	return func(out *writer, g globals, ctx manifest.Context, tail []string) int {
		old := tinkerStdin
		defer func() { tinkerStdin = old }()
		tinkerStdin = strings.NewReader(lines)
		return runTinker(out, g, ctx, tail)
	}
}

// The question comes before the board is read, as it does for a bare `task next`.
func TestFrontierReadsNoBoardBeforeItIsConfirmed(t *testing.T) {
	var sent atomic.Int64
	board := frontierBoard(t)
	c := guardedWrite{
		inner: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			sent.Add(1)
			board.ServeHTTP(w, r)
		}),
		run:  runRegisteredTaskNext,
		tail: []string{"worker-1", "--frontier"},
	}
	s := newNamedLocalServer(t, "production", `{}`, c.inner)
	code, said := runGuardedWrite(t, c, s, false)
	if code != exitUsage || sent.Load() != 0 || !strings.Contains(said, "aborted: prod write not confirmed") {
		t.Errorf("exit %d, %d requests; want %d and none\n%s", code, sent.Load(), exitUsage, said)
	}
}

// A missing worker id is a usage error on production too, not a question.
func TestFrontierWithoutAWorkerDoesNotAsk(t *testing.T) {
	c := guardedWrite{inner: frontierBoard(t), run: runRegisteredTaskNext, tail: []string{"--frontier"}}
	s := newNamedLocalServer(t, "production", `{}`, c.inner)
	code, said := runGuardedWrite(t, c, s, false)
	if code != exitUsage || !strings.Contains(said, "a worker id is required") || strings.Contains(said, "needs confirmation") {
		t.Errorf("exit %d; want %d and no question\n%s", code, exitUsage, said)
	}
}

// With no terminal nobody can answer, so tinker stops at the first mutate it may
// not send. The lines after it are not run as if it had been sent.
func TestTinkerStopsAtARefusedMutateWithoutATerminal(t *testing.T) {
	var data atomic.Int64
	c := guardedWrite{
		inner: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if strings.Contains(r.URL.Path, "/data/") {
				data.Add(1)
			}
			tinkerAnswers(w, r)
		}),
		run: tinkerTyping(tinkerMutateLine + "query post\n" + tinkerMutateLine + "exit\n"),
	}
	s := newNamedLocalServer(t, "production", `{}`, c.inner)
	code, said := runGuardedWrite(t, c, s, false)
	if code != exitUsage || data.Load() != 0 || strings.Count(said, "needs confirmation") != 1 {
		t.Errorf("exit %d, %d data requests; want %d, none and one refusal\n%s", code, data.Load(), exitUsage, said)
	}
}

// Reading in tinker asks nothing, and does not look the server's name up. A
// mutate with nothing to send prints its usage and asks nothing either.
func TestTinkerReadsDoNotAsk(t *testing.T) {
	var reads atomic.Int64
	c := guardedWrite{
		inner: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if strings.Contains(r.URL.Path, "/data/") {
				reads.Add(1)
			}
			tinkerAnswers(w, r)
		}),
		run: tinkerTyping("schemas\nquery post\ndoc post post-1\ngroq *[0]\nperspective raw\nmutate\nexit\n"),
	}
	s := newNamedLocalServer(t, "production", `{}`, c.inner)
	code, said := runGuardedWrite(t, c, s, false)
	if code != exitOK || reads.Load() != 3 || s.writes.Load() != 0 || s.asked.Load() != 0 || strings.Contains(said, "needs confirmation") {
		t.Errorf("exit %d, %d reads, %d writes, asked for the name %d times; want 0, 3, 0 and 0\n%s",
			code, reads.Load(), s.writes.Load(), s.asked.Load(), said)
	}
}
