package cli

import (
	"fmt"
	"os"
	"strings"
	"testing"

	"golang.org/x/sys/unix"
)

// typeAtTerminal makes stdin and stderr a real terminal in which keys have been
// typed. The question and tinker both read from it, a line at a time. Linux only:
// a Mac opens a terminal pair in another way.
func typeAtTerminal(t *testing.T, keys string) {
	t.Helper()
	keyboard, err := os.OpenFile("/dev/ptmx", os.O_RDWR|unix.O_NOCTTY, 0)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = keyboard.Close() })
	if err := unix.IoctlSetPointerInt(int(keyboard.Fd()), unix.TIOCSPTLCK, 0); err != nil {
		t.Fatal(err)
	}
	n, err := unix.IoctlGetInt(int(keyboard.Fd()), unix.TIOCGPTN)
	if err != nil {
		t.Fatal(err)
	}
	screen, err := os.OpenFile(fmt.Sprintf("/dev/pts/%d", n), os.O_RDWR|unix.O_NOCTTY, 0)
	if err != nil {
		t.Fatal(err)
	}
	oldIn, oldErr, oldTinker := os.Stdin, os.Stderr, tinkerStdin
	t.Cleanup(func() {
		os.Stdin, os.Stderr, tinkerStdin = oldIn, oldErr, oldTinker
		_ = screen.Close()
	})
	os.Stdin, os.Stderr, tinkerStdin = screen, screen, screen
	if _, err := keyboard.WriteString(keys); err != nil {
		t.Fatal(err)
	}
}

func TestLocalWriteDeleteManyAtTerminal(t *testing.T) {
	localWriteEnv(t)
	typeAtTerminal(t, "y\nn\n")
	checkLocalDeleteMany(t, `{"production":true}`, 0, 2, 1)
}

func TestFrontierAndTinkerAskAtATerminal(t *testing.T) {
	const aborted = "aborted: prod write not confirmed"
	for _, tc := range []struct {
		name, command, keys string
		question            string
		questions           int
		writes              int64
		exit                int
	}{
		{"frontier yes", "task next --frontier", "y\n", "task next", 1, 1, exitOK},
		{"frontier no", "task next --frontier", "n\n", "task next", 1, 0, exitUsage},
		{"frontier enter", "task next --frontier", "\n", "task next", 1, 0, exitUsage},
		{"tinker yes", "tinker mutate", tinkerMutateLine + "y\nexit\n", "tinker mutate", 1, 1, exitOK},
		// A no goes back to the prompt, and the next mutate asks again.
		{"tinker no", "tinker mutate", tinkerMutateLine + "n\nexit\n", "tinker mutate", 1, 0, exitOK},
		{"tinker no then yes", "tinker mutate", tinkerMutateLine + "n\n" + tinkerMutateLine + "yes\nexit\n", "tinker mutate", 2, 1, exitOK},
	} {
		t.Run(tc.name, func(t *testing.T) {
			c := builtinGuardedWrites(t)[tc.command]
			if tc.command == "tinker mutate" {
				c.run = runTinker // it reads the terminal, not piped lines
			}
			s := newNamedLocalServer(t, "production", `{}`, c.inner)
			typeAtTerminal(t, tc.keys)
			code, said := runGuardedWrite(t, c, s, false)
			question := fmt.Sprintf("⚠ PROD: %s writes to %s. Continue? [y/N]", tc.question, s.url)
			if code != tc.exit || s.writes.Load() != tc.writes || strings.Count(said, question) != tc.questions {
				t.Errorf("exit %d, %d writes, asked %d times; want %d, %d and %d\n%s",
					code, s.writes.Load(), strings.Count(said, question), tc.exit, tc.writes, tc.questions, said)
			}
			if saidNo := strings.Contains(said, aborted); saidNo != (int64(tc.questions) > tc.writes) {
				t.Errorf("says %q: %t\n%s", aborted, saidNo, said)
			}
		})
	}
}
