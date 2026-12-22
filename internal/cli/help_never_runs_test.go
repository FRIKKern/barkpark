package cli

import (
	"context"
	"encoding/json"
	"fmt"
	"io/fs"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// `bp <any command> --help` prints help and carries nothing out: no request, no
// file, exit 0, the page on stdout. The commands are read out of the source, so a
// new one is here without being listed.
//
// Each noun gets a process of its own, with a time limit. All it can reach is a
// server in the same process that counts what it is asked: the saved servers point
// to it, and so does the proxy for every other host.

const helpChildEnv = "BP_TEST_HELP_COMMANDS"

var helpCommandToken = regexp.MustCompile(`^[a-z][a-z-]*$`)

// commandsBelow follows the dispatch switches from the handler down.
func commandsBelow(bodies map[string]string, handler string, path []string, found map[string][]string) {
	if len(path) > 5 {
		return
	}
	for token, next := range dispatchCaseHandlers(bodies[handler]) {
		if !helpCommandToken.MatchString(token) || next == handler {
			continue
		}
		command := append(append([]string{}, path...), token)
		found[strings.Join(command, " ")] = command
		commandsBelow(bodies, next, command, found)
	}
}

// everyCommand is every command bp can run, as words, by its top-level noun.
func everyCommand(t *testing.T) map[string][][]string {
	t.Helper()
	bodies := packageFuncBodies(t)
	found := map[string][]string{}
	for _, noun := range dispatchCaseVerbs(bodies["Execute"]) {
		found[noun] = []string{noun}
	}
	commandsBelow(bodies, "Execute", nil, found)
	for _, b := range nounBuiltins {
		command := []string{b.Noun, b.Verb}
		if strings.HasPrefix(b.GateHint, "--") {
			command = append(command, strings.Split(b.GateHint, "|")[0])
		}
		found[strings.Join(command, " ")] = command
	}
	for _, b := range siteVerbMatrix {
		for _, verb := range b.names() {
			for _, noun := range []string{"sites", "cloud site", "cloud sites"} {
				found[noun+" "+verb] = append(strings.Fields(noun), verb)
			}
		}
	}
	builtin := len(found)
	raw, err := os.ReadFile(fullManifest)
	if err != nil {
		t.Fatal(err)
	}
	m, err := manifest.Parse(raw)
	if err != nil {
		t.Fatal(err)
	}
	for _, noun := range m.Tree().Nouns {
		found[noun.Name] = []string{noun.Name}
		for _, c := range noun.Verbs {
			found[noun.Name+" "+c.Verb] = []string{noun.Name, c.Verb}
		}
	}
	// Fewer means that the reading broke, not that bp lost commands.
	if builtin < 300 || len(found)-builtin < 80 {
		t.Fatalf("read %d built-in commands and %d of the server's; the way they are read no longer fits the source",
			builtin, len(found)-builtin)
	}
	delete(found, "help")
	byNoun := map[string][][]string{}
	for _, command := range found {
		byNoun[command[0]] = append(byNoun[command[0]], command)
	}
	return byNoun
}

// asksForHelp is the ways to ask: alone, after arguments and flags, and before them.
func asksForHelp(command []string) [][]string {
	with := func(more ...string) []string { return append(append([]string{}, command...), more...) }
	flags := append([]string{"one", "two", "three", "--yes"}, builtinPathCandidates(strings.Join(command, " "))...)
	return [][]string{
		with("--help"),
		with("-h"),
		with("one", "--help"),
		with("one", "two", "--help"),
		with(append(flags, "--help")...),
		with("--help", "one", "two", "three"),
	}
}

func TestHelpCarriesNothingOut(t *testing.T) {
	if os.Getenv(helpChildEnv) != "" {
		t.Skip("this is the process that asks")
	}
	manifestFile, err := filepath.Abs(fullManifest)
	if err != nil {
		t.Fatal(err)
	}
	for noun, commands := range everyCommand(t) {
		t.Run(noun, func(t *testing.T) {
			t.Parallel()
			home := t.TempDir()
			ask, err := json.Marshal(commands)
			if err != nil {
				t.Fatal(err)
			}
			ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
			defer cancel()
			child := exec.CommandContext(ctx, os.Args[0], "-test.run=^TestHelpChild$", "-test.v")
			child.Dir = home
			child.Env = []string{
				helpChildEnv + "=" + string(ask), "HOME=" + home, "XDG_CONFIG_HOME=" + home,
				"TMPDIR=" + home, "PATH=" + home, "BARKPARK_MANIFEST=" + manifestFile,
				"HCLOUD_TOKEN=synthetic", "BARKPARK_DNS_HCLOUD_TOKEN=synthetic",
			}
			said, err := child.CombinedOutput()
			if err != nil {
				t.Errorf("%v\n%s", err, said)
			}
		})
	}
}

func TestHelpChild(t *testing.T) {
	ask := os.Getenv(helpChildEnv)
	if ask == "" {
		t.Skip("run by TestHelpCarriesNothingOut")
	}
	var commands [][]string
	if err := json.Unmarshal([]byte(ask), &commands); err != nil {
		t.Fatal(err)
	}
	sort.Slice(commands, func(i, j int) bool { return fmt.Sprint(commands[i]) < fmt.Sprint(commands[j]) })

	var requests atomic.Int64
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		requests.Add(1)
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
	// Read back where bp will go, before it is asked anything.
	cfg, err := LoadConfig()
	if err != nil {
		t.Fatal(err)
	}
	ctx, _ := resolveContextProv(globals{})
	if ctx.Server != server.URL || cfg.CloudURL != server.URL {
		t.Fatalf("bp would go to %q and %q, not to the server of this test", ctx.Server, cfg.CloudURL)
	}

	stdout := os.Stdout
	page, err := os.CreateTemp("", "page")
	if err != nil {
		t.Fatal(err)
	}
	files := filesBelow(t, os.Getenv("HOME"), page.Name())
	for _, command := range commands {
		for _, args := range asksForHelp(command) {
			said := "bp " + strings.Join(args, " ")
			fmt.Fprintln(stdout, "asking", said) // the last one named, if it never ends
			_ = page.Truncate(0)
			_, _ = page.Seek(0, 0)
			before := requests.Load()
			os.Stdout = page
			code := Execute(args)
			os.Stdout = stdout
			size, _ := page.Seek(0, 1)
			if n := requests.Load() - before; n != 0 || code != exitOK || size == 0 {
				t.Errorf("%s: %d requests, exit %d, %d bytes on stdout; want 0, 0 and a page", said, n, code, size)
			}
			if now := filesBelow(t, os.Getenv("HOME"), page.Name()); now != files {
				t.Errorf("%s: the files changed\nfrom %s\nto   %s", said, files, now)
				files = now
			}
		}
	}
}

// filesBelow names every file with its size and time.
func filesBelow(t *testing.T, dir, but string) string {
	t.Helper()
	var all []string
	err := filepath.WalkDir(dir, func(path string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() || path == but {
			return err
		}
		info, err := d.Info()
		if err == nil {
			all = append(all, fmt.Sprintf("%s %d %d", path, info.Size(), info.ModTime().UnixNano()))
		}
		return err
	})
	if err != nil {
		t.Fatal(err)
	}
	return strings.Join(all, "; ")
}

// A `--help` that is somebody's text is not a request for help.
func TestHelpAsText(t *testing.T) {
	g, rest, err := parseGlobals([]string{"search", "query", "--", "--help"})
	if err != nil || g.help || fmt.Sprint(rest) != "[search query -- --help]" {
		t.Errorf("after --: help=%v rest=%v err=%v", g.help, rest, err)
	}
	g, rest, err = parseGlobals([]string{"--token=--help", "doc", "patch", "--set=title=--help"})
	if err != nil || g.help || g.token != "--help" || fmt.Sprint(rest) != "[doc patch --set=title=--help]" {
		t.Errorf("as a value: help=%v token=%q rest=%v err=%v", g.help, g.token, rest, err)
	}
}
