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
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// `bp <any command> --dry-run` sends no write and changes no file. A command that
// cannot show what it would do refuses with exit 2; it does not run.
//
// The commands are read out of the source, so a new one is here without being
// listed. Each noun gets a process of its own, and all it can reach is a server in
// that process, which counts the writes.

const dryRunChildEnv = "BP_TEST_DRY_RUN_COMMANDS"

// carriedOutDespiteDryRun are the commands that wrote, or changed a file, with
// --dry-run when this test was made. They have no preview, so each refuses, with
// any arguments. One that gets a preview leaves this list.
var carriedOutDespiteDryRun = []string{
	"attach", "chat unarchive", "cloud rollout halt", "cloud rollout resume",
	"cloud site build", "cloud site cancel", "cloud site delete", "cloud site deploy", "cloud site rm", "cloud site rollback",
	"cloud sites build", "cloud sites cancel", "cloud sites delete", "cloud sites deploy", "cloud sites rm", "cloud sites rollback",
	"cloud token revoke", "cloud token rm", "cloud tokens revoke", "cloud tokens rm",
	"instance init", "logout", "paper new", "provider remove",
	"sites cancel", "sites delete", "sites rm", "sites rollback", "use",
}

var (
	dryRunsRe       = regexp.MustCompile(`return (run[A-Za-z0-9_]+)\(`)
	dryFirstWordRe  = regexp.MustCompile(`(?m)^\s*if .*$`)
	dryComparedRe   = regexp.MustCompile(`\b(?:args|rest|tail)\[\d\] == "([a-z][a-z0-9-]*)"`)
	dryCommandToken = regexp.MustCompile(`^[a-z][a-z0-9-]*$`)
)

// dryDispatched reads a dispatcher's source: the words it picks a command by, in a
// `case "word":` or an `if args[0] == "word"`, and the handlers each may run. What
// it runs outside of both is under "".
func dryDispatched(body string) map[string][]string {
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
		for _, at := range dryFirstWordRe.FindAllStringIndex(text, -1) {
			for _, word := range dryComparedRe.FindAllStringSubmatch(text[at[0]:at[1]], -1) {
				if h := dryRunsRe.FindAllStringSubmatch(text[at[1]:], 1); h != nil {
					for _, before := range words {
						add(strings.TrimSpace(before+" "+word[1]), h)
					}
				}
			}
		}
		for _, word := range words {
			if word != "" {
				add(word, dryRunsRe.FindAllStringSubmatch(text, -1))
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
			if dryCommandToken.MatchString(word[1]) {
				words = append(words, word[1])
			}
		}
		block(words, body[at[1]:end])
	}
	return found
}

// dryCommandsBelow follows the dispatchers from the handler down.
func dryCommandsBelow(bodies map[string]string, handler string, path []string, found map[string][]string) {
	if len(path) > 5 {
		return
	}
	for words, handlers := range dryDispatched(bodies[handler]) {
		if handlers == nil && len(path) > 0 {
			continue // a flag's value, or a word this dispatcher answers itself
		}
		command := append(append([]string{}, path...), strings.Fields(words)...)
		found[strings.Join(command, " ")] = command
		for _, next := range handlers {
			if next != handler {
				dryCommandsBelow(bodies, next, command, found)
			}
		}
	}
}

// (Read the same way as in help_never_runs_test.go, #37536: one copy when that is in.)
//
// dryEveryCommand is every command bp can run, as words, by its top-level noun.
func dryEveryCommand(t *testing.T) map[string][][]string {
	t.Helper()
	bodies := packageFuncBodies(t)
	found := map[string][]string{}
	dryCommandsBelow(bodies, "Execute", nil, found)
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
	for _, command := range []string{"doctor", "barkparks adopt", "barkparks remove", "barkparks backfill-media-sha1"} {
		if found[command] == nil {
			t.Fatalf("did not read %q; the way the commands are read no longer fits the source", command)
		}
	}
	byNoun := map[string][][]string{}
	for _, command := range found {
		byNoun[command[0]] = append(byNoun[command[0]], command)
	}
	return byNoun
}

