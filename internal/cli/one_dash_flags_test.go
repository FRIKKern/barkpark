package cli

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"
)

// A long global flag written with one dash (-dry-run) or a long dash (—dry-run) is
// refused, and the refusal names the flag. Taken as text, `bp token create -dry-run` makes a token for
// somebody who asked for nothing to be sent.

const oneDashChildEnv = "BP_TEST_ONE_DASH_COMMANDS"

var wroteRe = regexp.MustCompile(`(?m)^wrote (\S+) (.+)$`)

// TestOneDashFlagCarriesNothingOut asks every command for a dry run, for JSON and
// for the version with one dash, and for a dry run and help with a long dash, and
// counts the commands that write.
func TestOneDashFlagCarriesNothingOut(t *testing.T) {
	if os.Getenv(oneDashChildEnv) != "" {
		t.Skip("this is the process that asks")
	}
	manifestFile, err := filepath.Abs(fullManifest)
	if err != nil {
		t.Fatal(err)
	}
	var mu sync.Mutex
	wrote := map[string]map[string]bool{}
	asked := 0
	t.Run("commands", func(t *testing.T) {
		for noun, commands := range everyCommand(t) {
			asked += len(commands)
			t.Run(noun, func(t *testing.T) {
				t.Parallel()
				home := t.TempDir()
				ask, err := json.Marshal(commands)
				if err != nil {
					t.Fatal(err)
				}
				ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
				defer cancel()
				child := exec.CommandContext(ctx, os.Args[0], "-test.run=^TestOneDashChild$", "-test.v")
				child.Dir = home
				child.Env = []string{
					oneDashChildEnv + "=" + string(ask), "HOME=" + home, "XDG_CONFIG_HOME=" + home,
					"TMPDIR=" + home, "PATH=" + home, "BARKPARK_MANIFEST=" + manifestFile,
					"HCLOUD_TOKEN=synthetic", "BARKPARK_DNS_HCLOUD_TOKEN=synthetic",
				}
				said, err := child.CombinedOutput()
				if err != nil {
					t.Errorf("%v\n%s", err, said)
				}
				mu.Lock()
				defer mu.Unlock()
				for _, m := range wroteRe.FindAllStringSubmatch(string(said), -1) {
					if wrote[m[1]] == nil {
						wrote[m[1]] = map[string]bool{}
					}
					wrote[m[1]][m[2]] = true
				}
			})
		}
	})
	for flag, commands := range wrote {
		var names []string
		for name := range commands {
			names = append(names, name)
		}
		slices.Sort(names)
		t.Errorf("%s: %d of %d commands wrote: %s", flag, len(names), asked, strings.Join(names, ", "))
	}
}

