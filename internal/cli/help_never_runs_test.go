package cli

import (
	"context"
	"encoding/json"
	"fmt"
	"io/fs"
	"maps"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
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

var (
	runsRe       = regexp.MustCompile(`return (run[A-Za-z0-9_]+)\(`)
	firstWordRe  = regexp.MustCompile(`(?m)^\s*if .*$`)
	comparedRe   = regexp.MustCompile(`\b(?:args|rest|tail)\[\d\] == "([a-z][a-z0-9-]*)"`)
	verbConstRe  = regexp.MustCompile(`(?m)^\s*(Verb\w+)\s*=\s*("[a-z-]+")`)
	verbUseRe    = regexp.MustCompile(`\bcloud\.Verb\w+\b`)
	commandToken = regexp.MustCompile(`^[a-z][a-z0-9-]*$`)
)

// dispatched reads a dispatcher's source: the words it picks a command by, in a
// `case "word":` or an `if args[0] == "word"`, and the handlers each may run. What
// it runs outside of both is under "".
func dispatched(body string) map[string][]string {
	found := map[string][]string{}
	add := func(word string, handlers [][]string) {
		if _, ok := found[word]; !ok {
			found[word] = nil
		}
		for _, h := range handlers {
			found[word] = append(found[word], h[1])
		}
	}
	block := func(words []string, text string) {
		for _, at := range firstWordRe.FindAllStringIndex(text, -1) {
			for _, word := range comparedRe.FindAllStringSubmatch(text[at[0]:at[1]], -1) {
				if h := runsRe.FindAllStringSubmatch(text[at[1]:], 1); h != nil {
					for _, before := range words {
						add(strings.TrimSpace(before+" "+word[1]), h)
					}
				}
			}
		}
		for _, word := range words {
			if word != "" {
				add(word, runsRe.FindAllStringSubmatch(text, -1))
			}
		}
	}
	cases := caseTokensRe.FindAllStringSubmatchIndex(body, -1)
	if cases == nil {
		block([]string{""}, body)
		return found
	}
	block([]string{""}, body[:cases[0][0]])
	for i, at := range cases {
		end := len(body)
		if i+1 < len(cases) {
			end = cases[i+1][0]
		}
		var words []string
		for _, word := range quotedRe.FindAllStringSubmatch(body[at[2]:at[3]], -1) {
			if commandToken.MatchString(word[1]) {
				words = append(words, word[1])
			}
		}
		block(words, body[at[1]:end])
	}
	return found
}

// commandsBelow follows the dispatchers from the handler down.
func commandsBelow(bodies map[string]string, handler string, path []string, found map[string][]string) {
	if len(path) > 5 {
		return
	}
	for words, handlers := range dispatched(bodies[handler]) {
		if handlers == nil && len(path) > 0 {
			continue // a flag's value, or a word this dispatcher answers itself
		}
		command := append(append([]string{}, path...), strings.Fields(words)...)
		found[strings.Join(command, " ")] = command
		for _, next := range handlers {
			if next != handler {
				commandsBelow(bodies, next, command, found)
			}
		}
	}
}

// everyCommand is every command bp can run, as words, by its top-level noun.
func everyCommand(t *testing.T) map[string][][]string {
	t.Helper()
	bodies := packageFuncBodies(t)
	// `cloud instance` picks some of its commands by constants.
	registry, err := os.ReadFile("cloud/registry.go")
	if err != nil {
		t.Fatal(err)
	}
	verbs := map[string]string{}
	for _, m := range verbConstRe.FindAllStringSubmatch(string(registry), -1) {
		verbs["cloud."+m[1]] = m[2]
	}
	for name, body := range bodies {
		bodies[name] = verbUseRe.ReplaceAllStringFunc(body, func(use string) string {
			if verbs[use] == "" {
				t.Fatalf("%s picks a command by %s, which was not read", name, use)
			}
			return verbs[use]
		})
	}
	found := map[string][]string{}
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
	if builtin < 600 || len(found)-builtin < 200 {
		t.Fatalf("read %d built-in commands and %d of the server's; the way they are read no longer fits the source",
			builtin, len(found)-builtin)
	}
	// Picked by an if, not a switch, and with a digit in the name.
	for _, command := range []string{"cloud instance decommission", "cloud instances archive", "doctor", "barkparks adopt", "barkparks remove", "barkparks backfill-media-sha1"} {
		if found[command] == nil {
			t.Fatalf("did not read %q; the way the commands are read no longer fits the source", command)
		}
	}
	for _, noun := range usageBuiltins {
		if found[noun] == nil && noun != "help" && noun != "server" {
			t.Fatalf("did not read %q, which usageBuiltins names", noun)
		}
	}
	byNoun := map[string][][]string{}
	for _, name := range slices.Sorted(maps.Keys(found)) {
		byNoun[found[name][0]] = append(byNoun[found[name][0]], found[name])
	}
	return byNoun
}

// waysToAsk is a page wanted alone, after arguments and flags, before them, before
// the command, and written together with other short flags.
func waysToAsk(command []string) [][]string {
	with := func(more ...string) []string { return append(append([]string{}, command...), more...) }
	if command[0] == "help" {
		return [][]string{with("--help"), with("-h"), with("-qh"), with("-help"), with("-Help"), with("-H")}
	}
	flags := append([]string{"one", "two", "three", "--yes"}, builtinPathCandidates(strings.Join(command, " "))...)
	capitals := [][]string{
		with("one", "-Help"),
		with("one", "two", "-HELP"),
		with("one", "-H"),
		with("--yes", "-Help"),
		append([]string{"--HELP"}, command...),
	}
	// Right after a flag that may take a value, as in --permissions -Help, it is one.
	if !strings.HasPrefix(command[len(command)-1], "-") {
		capitals = append(capitals, with("-Help"), with("--Help"), with("-H"))
	}
	return append(capitals, [][]string{
		with("--help"),
		with("-h"),
		with("one", "--help"),
		with("one", "two", "--help"),
		with(append(flags, "--help")...),
		with("--help", "one", "two", "three"),
		append([]string{"-h"}, command...),
		append([]string{"-qh"}, command...),
		with("-qh"),
		with("one", "-hv"),
		with("-qp", "-qh"),
		with("-p", "--", "--help"),
		with("-p", "--", "-qh"),
		with("-o", "table", "--help"), // as in a terminal, where bp writes more
		with("-help"),                 // one dash, as many type it
		with("one", "-help"),
		with("one", "two", "-help"),
		append([]string{"-help"}, command...),
	}...)
}

// refusedWays asks too, in a way that is refused.
var refusedWays = []string{"--help=1", "-h=1", "-qh=1", "-hv=1", "-hp=1", "-ph=1", "-help=1", "-p -help", "-p -h", "-p -qh", "-p -h=1", "-p -qh=1", "-p -- -h=1", "one -Help=1", "one -H=1"}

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
	// The working folder, and in it the home and the config this package's TestMain made.
	home, err := os.Getwd()
	if err != nil {
		t.Fatal(err)
	}
	home = realPath(t, home)
	for _, dir := range []string{os.Getenv("HOME"), os.Getenv("XDG_CONFIG_HOME")} {
		if below, err := filepath.Rel(home, realPath(t, dir)); err != nil || strings.HasPrefix(below, "..") {
			t.Fatalf("%s is not in %s, where the files are looked at", dir, home)
		}
	}
	files := filesBelow(t, home, realPath(t, page.Name()))
	if !strings.Contains(files, "config.json") {
		t.Fatalf("the config is not among the files looked at: %s", files)
	}
	for _, command := range commands {
		asks := waysToAsk(command)
		pages := len(asks)
		for _, way := range refusedWays {
			asks = append(asks, append(append([]string{}, command...), strings.Fields(way)...))
		}
		for i, args := range asks {
			said := "bp " + strings.Join(args, " ")
			fmt.Fprintln(stdout, "asking", said) // the last one named, if it never ends
			_ = page.Truncate(0)
			_, _ = page.Seek(0, 0)
			before := requests.Load()
			os.Stdout = page
			code := Execute(args)
			os.Stdout = stdout
			size, _ := page.Seek(0, 1)
			n := requests.Load() - before
			if i < pages && (n != 0 || code != exitOK || size == 0) {
				t.Errorf("%s: %d requests, exit %d, %d bytes on stdout; want 0, 0 and a page", said, n, code, size)
			}
			if i >= pages && (n != 0 || code != exitUsage) {
				t.Errorf("%s: %d requests, exit %d; want 0 and %d, a refusal", said, n, code, exitUsage)
			}
			if now := filesBelow(t, home, realPath(t, page.Name())); now != files {
				t.Errorf("%s: the files changed\nfrom %s\nto   %s", said, files, now)
				files = now
			}
		}
	}
}