var dryRunSaidRe = regexp.MustCompile(`(?m)^(wrote|changed a file|ran without a preview): (.+)$`)

func TestDryRunCarriesNothingOut(t *testing.T) {
	if os.Getenv(dryRunChildEnv) != "" {
		t.Skip("this is the process that asks")
	}
	manifestFile, err := filepath.Abs(fullManifest)
	if err != nil {
		t.Fatal(err)
	}
	byNoun := dryEveryCommand(t)
	asked := map[string]bool{}
	for _, commands := range byNoun {
		for _, command := range commands {
			asked[strings.Join(command, " ")] = true
		}
	}
	for _, command := range carriedOutDespiteDryRun {
		if !asked[command] {
			t.Errorf("bp %s is listed here, and is not a command", command)
		}
	}
	var mu sync.Mutex
	did := map[string]map[string]bool{}
	t.Run("commands", func(t *testing.T) {
		for noun, commands := range byNoun {
			t.Run(noun, func(t *testing.T) {
				t.Parallel()
				home := t.TempDir()
				ask, err := json.Marshal(commands)
				if err != nil {
					t.Fatal(err)
				}
				ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
				defer cancel()
				child := exec.CommandContext(ctx, os.Args[0], "-test.run=^TestDryRunChild$", "-test.v")
				child.Dir = home
				child.Env = []string{
					dryRunChildEnv + "=" + string(ask), "HOME=" + home, "XDG_CONFIG_HOME=" + home,
					"TMPDIR=" + home, "PATH=" + home, "BARKPARK_MANIFEST=" + manifestFile,
					"HCLOUD_TOKEN=synthetic", "BARKPARK_DNS_HCLOUD_TOKEN=synthetic",
				}
				said, err := child.CombinedOutput()
				if err != nil {
					t.Errorf("%v\n%s", err, said)
				}
				mu.Lock()
				defer mu.Unlock()
				for _, m := range dryRunSaidRe.FindAllStringSubmatch(string(said), -1) {
					if did[m[1]] == nil {
						did[m[1]] = map[string]bool{}
					}
					did[m[1]][m[2]] = true
				}
			})
		}
	})
	for what, commands := range did {
		var names []string
		for name := range commands {
			names = append(names, name)
		}
		slices.Sort(names)
		t.Errorf("with --dry-run %d of %d commands %s: %s", len(names), len(asked), what, strings.Join(names, ", "))
	}
}

