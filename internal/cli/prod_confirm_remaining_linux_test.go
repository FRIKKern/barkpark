package cli

import (
	"fmt"
	"strings"
	"testing"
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
