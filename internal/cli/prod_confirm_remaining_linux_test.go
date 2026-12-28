package cli

import (
	"fmt"
	"strings"
	"testing"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// At a terminal each command asks once, however many writes it makes, and the
// question is not on stdout. Linux only, as typeAtTerminal is.
func TestRemainingWritesAskOnceAtATerminal(t *testing.T) {
	for _, tc := range []struct {
		command, question string
		writes            int64 // after a yes
	}{
		{"cmux dispatch --claim", "cmux dispatch", 2},
		{"chat unarchive", "chat unarchive", 1},
		{"token create --permissions", "token create", 1},
		{"instance admin-token", "instance admin-token", 1},
		{"instance studio-token", "instance studio-token", 1},
		{"vercel quick-setup", "vercel quick-setup", 3},
	} {
		for _, answer := range []struct {
			name, keys string
			yes        bool
		}{
			{"yes", "y\n", true},
			{"no", "n\n", false},
			{"enter", "\n", false},
		} {
			t.Run(tc.command+" "+answer.name, func(t *testing.T) {
				c := builtinGuardedWrites(t)[tc.command]
				s := newNamedLocalServer(t, "production", `{}`, c.inner)
				typeAtTerminal(t, answer.keys+"n\n") // a second question would get a no
				code, stdout, said := runGuardedWriteAs(t, "table", c, s, false)

				writes, exit := int64(0), exitUsage
				if answer.yes {
					writes, exit = tc.writes, exitOK
				}
				question := fmt.Sprintf("⚠ PROD: %s writes to %s. Continue? [y/N]", tc.question, s.url)
				if code != exit || s.writes.Load() != writes || strings.Count(said, question) != 1 || strings.Count(said, "Continue?") != 1 {
					t.Errorf("exit %d, %d writes; want %d, %d and one question\n%s", code, s.writes.Load(), exit, writes, said)
				}
				if strings.Contains(stdout, "PROD") {
					t.Errorf("the question is on stdout: %q", stdout)
				}
				if saidNo := strings.Contains(said, "aborted: prod write not confirmed"); saidNo == answer.yes {
					t.Errorf("says it was aborted: %t\n%s", saidNo, said)
				}
			})
		}
	}
}

// With -o json a no at the terminal gives the one body on stdout. The question
// is still on the terminal, and no second line says that it was aborted.
func TestNoAtATerminalWithJSONGivesOneBody(t *testing.T) {
	for _, command := range append([]string{"task next --frontier", "tinker mutate"}, remainingWrites...) {
		t.Run(command, func(t *testing.T) {
			c := builtinGuardedWrites(t)[command]
			keys, exit := "n\n", exitUsage
			if command == "tinker mutate" {
				// A no goes back to the prompt, so tinker ends as it does without -o json.
				c.run, keys, exit = runTinker, tinkerMutateLine+"n\nexit\n", exitOK
			}
			run := c.run
			c.run = func(out *writer, g globals, ctx manifest.Context, tail []string) int {
				out.outputExplicit = true
				return run(out, g, ctx, tail)
			}
			s := newNamedLocalServer(t, "production", `{"production":true}`, c.inner)
			typeAtTerminal(t, keys)
			code, stdout, said := runGuardedWriteAs(t, "json", c, s, false)
			if code != exit || s.writes.Load() != 0 {
				t.Errorf("exit %d, %d writes; want %d and none\n%s", code, s.writes.Load(), exit, said)
			}
			if kind, message := oneErrorBody(t, stdout); kind != "usage" || message != "prod write to "+s.url+" not confirmed" {
				t.Errorf("the body says %q, %q; want a usage refusal", kind, message)
			}
			if strings.Count(said, "Continue?") != 1 || strings.Contains(stdout, "Continue?") || strings.Contains(said, "aborted:") {
				t.Errorf("want one question, not on stdout, and no aborted line\n%s", said)
			}
		})
	}
}