func TestDryRunChild(t *testing.T) {
	ask := os.Getenv(dryRunChildEnv)
	if ask == "" {
		t.Skip("run by TestDryRunCarriesNothingOut")
	}
	var commands [][]string
	if err := json.Unmarshal([]byte(ask), &commands); err != nil {
		t.Fatal(err)
	}
	var mu sync.Mutex
	var wrote []string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet && r.Method != http.MethodHead && r.Method != http.MethodConnect {
			mu.Lock()
			wrote = append(wrote, r.Method+" "+r.URL.Path)
			mu.Unlock()
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{}`))
	}))
	defer server.Close()
	for _, name := range []string{"HTTP_PROXY", "HTTPS_PROXY", "HCLOUD_ENDPOINT", "BARKPARK_CONTROL_URL", "BARKPARK_CLI_RELEASE_BASE"} {
		t.Setenv(name, server.URL)
	}
	home, err := os.Getwd()
	if err != nil {
		t.Fatal(err)
	}
	for _, command := range commands {
		name := strings.Join(command, " ")
		for _, more := range [][]string{{}, {"one"}, {"one", "two"}, {"one", "--yes"}} {
			// Signed in again each time: a command before may have changed it.
			if err := SaveConfig(&Config{
				Server: server.URL, Token: "synthetic", CloudURL: server.URL, CloudToken: "synthetic",
				KnownServers: []ServerEntry{{Name: "one", Server: server.URL, Token: "synthetic"}},
			}); err != nil {
				t.Fatal(err)
			}
			if ctx, _ := resolveContextProv(globals{}); ctx.Server != server.URL {
				t.Fatalf("bp would go to %q, not to the server of this test", ctx.Server)
			}
			mu.Lock()
			wrote = nil
			mu.Unlock()
			before := dryRunFiles(t, home)
			args := append(append(append([]string{}, command...), more...), "--dry-run")
			done := make(chan int, 1)
			go func() { done <- Execute(args) }()
			code := -1
			select {
			case code = <-done:
			case <-time.After(3 * time.Second): // it follows something, and does not end by itself
			}
			mu.Lock()
			sent := wrote
			mu.Unlock()
			if len(sent) > 0 {
				fmt.Printf("\nwrote: %s\n", name)
				t.Errorf("bp %s sent %v", strings.Join(args, " "), sent)
			}
			if after := dryRunFiles(t, home); after != before {
				fmt.Printf("\nchanged a file: %s\n", name)
				t.Errorf("bp %s changed the files\nfrom %s\nto   %s", strings.Join(args, " "), before, after)
			}
			if code != exitUsage && slices.Contains(carriedOutDespiteDryRun, name) {
				fmt.Printf("\nran without a preview: %s\n", name)
				t.Errorf("bp %s: exit %d; want %d, a refusal", strings.Join(args, " "), code, exitUsage)
			}
		}
	}
}

// dryRunFiles names every file below dir with its content's size and time, but the
// key of the session, which bp makes for a read too.
func dryRunFiles(t *testing.T, dir string) string {
	t.Helper()
	var all []string
	err := filepath.WalkDir(dir, func(path string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() || d.Name() == "session.key" {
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

// Decommission has a dry run of its own. As a person types it, the flag is a global
// one, so what reaches the command is only g.dryRun.
func TestDecommissionDryRunAsTyped(t *testing.T) {
	for _, tc := range [][]string{
		{"cloud", "instance", "decommission", "okey.barkpark.cloud"},
		{"cloud", "hetzner", "instance", "decommission", "okey.barkpark.cloud"},
	} {
		t.Run(strings.Join(tc, " "), func(t *testing.T) {
			f := decommFakeHetzner(t)
			cp := newFakeCP(t, []cpBarkpark{{ID: "row-1", Slug: "okey", Host: "192.0.2.9", DNSLabel: "okey", URL: "https://okey.barkpark.cloud", Mode: "managed"}})
			swapHzStdin(t, strings.NewReader(""))
			args := append(append([]string{}, tc...), "--dry-run", "--yes", "-o", "json", "--control-url", cp.srv.URL, "--worker-token", "wtok")
			stdout, stderr := captureStreams(t, args)
			if m := append(hzMutations(f), cpMutations(cp)...); len(m) != 0 {
				t.Errorf("the dry run changed: %v", m)
			}
			if !strings.Contains(stdout, `"dry_run":true`) {
				t.Errorf("no plan: stdout=%s stderr=%s", stdout, stderr)
			}
		})
	}
	t.Run("azure", func(t *testing.T) {
		f, azure := decommFakeAzure(t)
		swapHzStdin(t, strings.NewReader(""))
		stdout, stderr := captureStreams(t, []string{"cloud", "instance", "decommission", "--provider", "azure", "web-1.barkpark.cloud", "--direct", "--dry-run", "--yes", "-o", "json"})
		if _, err := azure.IP(context.Background(), "web-1"); err != nil {
			t.Errorf("the dry run deleted the VM: %v", err)
		}
		if m := hzMutations(f); len(m) != 0 {
			t.Errorf("the dry run changed DNS: %v", m)
		}
		if !strings.Contains(stdout, `"dry_run":true`) {
			t.Errorf("no plan: stdout=%s stderr=%s", stdout, stderr)
		}
	})
}