func TestOneDashChild(t *testing.T) {
	ask := os.Getenv(oneDashChildEnv)
	if ask == "" {
		t.Skip("run by TestOneDashFlagCarriesNothingOut")
	}
	var commands [][]string
	if err := json.Unmarshal([]byte(ask), &commands); err != nil {
		t.Fatal(err)
	}
	var mu sync.Mutex
	requests, writes := 0, 0
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		if requests++; r.Method != http.MethodGet && r.Method != http.MethodHead && r.Method != http.MethodConnect {
			writes++
		}
		mu.Unlock()
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{}`))
	}))
	defer server.Close()
	for _, name := range []string{"HTTP_PROXY", "HTTPS_PROXY", "HCLOUD_ENDPOINT", "BARKPARK_CONTROL_URL", "BARKPARK_CLI_RELEASE_BASE"} {
		t.Setenv(name, server.URL)
	}
	if err := SaveConfig(&Config{
		Server: server.URL, Token: "synthetic", CloudURL: server.URL, CloudToken: "synthetic",
		KnownServers: []ServerEntry{{Name: "one", Server: server.URL, Token: "synthetic"}},
	}); err != nil {
		t.Fatal(err)
	}
	if ctx, _ := resolveContextProv(globals{}); ctx.Server != server.URL {
		t.Fatalf("bp would go to %q, not to the server of this test", ctx.Server)
	}
	home, err := os.Getwd()
	if err != nil {
		t.Fatal(err)
	}
	home = realPath(t, home)
	page, err := os.CreateTemp(t.TempDir(), "page")
	if err != nil {
		t.Fatal(err)
	}
	defer page.Close()
	stdout := os.Stdout
	look := func() string { return filesBelow(t, home, realPath(t, page.Name())) }
	files := look()
	for _, command := range commands {
		// Help goes first, whichever comes first.
		for _, flag := range []string{"-dry-run", "-json", "-version", "—dry-run"} {
			for _, args := range [][]string{{flag, "--help"}, {"--help", flag}} {
				args = append(append([]string{}, command...), args...)
				mu.Lock()
				requests = 0
				mu.Unlock()
				_ = page.Truncate(0)
				_, _ = page.Seek(0, io.SeekStart)
				os.Stdout = page
				code := Execute(args)
				os.Stdout = stdout
				size, _ := page.Seek(0, io.SeekCurrent)
				mu.Lock()
				sent := requests
				mu.Unlock()
				now := look()
				if sent != 0 || code != exitOK || size == 0 || now != files {
					t.Errorf("bp %s: %d requests, exit %d, %d bytes on stdout, files changed: %v; want 0, 0, a page and none",
						strings.Join(args, " "), sent, code, size, now != files)
				}
				files = now
			}
		}
		for _, flag := range []string{"-dry-run", "-json", "-version", "—dry-run", "–dry-run", "—help"} {
			for _, args := range [][]string{{flag}, {"one", flag}, {"one", "two", flag}, {"one", "--yes", flag}, {flag, "one", "two"}} {
				args = append(append([]string{}, command...), args...)
				mu.Lock()
				requests, writes = 0, 0
				mu.Unlock()
				code := Execute(args)
				mu.Lock()
				sent, written := requests, writes
				mu.Unlock()
				if written > 0 {
					fmt.Printf("\nwrote %s %s\n", flag, strings.Join(command, " "))
				}
				now := look()
				if sent != 0 || code != exitUsage || now != files {
					t.Errorf("bp %s: %d requests, exit %d, files changed: %v; want 0, %d and none",
						strings.Join(args, " "), sent, code, now != files, exitUsage)
				}
				files = now
			}
		}
	}
}

// Every long global flag, wherever it stands before "--", and —help.
func TestOneDashLongFlagIsRefused(t *testing.T) {
	long := 0
	for _, flags := range []map[string]bool{valueFlags, boolFlags} {
		for flag := range flags {
			if !strings.HasPrefix(flag, "--") {
				continue
			}
			long++
			for _, dash := range []string{"-", "–", "—"} {
				typed := dash + flag[2:]
				if typed == "-help" {
					continue // help, as --help is
				}
				for _, args := range [][]string{
					{"search", "query", typed},
					{typed, "search", "query"},
					{"search", "query", typed + "=a-secret"},
					{typed, "a-secret", "search", "query"},
					{"doc", "patch", "--title", typed},
					{"doc", "ls", "-p", typed},
				} {
					_, _, err := parseGlobals(args)
					var alone *flagValueError // printed without the usage page
					if !errors.As(err, &alone) || !strings.Contains(err.Error(), "did you mean "+flag+"?") {
						t.Errorf("%v: err=%v; want it refused with %q", args, err, "did you mean "+flag+"?")
					} else if strings.Contains(err.Error(), "a-secret") {
						t.Errorf("%v: the answer repeats the value: %v", args, err)
					}
				}
			}
		}
	}
	if long < 15 {
		t.Fatalf("only %d long global flags read", long)
	}
}

// A token given to -token is in neither answer, and the refusal is one line.
func TestOneDashTokenIsNotRepeated(t *testing.T) {
	for _, args := range [][]string{
		{"-token=a-secret", "doc", "ls"}, {"-token", "a-secret", "doc", "ls"},
		{"—token=a-secret", "doc", "ls"}, {"doc", "ls", "—token", "a-secret"},
	} {
		said, code := executeSays(t, args)
		if code != exitUsage || strings.Contains(said, "a-secret") || !strings.Contains(said, "did you mean --token?") || strings.Count(said, "\n") != 1 {
			t.Errorf("%v: exit %d:\n%s", args, code, said)
		}
		for _, asked := range [][]string{append([]string{"--help"}, args...), append(append([]string{}, args...), "--help")} {
			g, rest, err := parseGlobals(asked)
			if err != nil || !g.help || g.token != "" || fmt.Sprint(rest) != "[doc ls]" {
				t.Errorf("%v: help=%v token=%q rest=%v err=%v; want the page of doc ls", asked, g.help, g.token, rest, err)
			}
		}
	}
}

// executeSays is everything bp prints for args.
func executeSays(t *testing.T, args []string) (string, int) {
	t.Helper()
	page, err := os.CreateTemp(t.TempDir(), "said")
	if err != nil {
		t.Fatal(err)
	}
	defer page.Close()
	stdout, stderr := os.Stdout, os.Stderr
	defer func() { os.Stdout, os.Stderr = stdout, stderr }()
	os.Stdout, os.Stderr = page, page
	code := Execute(args)
	said, err := os.ReadFile(page.Name())
	if err != nil {
		t.Fatal(err)
	}
	return string(said), code
}

// What is still text.
func TestOneDashText(t *testing.T) {
	for _, args := range [][]string{
		{"search", "query", "--", "-dry-run", "-json"},
		{"doc", "patch", "--title=-dry-run", "--set=note=-json"},
		{"search", "query", "-json is broken", "-5", "-fixed", "-dry", "-jsonl", "-f"},
		{"search", "query", "—", "– json", "—json is broken", "—fixed", "–5", "—jsonl", "well—json"},
		{"search", "query", "--", "—dry-run", "–help"},
	} {
		if _, rest, err := parseGlobals(args); err != nil || fmt.Sprint(rest) != fmt.Sprint(args) {
			t.Errorf("%v: rest=%v err=%v; want it untouched", args, rest, err)
		}
	}
	if g, _, err := parseGlobals([]string{"--token=-json", "whoami"}); err != nil || g.token != "-json" {
		t.Errorf("the token is %q, err=%v", g.token, err)
	}
}

// A misspelled flag next to the other ways to ask for help, -Help and -H, and next
// to a value that looks like short flags, --title -show.
func TestOneDashWithOtherSpellings(t *testing.T) {
	for line, want := range map[string]string{
		"token create -json -Help":              "token create",
		"token create -Help -dry-run":           "token create",
		"token create —dry-run -H":              "token create",
		"token create —help -HELP":              "token create",
		"token create --help –help":             "token create",
		"-token a-secret -Help doc ls":          "doc ls",
		"-token -Help doc ls":                   "doc ls",
		"task create --title -show -json -help": "task create --title",
		"task create --title -json --help":      "task create --title",
		"token create --name -Help -json -H":    "token create --name -Help",
	} {
		g, rest, err := parseGlobals(strings.Fields(line))
		if err != nil || !g.help || g.token != "" || g.jsonOut || g.dryRun || strings.Join(rest, " ") != want {
			t.Errorf("%s: help=%v token=%q rest=%v err=%v; want help and %s", line, g.help, g.token, rest, err, want)
		}
	}
	// One refusal at a time, and never the value.
	for line, want := range map[string]string{
		"task create --title -json":                      "did you mean --json?",
		"token create --name -Help -json":                "did you mean --json?",
		"task create --title -show -json":                `flag "--title" needs a value`,
		"task create -json --title -show":                `flag "--title" needs a value`,
		"any command --password -show -token=a-secret":   `flag "--password" needs a value`,
		"any command --password -token=a-secret":         "did you mean --token?",
		"any command --password —token a-secret one two": "did you mean --token?",
	} {
		_, _, err := parseGlobals(strings.Fields(line))
		if err == nil || !strings.Contains(err.Error(), want) || strings.Contains(err.Error(), "a-secret") {
			t.Errorf("%s: err=%v; want %s and no value", line, err, want)
		}
	}
}
