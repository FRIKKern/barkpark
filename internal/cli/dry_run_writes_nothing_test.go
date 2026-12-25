package cli

import (
	"archive/tar"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"io/fs"
	"maps"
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

// `bp <any command> --dry-run` sends no write and changes no file. A built-in
// without a dry run refuses with exit 2 and asks no server for anything.
//
// The commands are read out of the source (everyCommand), so a new one is here
// without being listed. Each noun gets a process of its own, and all it can reach is
// a server in that process, which counts what it is asked. The order is fixed.

const dryRunChildEnv = "BP_TEST_DRY_RUN_COMMANDS"

var dryRunSaidRe = regexp.MustCompile(`(?m)^(wrote|changed a file|was not refused): (.+)$`)

func TestDryRunCarriesNothingOut(t *testing.T) {
	if os.Getenv(dryRunChildEnv) != "" {
		t.Skip("this is the process that asks")
	}
	manifestFile, err := filepath.Abs(fullManifest)
	if err != nil {
		t.Fatal(err)
	}
	byNoun := everyCommand(t)
	asked := map[string]bool{}
	for _, commands := range byNoun {
		for _, command := range commands {
			asked[strings.Join(command, " ")] = true
		}
	}
	for command := range dryRunBuiltins {
		if !asked[command] && command != "setup agent install" { // read from no switch; TestDryRunShowsThePlan runs it
			t.Errorf("bp %s is marked in dryRunBuiltins, and is not a command", command)
		}
	}
	var mu sync.Mutex
	did := map[string]map[string]bool{}
	t.Run("commands", func(t *testing.T) {
		for _, noun := range slices.Sorted(maps.Keys(byNoun)) {
			t.Run(noun, func(t *testing.T) {
				t.Parallel()
				home := t.TempDir()
				ask, err := json.Marshal(byNoun[noun])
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
				if !strings.Contains(string(said), "--- PASS: TestDryRunChild") {
					t.Errorf("the process did not run TestDryRunChild, so nothing was asked:\n%s", said)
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
	for _, what := range slices.Sorted(maps.Keys(did)) {
		names := slices.Sorted(maps.Keys(did[what]))
		t.Errorf("with --dry-run %d of %d commands: %s: %s", len(names), len(asked), what, strings.Join(names, ", "))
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
	server := newDryRunServer(t)
	home, err := os.Getwd()
	if err != nil {
		t.Fatal(err)
	}
	for _, command := range commands {
		name := strings.Join(command, " ")
		for _, more := range [][]string{{}, {"one"}, {"one", "two"}, {"one", "--yes"}} {
			server.signIn(t) // again each time: a command before may have changed it
			server.asked()
			before := dryRunFiles(t, home)
			args := append(append(append([]string{}, command...), more...), "--dry-run")
			said := "bp " + strings.Join(args, " ")
			done := make(chan int, 1)
			go func() { done <- Execute(args) }()
			code := -1
			select {
			case code = <-done:
			case <-time.After(20 * time.Second):
				t.Fatalf("%s did not end", said)
			}
			reads, writes := server.asked()
			if len(writes) > 0 {
				fmt.Printf("\nwrote: %s\n", name)
				t.Errorf("%s sent %v", said, writes)
			}
			if after := dryRunFiles(t, home); after != before {
				fmt.Printf("\nchanged a file: %s\n", name)
				t.Errorf("%s changed the files\nfrom %s\nto   %s", said, before, after)
			}
			if dryRunMustRefuse(command) && (code != exitUsage || len(reads) > 0) {
				fmt.Printf("\nwas not refused: %s\n", name)
				t.Errorf("%s: exit %d, asked for %v; want %d and nothing", said, code, reads, exitUsage)
			}
			if strings.HasPrefix(name, "cmux hook") && code != exitOK {
				t.Errorf("%s: exit %d; Claude Code runs it, so it is always 0", said, code)
			}
		}
	}
}

// dryRunMustRefuse is true for a command bp carries itself and has not marked. It
// does not ask dry_run.go which commands those are.
func dryRunMustRefuse(command []string) bool {
	name := strings.Join(command, " ")
	for _, b := range nounBuiltins {
		if name == b.Noun+" "+b.Verb && b.When == nil || strings.HasPrefix(b.GateHint, "--") && name == b.Noun+" "+b.Verb+" "+strings.Split(b.GateHint, "|")[0] {
			return !b.DryRun
		}
	}
	if !slices.Contains(usageBuiltins, command[0]) || slices.Contains([]string{"task", "server", "help"}, command[0]) || name == "chat approve" {
		return false // the server's
	}
	_, marked := dryRunBuiltins[strings.TrimSuffix(name, " help")]
	return !marked && !strings.HasPrefix(name, "cmux hook ")
}

// dryRunServer holds a little of everything, so that a command has something to
// write, and records what it is asked.
type dryRunServer struct {
	url           string
	mu            sync.Mutex
	reads, writes []string
}

const dryRunFleet = `{"barkparks":[{"id":"` + testInstanceID + `","name":"okey","slug":"okey","mode":"managed","host":"192.0.2.9","url":"https://okey.barkpark.cloud","status":"live"}]}`

func newDryRunServer(t *testing.T) *dryRunServer {
	t.Helper()
	s := &dryRunServer{}
	nothing, err := os.Open(os.DevNull)
	if err != nil {
		t.Fatal(err)
	}
	stdin := os.Stdin
	os.Stdin = nothing // cmux hook reads it to its end
	t.Cleanup(func() { os.Stdin = stdin; _ = nothing.Close() })
	doc := `{"_id":"a","_type":"post","_rev":"r1","title":"A"}`
	schema := `{"name":"post","title":"Post","fields":[{"name":"title","type":"string"}]}`
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.Copy(io.Discard, r.Body)
		s.mu.Lock()
		if r.Method == http.MethodGet || r.Method == http.MethodHead || r.Method == http.MethodConnect {
			s.reads = append(s.reads, r.Method+" "+r.URL.Path)
		} else {
			s.writes = append(s.writes, r.Method+" "+r.URL.Path)
		}
		s.mu.Unlock()
		w.Header().Set("Content-Type", "application/json")
		path := strings.TrimPrefix(r.URL.Path, "/w/default/p/default")
		answer := `{}`
		switch {
		case r.Method == http.MethodConnect:
			w.WriteHeader(http.StatusBadGateway)
		case r.Method != http.MethodGet:
			answer = `{"ok":true,"result":{"id":"a","deleted":"a"},"results":[{"id":"a"},{"id":"a"}],"doc":{"doc_id":"task-a","claim":{"epoch":1}},"name":"post","token":"t","tables":1,"total_rows":1}`
		case path == "/v1/schemas/production/post":
			answer = `{"schema":` + schema + `}`
		case strings.HasPrefix(path, "/v1/schemas/"):
			answer = `{"definition":"stored","schemas":[` + schema + `]}`
		case strings.HasPrefix(path, "/v1/data/query/"):
			answer = `{"result":{"count":1,"documents":[` + doc + `]}}`
		case strings.HasPrefix(path, "/v1/data/doc/production/task/"):
			w.WriteHeader(http.StatusNotFound)
		case strings.HasPrefix(path, "/v1/data/doc/"):
			answer = `{"result":` + doc + `}`
		case strings.HasPrefix(path, "/v1/data/export/"):
			answer = `{"_id":"z","_type":"post"}` + "\n"
		case strings.HasPrefix(path, "/v1/media/"):
			answer = `{"result":{"assets":[],"hasMore":false}}`
		case path == "/v1/tasks":
			answer = `{"docs":[{"doc_id":"task-a","title":"Task A","lifecycle_status":"open","kind":"task","priority":1,"labels":["proj:alpha"],"inserted_at":"2026-07-01T00:00:00Z","updated_at":"2026-07-01T00:00:00Z"}]}`
		case path == "/v1/tasks/prime":
			answer = `{"counts":{"open":1},"recent_events":[],"ready":[{"doc_id":"task-a"}]}`
		case path == "/v1/barkparks":
			answer = dryRunFleet
		case strings.HasPrefix(path, "/v1/sites/"):
			answer = `{"site":{"id":"` + reconcileSiteA + `","name":"s","doc_type":"paper"}}`
		case strings.Contains(path, "/webhooks"):
			answer = reconcileListEnvelope("[]", "[]")
		case path == "/api/workspaces":
			answer = `{"workspaces":[{"slug":"default","name":"Default"}]}`
		}
		_, _ = io.WriteString(w, answer)
	}))
	t.Cleanup(server.Close)
	s.url = server.URL
	for _, name := range []string{"HTTP_PROXY", "HTTPS_PROXY", "HCLOUD_ENDPOINT", "BARKPARK_CONTROL_URL", "BARKPARK_CLI_RELEASE_BASE"} {
		t.Setenv(name, server.URL)
	}
	return s
}

// signIn saves the server of the test, and a second name for it, as the only ones.
func (s *dryRunServer) signIn(t *testing.T) {
	t.Helper()
	if err := SaveConfig(&Config{
		Server: s.url, Token: "synthetic", CloudURL: s.url, CloudToken: "synthetic",
		KnownServers: []ServerEntry{
			{Name: "one", Server: s.url, Token: "synthetic"},
			{Name: "two", Server: strings.Replace(s.url, "127.0.0.1", "localhost", 1), Token: "synthetic"},
		},
	}); err != nil {
		t.Fatal(err)
	}
	if ctx, _ := resolveContextProv(globals{}); ctx.Server != s.url {
		t.Fatalf("bp would go to %q, not to the server of this test", ctx.Server)
	}
}

// asked is what the server was asked since the last time.
func (s *dryRunServer) asked() (reads, writes []string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	reads, writes, s.reads, s.writes = s.reads, s.writes, nil, nil
	return reads, writes
}

// dryRunFiles names every file below dir with its size and time.
func dryRunFiles(t *testing.T, dir string) string {
	t.Helper()
	var all []string
	err := filepath.WalkDir(dir, func(path string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() {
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

// dryRunCase is one marked command as somebody would type it. writes is true when
// the test also runs it without --dry-run, to see that there was something to write.
type dryRunCase struct {
	args   []string
	plan   string
	writes bool
}

var dryRunCases = map[string]dryRunCase{
	"task create":         {[]string{"task", "create", "--title", "x"}, `"title":"x"`, true},
	"token create":        {[]string{"token", "create", "x", "--permissions", "read"}, "/v1/tokens", true},
	"doc duplicate":       {[]string{"doc", "duplicate", "post", "a"}, "/v1/data/mutate/production", true},
	"doc delete":          {[]string{"doc", "delete", "post", "a", "b"}, "would delete  b", true},
	"doc patch":           {[]string{"doc", "patch", "post", "a", "--unset", "title"}, `"unset"`, true},
	"doc groq":            {[]string{"doc", "groq", `*[_type == "post"]`}, "/v1/data/groq/production", false},
	"media upload":        {[]string{"media", "upload", "a.txt", "b.txt"}, "would upload  a.txt", true},
	"schema pull":         {[]string{"schema", "pull", "pulled"}, "would write 1 schema(s)", true},
	"schema push":         {[]string{"schema", "push", "schemas"}, "dry run: nothing was written", true},
	"import":              {[]string{"import", "docs.ndjson"}, "docs.ndjson", true},
	"migrate":             {[]string{"migrate", "one", "two", "--include-schemas"}, "post", true},
	"onramp":              {[]string{"onramp", "agents-md", "--write"}, "AGENTS.md", true},
	"uninstall":           {[]string{"uninstall"}, "would remove", true},
	"setup":               {[]string{"setup", "--target", "connect", "--server", "http://127.0.0.1:1"}, "would connect", false},
	"dev pull":            {[]string{"dev", "pull", "one", "two", "default/production"}, "DRY RUN", false},
	"cmux dispatch":       {[]string{"cmux", "dispatch", "--claim"}, "BARKPARK_TASK=task-a", false},
	"cmux hook":           {[]string{"cmux", "hook", "SessionStart"}, "would claim task-a", true},
	"cloud deploy":        {[]string{"cloud", "deploy", "okey"}, "self-update", false},
	"setup agent install": {[]string{"setup", "agent", "install", "--api-dir", "."}, "would write", false},

	"cloud instance authority": {[]string{"cloud", "instance", "authority"}, "would GET", false},
	"cloud support add":        {[]string{"cloud", "support", "add", "okey"}, "DRY RUN", false},
	"cloud support refresh":    {[]string{"cloud", "support", "refresh", "okey"}, "DRY RUN", false},
	"cloud support remove":     {[]string{"cloud", "support", "remove", "okey"}, "DRY RUN", false},
	"cloud webhook reconcile":  {[]string{"cloud", "webhook", "reconcile", "okey"}, "would update", true},
	"cloud workspace export":   {[]string{"cloud", "workspace", "export", "default"}, "would GET", false},
	"cloud workspace import":   {[]string{"cloud", "workspace", "import", "default", "--file", "bundle.tar"}, "would POST", true},
	"cloud workspace ls":       {[]string{"cloud", "workspace", "ls"}, "would GET", false},
}

// dryRunCanonical is the name in dryRunCases of a command that has more names.
func dryRunCanonical(name string) string {
	return strings.NewReplacer(
		"cloud hetzner instances", "cloud hetzner instance", "cloud instances", "cloud instance",
		"cloud supports", "cloud support", "cloud webhooks", "cloud webhook", "cloud workspaces", "cloud workspace",
	).Replace(name)
}

var dryRunOtherNames = map[string]string{
	"cloud support rm": "cloud support remove", "cloud support delete": "cloud support remove",
	"cloud workspace list": "cloud workspace ls",
}

// Every marked command shows its plan, sends no write and changes no file, with and
// without --yes, against a server that has something for it to write to.
func TestDryRunShowsThePlan(t *testing.T) {
	manifestFile, err := filepath.Abs(fullManifest)
	if err != nil {
		t.Fatal(err)
	}
	marked := map[string]bool{}
	for name := range dryRunBuiltins {
		marked[name] = true
	}
	for _, b := range nounBuiltins {
		if b.DryRun {
			marked[b.Noun+" "+b.Verb] = true
		}
	}
	for _, name := range slices.Sorted(maps.Keys(marked)) {
		if strings.HasPrefix(name, "cloud") && strings.Contains(name, "instance") && !strings.HasSuffix(name, "authority") {
			continue // TestDecommissionDryRunAsTyped
		}
		canonical := dryRunCanonical(name)
		if other := dryRunOtherNames[canonical]; other != "" {
			canonical = other
		}
		c, ok := dryRunCases[canonical]
		if !ok {
			t.Errorf("bp %s is marked and has no case in dryRunCases", name)
			continue
		}
		t.Run(name, func(t *testing.T) {
			work := t.TempDir()
			t.Chdir(work)
			for _, env := range []string{"HOME", "XDG_CONFIG_HOME", "TMPDIR", "PATH"} {
				t.Setenv(env, work)
			}
			t.Setenv("BARKPARK_MANIFEST", manifestFile)
			t.Setenv("BARKPARK_TASK", "task-a")
			t.Setenv("BP_CMUX_DEBUG", "")
			dryRunWorkFiles(t)
			server := newDryRunServer(t)
			args := append(strings.Fields(name), c.args[len(strings.Fields(canonical)):]...)
			for _, more := range [][]string{{"--dry-run"}, {"--dry-run", "--yes"}} {
				server.signIn(t)
				server.asked()
				before := dryRunFiles(t, work)
				stdout, stderr, code := captureExecuteArgv(t, append(append(append([]string{}, args...), more...), "-o", "table")...)
				if code != exitOK || !strings.Contains(stdout+stderr, c.plan) {
					t.Errorf("%v: exit %d; want 0 and %q in\n%s%s", more, code, c.plan, stdout, stderr)
				}
				if _, writes := server.asked(); len(writes) > 0 {
					t.Errorf("%v sent %v", more, writes)
				}
				if after := dryRunFiles(t, work); after != before {
					t.Errorf("%v changed the files\nfrom %s\nto   %s", more, before, after)
				}
			}
			if !c.writes {
				return
			}
			before := dryRunFiles(t, work)
			stdout, stderr, _ := captureExecuteArgv(t, append(args, "--yes", "-o", "table")...)
			if _, writes := server.asked(); len(writes) == 0 && dryRunFiles(t, work) == before {
				t.Errorf("without --dry-run it wrote nothing either, so this case shows nothing:\n%s%s", stdout, stderr)
			}
		})
	}
}

// dryRunWorkFiles are the files the cases name.
func dryRunWorkFiles(t *testing.T) {
	t.Helper()
	if err := os.Mkdir("schemas", 0o755); err != nil {
		t.Fatal(err)
	}
	for name, body := range map[string]string{
		"a.txt": "a", "b.txt": "b", "mix.exs": "", "docs.ndjson": `{"_id":"a","_type":"post","title":"A"}` + "\n",
		"schemas/page.json": `{"name":"page","title":"Page","fields":[{"name":"title","type":"string"}]}`,
	} {
		if err := os.WriteFile(name, []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	f, err := os.Create("bundle.tar")
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if err := tar.NewWriter(f).Close(); err != nil {
		t.Fatal(err)
	}
}

// These wrote with --dry-run, or start something that does. Each is refused before
// anything is asked, with what it needs to go through otherwise.
func TestDryRunRefusesByName(t *testing.T) {
	manifestFile, err := filepath.Abs(fullManifest)
	if err != nil {
		t.Fatal(err)
	}
	work := t.TempDir()
	t.Chdir(work)
	t.Setenv("XDG_CONFIG_HOME", work)
	t.Setenv("BARKPARK_MANIFEST", manifestFile)
	server := newDryRunServer(t)
	for _, line := range []string{
		"cloud update okey", "cloud rollback okey", "cloud rollout halt", "cloud rollout resume",
		"cloud hetzner server delete bp-okey-1", "cloud instance decommission okey --provider fake",
		"task next me --frontier", "paper new x", "paper push x", "use one", "logout", "whoami",
		"setup", "setup --yes", "setup agent run", "setup agent print", "setup agent", "setup other", "cloud workspace", "cmux", "cmux install",
		"sites env set shop KEY=synthetic-secret", "cloud site env set shop KEY=synthetic-secret", "login synthetic-secret",
	} {
		t.Run(line, func(t *testing.T) {
			server.signIn(t)
			server.asked()
			before := dryRunFiles(t, work)
			stdout, stderr, code := captureExecuteArgv(t, append(strings.Fields(line), "--dry-run")...)
			reads, writes := server.asked()
			if code != exitUsage || len(reads)+len(writes) > 0 || dryRunFiles(t, work) != before {
				t.Errorf("exit %d, asked for %v %v; want %d, nothing and no file changed\n%s%s", code, reads, writes, exitUsage, stdout, stderr)
			}
			if !strings.Contains(strings.ToLower(stdout+stderr), "nothing was ") {
				t.Errorf("it does not say that nothing was done:\n%s%s", stdout, stderr)
			}
			if strings.Contains(stdout+stderr, "synthetic-secret") {
				t.Errorf("it repeats what was typed, which can be a secret:\n%s%s", stdout, stderr)
			}
		})
	}
}

// --DRY-RUN is --dry-run misspelled. `team use` skips flags it does not know, so as
// text it would switch the team.
func TestDryRunInCapitalsCarriesNothingOut(t *testing.T) {
	manifestFile, err := filepath.Abs(fullManifest)
	if err != nil {
		t.Fatal(err)
	}
	work := t.TempDir()
	t.Chdir(work)
	t.Setenv("XDG_CONFIG_HOME", work)
	t.Setenv("BARKPARK_MANIFEST", manifestFile)
	server := newDryRunServer(t)
	server.signIn(t)
	before := dryRunFiles(t, work)
	for _, line := range []string{"team use one", "logout", "import a.ndjson", "doc delete post a", "task create --title x"} {
		for _, flag := range []string{"--DRY-RUN", "--Dry-Run", "-DRY-RUN", "—DRY-RUN", "--DRY-RUN=1"} {
			for _, args := range [][]string{append(strings.Fields(line), flag, "--yes"), append([]string{flag}, strings.Fields(line)...)} {
				stdout, stderr, code := captureExecuteArgv(t, args...)
				reads, writes := server.asked()
				if code != exitUsage || len(reads)+len(writes) > 0 || dryRunFiles(t, work) != before {
					t.Errorf("%v: exit %d, asked for %v %v; want %d, nothing and no file changed", args, code, reads, writes, exitUsage)
				}
				if !strings.Contains(stdout+stderr, "did you mean --dry-run?") {
					t.Errorf("%v does not name the flag:\n%s%s", args, stdout, stderr)
				}
			}
		}
	}
	if g, rest, err := parseGlobals([]string{"team", "use", "one", "--DRY-RUN", "--help"}); err != nil || !g.help || strings.Join(rest, " ") != "team use one" {
		t.Errorf("with --help: help=%v rest=%v err=%v; want the page of team use", g.help, rest, err)
	}
	for _, line := range []string{"search query DRY-RUN", "task create --title=--DRY-RUN", "search query -- --DRY-RUN"} {
		if g, rest, err := parseGlobals(strings.Fields(line)); err != nil || g.dryRun || strings.Join(rest, " ") != line {
			t.Errorf("%s: rest=%v err=%v; want the words as they are", line, rest, err)
		}
	}
}

// `task claim` writes down what it claimed, and cmux hook what went wrong. A dry run
// does neither.
func TestDryRunRecordsNothing(t *testing.T) {
	manifestFile, err := filepath.Abs(fullManifest)
	if err != nil {
		t.Fatal(err)
	}
	work := t.TempDir()
	t.Chdir(work)
	t.Setenv("XDG_CONFIG_HOME", work)
	t.Setenv("BARKPARK_MANIFEST", manifestFile)
	t.Setenv("BARKPARK_HELD_FILE", filepath.Join(work, "held"))
	if err := os.WriteFile("held", nil, 0o644); err != nil {
		t.Fatal(err)
	}
	t.Setenv("BARKPARK_TASK", "task-a")
	t.Setenv("HOME", work)
	t.Setenv("TMPDIR", work)
	server := newDryRunServer(t)
	server.signIn(t)
	for _, line := range []string{"task claim task-a me", "cmux hook Stop"} {
		before := dryRunFiles(t, work)
		stdout, stderr, code := captureExecuteArgv(t, append(strings.Fields(line), "--dry-run")...)
		if _, writes := server.asked(); code != exitOK || len(writes) > 0 || dryRunFiles(t, work) != before {
			t.Errorf("%s: exit %d, sent %v, files\nfrom %s\nto   %s\n%s%s", line, code, writes, before, dryRunFiles(t, work), stdout, stderr)
		}
	}
}

// Decommission has a dry run of its own. As a person types it, the flag is a global
// one, so what reaches the command is only g.dryRun. In a terminal it must not ask
// for the name, for the one who types it would lose the server.
func TestDecommissionDryRunAsTyped(t *testing.T) {
	for _, name := range slices.Sorted(maps.Keys(dryRunBuiltins)) {
		if !strings.Contains(name, " decom") && !strings.HasSuffix(name, " retire") {
			continue
		}
		for _, more := range [][]string{{}, {"--yes"}} {
			t.Run(name+strings.Join(more, ""), func(t *testing.T) {
				f := decommFakeHetzner(t)
				cp := newFakeCP(t, []cpBarkpark{{ID: "row-1", Slug: "okey", Host: "192.0.2.9", DNSLabel: "okey", URL: "https://okey.barkpark.cloud", Mode: "managed"}})
				dryRunTypedName(t, "okey.barkpark.cloud\n")
				args := append(strings.Fields(name), "okey.barkpark.cloud", "--dry-run", "-o", "json", "--control-url", cp.srv.URL, "--worker-token", "wtok")
				stdout, stderr, code := captureExecuteArgv(t, append(args, more...)...)
				if m := append(hzMutations(f), cpMutations(cp)...); len(m) != 0 {
					t.Errorf("the dry run changed: %v", m)
				}
				if code != exitOK || !strings.Contains(stdout, `"dry_run":true`) {
					t.Errorf("exit %d, no plan: stdout=%s stderr=%s", code, stdout, stderr)
				}
			})
		}
	}
	t.Run("azure", func(t *testing.T) {
		f, azure := decommFakeAzure(t)
		dryRunTypedName(t, "web-1.barkpark.cloud\n")
		stdout, stderr, code := captureExecuteArgv(t, "cloud", "instance", "decommission", "--provider", "azure", "web-1.barkpark.cloud", "--direct", "--dry-run", "-o", "json")
		if _, err := azure.IP(context.Background(), "web-1"); err != nil {
			t.Errorf("the dry run deleted the VM: %v", err)
		}
		if m := hzMutations(f); len(m) != 0 {
			t.Errorf("the dry run changed DNS: %v", m)
		}
		if code != exitOK || !strings.Contains(stdout, `"dry_run":true`) {
			t.Errorf("exit %d, no plan: stdout=%s stderr=%s", code, stdout, stderr)
		}
	})
}

// dryRunTypedName is a terminal where the name asked for is typed.
func dryRunTypedName(t *testing.T, name string) {
	t.Helper()
	swapHzStdin(t, strings.NewReader(name))
	old := hzStdinIsTTY
	hzStdinIsTTY = func(io.Reader) bool { return true }
	t.Cleanup(func() { hzStdinIsTTY = old })
}

// The mark is for one command. What is below it, and what it does not know, is not.
func TestDryRunMarkIsForOneCommand(t *testing.T) {
	for line, refused := range map[string]bool{
		"setup --target local": false, "setup agent install": false, "setup agent run": true, "setup agent": true,
		"setup new": true, "import a.ndjson": false, "cloud": true, "cloud instance": true,
		"cloud instance decommission x": false, "cloud instance archive x": true, "cloud workspace ls": false,
		"cloud workspace new": true, "chat approve a b": false, "chat": true, "task": false, "task ready": false,
		"doc delete post a": false, "doc delete post a b": false, "task next me": false, "task next me --frontier": true,
		"no-such-command": false,
	} {
		if name, got := dryRunRefused(strings.Fields(line), globals{}); got != refused {
			t.Errorf("bp %s --dry-run: refused %v as %q; want %v", line, got, name, refused)
		}
	}
	raw, err := os.ReadFile(fullManifest)
	if err != nil {
		t.Fatal(err)
	}
	m, err := manifest.Parse(raw)
	if err != nil {
		t.Fatal(err)
	}
	for _, noun := range m.Tree().Nouns {
		for _, c := range noun.Verbs {
			if name, refused := dryRunRefused([]string{noun.Name, c.Verb}, globals{}); refused && !slices.Contains(usageBuiltins, noun.Name) {
				t.Errorf("the server's bp %s %s is refused as %q", noun.Name, c.Verb, name)
			}
		}
	}
}
