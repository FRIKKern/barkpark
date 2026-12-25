package cli

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
)

// `--title -show` is a title, not a request for help: its letters are those of
// short global flags, one of which takes a value. bp refuses it and sends nothing.
// It does not show the help page and exit 0, as if the task had been made.
func TestDashValueIsRefusedAndSendsNothing(t *testing.T) {
	var requests atomic.Int64
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		requests.Add(1)
		_, _ = w.Write([]byte(`{}`))
	}))
	defer server.Close()
	t.Setenv("BARKPARK_MANIFEST", fullManifest)

	for _, command := range []string{
		"task create --title",
		"task create --set",
		"doc duplicate post one --title",
		"doc patch post one --set",
		"token create desk --permissions",
	} {
		for _, value := range []string{"-show", "-shop", "-hso", "-show=1"} {
			args := append([]string{"-s", server.URL}, strings.Fields(command+" "+value)...)
			out, code := captureExecuteCode(t, args)
			if n := requests.Swap(0); code != exitUsage || n != 0 {
				t.Errorf("%s %s: exit %d, %d requests; want %d and 0\n%s", command, value, code, n, exitUsage, out)
			}
		}
	}
}

// The refusal names the flag, never the word after it: that may be a password.
// It shows --flag=<value> only for the flags whose parsers all read that form.
func TestDashValueRefusalText(t *testing.T) {
	const missing = `flag "%s" needs a value`
	const inline = missing + `; write one that starts with a dash as %[1]s=<value>`
	for flag, want := range map[string]string{
		"--title":       inline,
		"--set":         inline,
		"--password":    missing,
		"--permissions": missing,
		"--server":      missing,
	} {
		for _, value := range []string{"-show", "-show=1"} {
			_, _, err := parseGlobals([]string{"any", "command", flag, value})
			if err == nil || err.Error() != fmt.Sprintf(want, flag) {
				t.Errorf("%s %s: %v; want %s", flag, value, err, fmt.Sprintf(want, flag))
			}
		}
	}
}

// These still ask for help.
func TestHelpAfterAFlagStillAsks(t *testing.T) {
	for _, line := range []string{
		"task create --title -h",
		"task create --title -qh",
		"task create --title -help",
		"task create --title --help",
		"task create --title -show --help",
		"--help task create --title -show",
		"task next --frontier -h",
		"task ls --json -ph", // --json takes no value
		"task ls -p -- -ph",  // here "--" is the value of -p
		"task create --title=one -ph",
	} {
		if g, _, err := parseGlobals(strings.Fields(line)); err != nil || !g.help {
			t.Errorf("%s: help=%v err=%v; want help", line, g.help, err)
		}
	}
}

// These are values: a lone "-" (stdin), negative numbers, other words with a
// dash, a value after "=", and what comes after "--".
func TestDashValuesThatAreKept(t *testing.T) {
	for _, line := range []string{
		"task create --title -",
		"task create --title -5",
		"task create --title -10.5",
		"task create --title -fixed",
		"task create --title -do",
		"task create --title=-show",
		"task create --set title=-show",
		"task create -- -show",
	} {
		g, rest, err := parseGlobals(strings.Fields(line))
		if err != nil || g.help || strings.Join(rest, " ") != line {
			t.Errorf("%s: help=%v rest=%v err=%v; want the words as they are", line, g.help, rest, err)
		}
	}
	for _, args := range [][]string{{"--title", "-"}, {"--title", "-5"}, {"--title=-show"}, {"--", "-show"}} {
		want := strings.TrimPrefix(args[len(args)-1], "--title=")
		body, _, err := parseTaskCreateArgs(args)
		if err != nil || body["title"] != want {
			t.Errorf("task create %v: title %v, err=%v; want %s", args, body["title"], err, want)
		}
	}
}
