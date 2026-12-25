package cli

import (
	"context"
	"encoding/json"
	"fmt"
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

// A long global flag written with one dash (-dry-run) is refused, and the refusal
// names the flag. Taken as text, `bp token create -dry-run` makes a token for
// somebody who asked for nothing to be sent.

const oneDashChildEnv = "BP_TEST_ONE_DASH_COMMANDS"

var wroteRe = regexp.MustCompile(`(?m)^wrote (\S+) (.+)$`)

// TestOneDashFlagCarriesNothingOut asks every command for a dry run, for JSON and
// for the version with one dash, and counts the commands that write.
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
	files := filesBelow(t, home, "")
	for _, command := range commands {
		for _, flag := range []string{"-dry-run", "-json", "-version"} {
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
				now := filesBelow(t, home, "")
				if sent != 0 || code != exitUsage || now != files {
					t.Errorf("bp %s: %d requests, exit %d, files changed: %v; want 0, %d and none",
						strings.Join(args, " "), sent, code, now != files, exitUsage)
				}
				files = now
			}
		}
	}
}

// Every long global flag, wherever it stands before "--".
func TestOneDashLongFlagIsRefused(t *testing.T) {
	long := 0
	for _, flags := range []map[string]bool{valueFlags, boolFlags} {
		for flag := range flags {
			if !strings.HasPrefix(flag, "--") || flag == "--help" {
				continue
			}
			long++
			typed := flag[1:]
			for _, args := range [][]string{
				{"search", "query", typed},
				{typed, "search", "query"},
				{"search", "query", typed + "=1"},
				{"doc", "patch", "--title", typed},
				{"doc", "ls", "-p", typed},
			} {
				if _, _, err := parseGlobals(args); err == nil || !strings.Contains(err.Error(), "did you mean "+flag+"?") {
					t.Errorf("%v: err=%v; want it refused with %q", args, err, "did you mean "+flag+"?")
				}
			}
		}
	}
	if long < 15 {
		t.Fatalf("only %d long global flags read", long)
	}
}

// What is still text.
func TestOneDashText(t *testing.T) {
	for _, args := range [][]string{
		{"search", "query", "--", "-dry-run", "-json"},
		{"doc", "patch", "--title=-dry-run", "--set=note=-json"},
		{"search", "query", "-json is broken", "-5", "-fixed", "-dry", "-jsonl", "-f"},
	} {
		if _, rest, err := parseGlobals(args); err != nil || fmt.Sprint(rest) != fmt.Sprint(args) {
			t.Errorf("%v: rest=%v err=%v; want it untouched", args, rest, err)
		}
	}
	if g, _, err := parseGlobals([]string{"--token=-json", "whoami"}); err != nil || g.token != "-json" {
		t.Errorf("the token is %q, err=%v", g.token, err)
	}
}