func realPath(t *testing.T, path string) string {
	t.Helper()
	path, err := filepath.EvalSymlinks(path)
	if err != nil {
		t.Fatal(err)
	}
	return path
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
	for _, c := range []struct {
		args []string
		rest string
	}{
		{[]string{"search", "query", "--", "--help", "-h", "-qh", "-help"}, "[search query -- --help -h -qh -help]"},
		{[]string{"doc", "ls", "-p", "--", "--", "--help"}, "[doc ls -- --help]"},
		{[]string{"--token=--help", "doc", "patch", "--set=title=--help", "--set=note=-help"}, "[doc patch --set=title=--help --set=note=-help]"},
		{[]string{"search", "query", "-fixed", "-helper", "-do", "-qo", "-5"}, "[search query -fixed -helper -do -qo -5]"},
	} {
		if g, rest, err := parseGlobals(c.args); err != nil || g.help || fmt.Sprint(rest) != c.rest {
			t.Errorf("%v: help=%v rest=%v err=%v; want no help and %s", c.args, g.help, rest, err, c.rest)
		}
	}
	if g, _, err := parseGlobals([]string{"--token=--help", "whoami"}); err != nil || g.token != "--help" {
		t.Errorf("the token is %q, err=%v", g.token, err)
	}
}

// --help and -help ask in capital letters too, and so does -H.
func TestHelpInCapitals(t *testing.T) {
	for line, want := range map[string]string{
		"token create -Help":              "token create",
		"token create --Help":             "token create",
		"token create -HELP":              "token create",
		"token create --HELP":             "token create",
		"token create -H":                 "token create",
		"-Help token create":              "token create",
		"-H -Help token create":           "token create",
		"token create desk -Help":         "token create desk",
		"token create --json -Help":       "token create",
		"token create -o json -H":         "token create",
		"token create --label=one -Help":  "token create --label=one",
		"token create --label one -Help":  "token create --label one",
		"token create -p -- -Help":        "token create",
		"task create --title -Help -Help": "task create --title -Help",
	} {
		if g, rest, err := parseGlobals(strings.Fields(line)); err != nil || !g.help || strings.Join(rest, " ") != want {
			t.Errorf("%s: help=%v rest=%v err=%v; want help and %s", line, g.help, rest, err, want)
		}
	}
}

// Text in capitals stays text: after --, after =, right after a flag that may take
// a value, and in longer words.
func TestCapitalsAsText(t *testing.T) {
	for _, line := range []string{
		"search query -- -Help --Help -HELP --HELP -H",
		"task create --title=-Help --set=note=-H",
		"token create --name -Help",
		"token create --name --HELP",
		"token create --name -H",
		"token create --name -Help=1",
		"seed post -n -Help",
		"search query -Helper -HELPER -Hh -qH",
	} {
		if g, rest, err := parseGlobals(strings.Fields(line)); err != nil || g.help || strings.Join(rest, " ") != line {
			t.Errorf("%s: help=%v rest=%v err=%v; want the words as they are", line, g.help, rest, err)
		}
	}
	for _, word := range []string{"-Help", "--HELP", "-H"} {
		if g, _, err := parseGlobals([]string{"doc", "ls", "-p", word}); err != nil || g.help || g.project != word {
			t.Errorf("-p %s: help=%v project=%q err=%v; want it as the project", word, g.help, g.project, err)
		}
	}
}

// -h goes together with every one-letter global flag, and with no other letter.
func TestHelpTogetherWithEveryShortFlag(t *testing.T) {
	for letter := 'A'; letter <= 'z'; letter++ {
		flag := "-" + string(letter)
		if known, asks := valueFlags[flag] || boolFlags[flag], asksForHelp(flag+"h"); known != asks {
			t.Errorf("%s is a global flag: %v; %sh asks for help: %v", flag, known, flag, asks)
		}
	}
}
