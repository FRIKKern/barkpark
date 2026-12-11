package setup

import (
	"errors"
	"flag"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"testing"
	"time"
)

var updateAgentGolden = flag.Bool("update-agent-golden", false, "rewrite testdata/agent.plist.golden")

func goldenAgentConfig() AgentConfig {
	return AgentConfig{
		Label:   DefaultAgentLabel,
		BPPath:  "/opt/homebrew/bin/bp",
		APIDir:  "/Users/example/src/barkpark/api",
		LogFile: "/Users/example/.barkpark/barkpark-server.log",
		MaxMB:   20,
		Keep:    5,
		Port:    4000,
		PATH:    "/opt/homebrew/bin:/usr/bin:/bin",
	}
}

// The generated plist, byte for byte. Run with -update-agent-golden after an
// intended change and review the diff.
func TestAgentPlistGolden(t *testing.T) {
	got, err := RenderPlist(goldenAgentConfig())
	if err != nil {
		t.Fatal(err)
	}
	golden := filepath.Join("testdata", "agent.plist.golden")
	if *updateAgentGolden {
		if err := os.WriteFile(golden, got, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	want, err := os.ReadFile(golden)
	if err != nil {
		t.Fatalf("read golden (run with -update-agent-golden to create): %v", err)
	}
	if string(got) != string(want) {
		t.Fatalf("plist drifted from %s:\n--- got ---\n%s\n--- want ---\n%s", golden, got, want)
	}
}

// The plist must not route the server log through launchd: StandardOutPath is
// the small launchd file, and the server log reaches bp via --log-file.
func TestAgentPlistKeepsServerLogOutOfLaunchd(t *testing.T) {
	c := goldenAgentConfig()
	got, _ := RenderPlist(c)
	s := string(got)
	if !strings.Contains(s, "<string>"+c.LaunchdLogPath()+"</string>") {
		t.Fatal("StandardOutPath is not the launchd log")
	}
	if strings.Count(s, "<string>"+c.LogFile+"</string>") != 1 {
		t.Fatal("server log should appear once, as the --log-file argument")
	}
	if c.MaxDiskBytes() != 120<<20 {
		t.Fatalf("bound = %d, want 120 MB", c.MaxDiskBytes())
	}
}

func TestAgentPlistEscapesXML(t *testing.T) {
	c := goldenAgentConfig()
	c.APIDir = "/Users/a&b/<x>/api"
	got, err := RenderPlist(c)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(got), "a&b") || !strings.Contains(string(got), "a&amp;b/&lt;x&gt;") {
		t.Fatalf("api dir not escaped:\n%s", got)
	}
}

func TestAgentConfigValidate(t *testing.T) {
	bad := map[string]func(*AgentConfig){
		"label with slash": func(c *AgentConfig) { c.Label = "dev/barkpark" },
		"relative log":     func(c *AgentConfig) { c.LogFile = "server.log" },
		"relative api dir": func(c *AgentConfig) { c.APIDir = "api" },
		"empty bp":         func(c *AgentConfig) { c.BPPath = "" },
		"max 0":            func(c *AgentConfig) { c.MaxMB = 0 },
		"keep -1":          func(c *AgentConfig) { c.Keep = -1 },
		"port 0":           func(c *AgentConfig) { c.Port = 0 },
	}
	for name, mut := range bad {
		c := goldenAgentConfig()
		mut(&c)
		if c.Validate() == nil {
			t.Errorf("%s: accepted", name)
		}
	}
	if err := goldenAgentConfig().Validate(); err != nil {
		t.Fatalf("golden config rejected: %v", err)
	}
}

func agentTestConfig(t *testing.T) AgentConfig {
	t.Helper()
	dir := t.TempDir()
	c := goldenAgentConfig()
	c.APIDir = dir
	c.LogFile = filepath.Join(dir, "logs", "barkpark-server.log")
	c.MaxMB = 1
	c.Keep = 2
	return c
}

// The server's stdout and stderr land in the rotating log, with bp's start and
// exit lines around them.
func TestRunSupervisedPipesOutputIntoLog(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("uses sh")
	}
	c := agentTestConfig(t)
	err := runSupervised(c, []string{"sh", "-c", `echo "out:$PORT"; echo err >&2`}, []string{"PORT=4123"}, nil)
	if err != nil {
		t.Fatal(err)
	}
	b, err := os.ReadFile(c.LogFile)
	if err != nil {
		t.Fatal(err)
	}
	s := string(b)
	for _, want := range []string{"started sh -c", "out:4123\n", "err\n", "server exited: status 0"} {
		if !strings.Contains(s, want) {
			t.Errorf("log lacks %q:\n%s", want, s)
		}
	}
}

// Output past the cap rotates while the server runs; old files stay at Keep.
func TestRunSupervisedRotatesWhileRunning(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("uses sh")
	}
	c := agentTestConfig(t)
	// ~3.5 MB of output against a 1 MB cap with keep=2.
	script := `i=0; while [ $i -lt 3500 ]; do printf '%01023d\n' $i; i=$((i+1)); done`
	if err := runSupervised(c, []string{"sh", "-c", script}, nil, nil); err != nil {
		t.Fatal(err)
	}
	for _, f := range []string{c.LogFile, c.LogFile + ".1", c.LogFile + ".2"} {
		fi, err := os.Stat(f)
		if err != nil {
			t.Fatalf("%s: %v", filepath.Base(f), err)
		}
		if fi.Size() > 1<<20 {
			t.Errorf("%s = %d bytes, cap %d", filepath.Base(f), fi.Size(), 1<<20)
		}
	}
	if _, err := os.Stat(c.LogFile + ".3"); err == nil {
		t.Fatal(".3 exists with keep=2")
	}
}

// A stop signal is passed to the server, and bp returns once it exits.
func TestRunSupervisedForwardsStop(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("uses sh and SIGTERM")
	}
	c := agentTestConfig(t)
	sigs := make(chan os.Signal, 1)
	res := make(chan error, 1)
	go func() {
		res <- runSupervised(c, []string{"sh", "-c", `trap 'echo stopping; exit 0' TERM; echo ready; while :; do sleep 0.05; done`}, nil, sigs)
	}()
	deadline := time.Now().Add(5 * time.Second)
	for {
		b, _ := os.ReadFile(c.LogFile)
		if strings.Contains(string(b), "ready") {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("server never started")
		}
		time.Sleep(20 * time.Millisecond)
	}
	sigs <- syscall.SIGTERM
	select {
	case <-res:
	case <-time.After(10 * time.Second):
		t.Fatal("runSupervised did not return after SIGTERM")
	}
	b, _ := os.ReadFile(c.LogFile)
	if !strings.Contains(string(b), "stopping") {
		t.Fatalf("server did not see SIGTERM:\n%s", b)
	}
}

// The launchd-owned file is cut back at each start, so a crash loop of bp's
// own startup errors stays bounded.
func TestRunSupervisedBoundsLaunchdLog(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("uses sh")
	}
	c := agentTestConfig(t)
	if err := os.MkdirAll(filepath.Dir(c.LogFile), 0o700); err != nil {
		t.Fatal(err)
	}
	big := make([]byte, launchdLogMax+1)
	if err := os.WriteFile(c.LaunchdLogPath(), big, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := runSupervised(c, []string{"true"}, nil, nil); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(c.LaunchdLogPath()); err == nil {
		t.Fatal("over-cap launchd log was not moved aside")
	}
	if fi, err := os.Stat(c.LaunchdLogPath() + ".1"); err != nil || fi.Size() != launchdLogMax+1 {
		t.Fatalf("launchd log .1 missing or wrong size: %v", err)
	}
}

func waitFor(t *testing.T, what string, cond func() bool) {
	t.Helper()
	deadline := time.Now().Add(10 * time.Second)
	for !cond() {
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %s", what)
		}
		time.Sleep(20 * time.Millisecond)
	}
}

func logsContain(c AgentConfig, s string) bool {
	for _, f := range []string{c.LogFile, c.LogFile + ".1", c.LogFile + ".2"} {
		if b, _ := os.ReadFile(f); strings.Contains(string(b), s) {
			return true
		}
	}
	return false
}

// The log folder turns read-only while the server runs: the server is not
// killed by SIGPIPE, the output it writes meanwhile is dropped, and once the
// folder is writable again logging resumes and the server runs to its end.
func TestRunSupervisedSurvivesReadOnlyLogFolder(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("uses sh and folder permissions")
	}
	if os.Geteuid() == 0 {
		t.Skip("root ignores folder permissions")
	}
	c := agentTestConfig(t) // 1 MB cap, keep 2
	side := t.TempDir()     // flags and progress live outside the log folder
	go1, go2, phase2 := filepath.Join(side, "go1"), filepath.Join(side, "go2"), filepath.Join(side, "phase2")
	// ~0.6 MB, wait; ~0.6 MB (needs a rotation the read-only folder refuses), wait;
	// then, past the 1 s retry wait, ~0.6 MB more and a last line.
	script := `
burst() { i=0; while [ $i -lt 600 ]; do printf "$1-%01018d\n" $i; i=$((i+1)); done; }
burst p1; echo phase1-end
while [ ! -e "$GO1" ]; do sleep 0.02; done
burst p2; echo phase2-end; touch "$PHASE2"
while [ ! -e "$GO2" ]; do sleep 0.02; done
sleep 1.2
burst p3; echo the-end`
	res := make(chan error, 1)
	go func() {
		res <- runSupervised(c, []string{"sh", "-c", script}, []string{"GO1=" + go1, "GO2=" + go2, "PHASE2=" + phase2}, nil)
	}()
	dir := filepath.Dir(c.LogFile)
	t.Cleanup(func() { os.Chmod(dir, 0o700) })

	waitFor(t, "phase 1", func() bool { return logsContain(c, "phase1-end") })
	if err := os.Chmod(dir, 0o500); err != nil {
		t.Fatal(err)
	}
	os.WriteFile(go1, nil, 0o600)
	waitFor(t, "phase 2", func() bool { _, err := os.Stat(phase2); return err == nil })
	if err := os.Chmod(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	os.WriteFile(go2, nil, 0o600)

	select {
	case err := <-res:
		if err != nil {
			t.Fatalf("server did not run to its end: %v", err)
		}
	case <-time.After(30 * time.Second):
		t.Fatal("runSupervised did not return")
	}
	if !logsContain(c, "the-end") || !logsContain(c, "p3-000000000000000000000") {
		t.Fatal("logging did not resume after the folder was writable again")
	}
	// Phase 2 needed a rotation the folder refused, so part of it is gone. (Not
	// all: what fit under the cap was written, and a tail still in the pipe
	// when the folder came back may be written too.)
	p2 := 0
	for _, f := range []string{c.LogFile, c.LogFile + ".1", c.LogFile + ".2"} {
		b, _ := os.ReadFile(f)
		p2 += strings.Count(string(b), "\np2-")
	}
	if p2 == 0 || p2 >= 600 {
		t.Fatalf("%d of 600 phase-2 lines in the logs; want some written, some dropped", p2)
	}
	if !logsContain(c, "server exited: status 0") {
		t.Fatal("bp's exit line missing")
	}
}

// Ctrl-C (SIGINT) reaches the server as SIGTERM: BEAM opens its break menu
// on SIGINT instead of stopping.
func TestRunSupervisedMapsInterruptToTerm(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("uses sh and SIGTERM")
	}
	c := agentTestConfig(t)
	sigs := make(chan os.Signal, 1)
	res := make(chan error, 1)
	go func() {
		res <- runSupervised(c, []string{"sh", "-c", `trap 'echo got-int; exit 1' INT; trap 'echo got-term; exit 0' TERM; echo ready; while :; do sleep 0.05; done`}, nil, sigs)
	}()
	waitFor(t, "server start", func() bool { return logsContain(c, "ready") })
	sigs <- os.Interrupt
	select {
	case <-res:
	case <-time.After(10 * time.Second):
		t.Fatal("runSupervised did not return after SIGINT")
	}
	// Whole lines: the command itself, in bp's start line, names both.
	if !logsContain(c, "\ngot-term\n") || logsContain(c, "\ngot-int\n") {
		b, _ := os.ReadFile(c.LogFile)
		t.Fatalf("server should see SIGTERM, not SIGINT:\n%s", b)
	}
}

// `run` caps launchd's file before reading its flags, at the default
// location or the folder of a loosely read --log-file.
func TestCapLaunchdLogBeforeFlags(t *testing.T) {
	dir := t.TempDir()
	lf := filepath.Join(dir, "srv.log")
	launchd := AgentConfig{LogFile: lf}.LaunchdLogPath()
	os.WriteFile(launchd, make([]byte, launchdLogMax+1), 0o600)
	CapLaunchdLog([]string{"--bogus", "--log-file", lf, "--max-mb", "zero"})
	if _, err := os.Stat(launchd + ".1"); err != nil {
		t.Fatalf("over-cap launchd log not moved aside: %v", err)
	}
	os.WriteFile(launchd, make([]byte, launchdLogMax-1), 0o600)
	CapLaunchdLog([]string{"--log-file=" + lf})
	if fi, err := os.Stat(launchd); err != nil || fi.Size() != launchdLogMax-1 {
		t.Fatal("under-cap launchd log should stay")
	}

	home := t.TempDir()
	t.Setenv("BARKPARK_HOME", home)
	def := filepath.Join(home, "barkpark-server.launchd.log")
	os.WriteFile(def, make([]byte, launchdLogMax), 0o600)
	CapLaunchdLog(nil)
	if _, err := os.Stat(def + ".1"); err != nil {
		t.Fatalf("default launchd log not capped: %v", err)
	}
}

// --env lands in EnvironmentVariables (a repeat or PATH replaces in place),
// never in ProgramArguments; the display copy hides secret-looking values.
func TestAgentPlistEnv(t *testing.T) {
	c := goldenAgentConfig()
	c.Env = []string{"PGPORT=55486", "DATABASE_URL=ecto://bp:s3cret@localhost/bp", "PATH=/custom/bin", "PGPORT=5432"}
	disk, err := RenderPlist(c)
	if err != nil {
		t.Fatal(err)
	}
	d := string(disk)
	for _, want := range []string{
		"<key>PGPORT</key>\n\t\t<string>5432</string>",
		"<key>DATABASE_URL</key>\n\t\t<string>ecto://bp:s3cret@localhost/bp</string>",
		"<key>PATH</key>\n\t\t<string>/custom/bin</string>",
	} {
		if !strings.Contains(d, want) {
			t.Errorf("plist lacks %q:\n%s", want, d)
		}
	}
	if strings.Count(d, "<key>PGPORT</key>") != 1 || strings.Count(d, "<key>PATH</key>") != 1 {
		t.Errorf("a repeated key should replace, not add:\n%s", d)
	}
	if strings.Contains(strings.Join(c.RunArgs(), " "), "s3cret") {
		t.Error("env reached argv")
	}
	shown, _ := RenderPlistForDisplay(c)
	if strings.Contains(string(shown), "s3cret") || !strings.Contains(string(shown), "<key>DATABASE_URL</key>\n\t\t<string>(hidden)</string>") {
		t.Errorf("display copy leaks or lacks the URL:\n%s", shown)
	}
	if !strings.Contains(string(shown), "<string>5432</string>") {
		t.Error("a plain value should still show")
	}

	for _, bad := range []string{"NOEQUALS", "1BAD=x", "PORT=4001", "=x"} {
		c := goldenAgentConfig()
		c.Env = []string{bad}
		if c.Validate() == nil {
			t.Errorf("--env %s accepted", bad)
		}
	}
}

func TestRedactEnv(t *testing.T) {
	for in, want := range map[string]string{
		"PGPORT=55486":                 "PGPORT=55486",
		"MIX_ENV=dev":                  "MIX_ENV=dev",
		"SECRET_KEY_BASE=abc":          "SECRET_KEY_BASE=(hidden)",
		"BARKPARK_TOKEN=abc":           "BARKPARK_TOKEN=(hidden)",
		"PGPASSWORD=abc":               "PGPASSWORD=(hidden)",
		"DATABASE_URL=ecto://h/db":     "DATABASE_URL=(hidden)",
		"REPO=postgres://u:pw@h:1/db":  "REPO=(hidden)",
		"HOMEPAGE=https://example.com": "HOMEPAGE=https://example.com",
	} {
		if got := redactEnv(in); got != want {
			t.Errorf("redactEnv(%q) = %q, want %q", in, got, want)
		}
	}
}

// fakeLaunchctl records calls and fails bootstrap the first failBootstrap times.
type fakeLaunchctl struct {
	calls         []string
	bootoutErr    error
	failBootstrap int
	sleeps        []time.Duration
}

func installFakes(t *testing.T, f *fakeLaunchctl) {
	t.Helper()
	oldGOOS, oldCtl, oldSleep := agentGOOS, launchctl, sleep
	agentGOOS = "darwin"
	launchctl = func(args ...string) ([]byte, error) {
		f.calls = append(f.calls, strings.Join(args, " "))
		switch args[0] {
		case "bootout":
			return nil, f.bootoutErr
		case "bootstrap":
			if f.failBootstrap > 0 {
				f.failBootstrap--
				return []byte("Bootstrap failed: 5: Input/output error"), errors.New("exit status 5")
			}
		}
		return nil, nil
	}
	sleep = func(d time.Duration) { f.sleeps = append(f.sleeps, d) }
	t.Cleanup(func() { agentGOOS, launchctl, sleep = oldGOOS, oldCtl, oldSleep })
}

func installTestConfig(t *testing.T) (AgentConfig, string) {
	t.Helper()
	home := t.TempDir()
	t.Setenv("HOME", home)
	c := agentTestConfig(t)
	if err := os.WriteFile(filepath.Join(c.APIDir, "mix.exs"), []byte("# mix\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	return c, filepath.Join(home, "Library", "LaunchAgents", c.Label+".plist")
}

func countPrefix(calls []string, p string) int {
	n := 0
	for _, c := range calls {
		if strings.HasPrefix(c, p) {
			n++
		}
	}
	return n
}

// Bootstrap right after a bootout is retried with backoff while the old job stops.
func TestInstallRetriesBootstrapAfterBootout(t *testing.T) {
	f := &fakeLaunchctl{failBootstrap: 2}
	installFakes(t, f)
	c, plist := installTestConfig(t)
	var out strings.Builder
	if err := InstallAgent(&out, c); err != nil {
		t.Fatal(err)
	}
	if n := countPrefix(f.calls, "bootstrap"); n != 3 {
		t.Fatalf("bootstrap tried %d times, want 3: %v", n, f.calls)
	}
	if len(f.sleeps) != 2 || f.sleeps[0] != bootstrapWaits[0] || f.sleeps[1] != bootstrapWaits[1] {
		t.Fatalf("sleeps = %v", f.sleeps)
	}
	if fi, err := os.Stat(plist); err != nil || fi.Mode().Perm() != 0o600 {
		t.Fatalf("plist missing or not 0600: %v", err)
	}
}

// With no job to boot out, a failed bootstrap is not the race: one try, and
// the error says how to get a gui domain.
func TestInstallBootstrapErrorHasGUIHint(t *testing.T) {
	f := &fakeLaunchctl{bootoutErr: errors.New("exit status 3"), failBootstrap: 99}
	installFakes(t, f)
	c, _ := installTestConfig(t)
	err := InstallAgent(io.Discard, c)
	if err == nil || !strings.Contains(err.Error(), "logged in at the Mac's screen") {
		t.Fatalf("err = %v", err)
	}
	if n := countPrefix(f.calls, "bootstrap"); n != 1 || len(f.sleeps) != 0 {
		t.Fatalf("bootstrap tried %d times with %v sleeps; want 1, none", n, f.sleeps)
	}

	// After a bootout, it gives up once the waits run out.
	f2 := &fakeLaunchctl{failBootstrap: 99}
	installFakes(t, f2)
	if err := InstallAgent(io.Discard, c); err == nil {
		t.Fatal("want an error")
	}
	if n := countPrefix(f2.calls, "bootstrap"); n != len(bootstrapWaits)+1 {
		t.Fatalf("bootstrap tried %d times, want %d", n, len(bootstrapWaits)+1)
	}
}

// A hand-made plist under the same name is kept as .bak, and install says so;
// bp's own plist is replaced without a backup.
func TestInstallKeepsForeignPlist(t *testing.T) {
	installFakes(t, &fakeLaunchctl{})
	c, plist := installTestConfig(t)
	c.Env = []string{"PGPORT=55486", "PGPASSWORD=hunter2"}
	os.MkdirAll(filepath.Dir(plist), 0o755)
	handMade := []byte("<plist><!-- by hand --></plist>\n")
	os.WriteFile(plist, handMade, 0o644)

	var out strings.Builder
	if err := InstallAgent(&out, c); err != nil {
		t.Fatal(err)
	}
	if b, err := os.ReadFile(plist + ".bak"); err != nil || string(b) != string(handMade) {
		t.Fatalf(".bak = %q, %v; want the hand-made plist", b, err)
	}
	if !strings.Contains(out.String(), "was not written by bp; kept it as "+plist+".bak") {
		t.Fatalf("install did not say so:\n%s", out.String())
	}
	if strings.Contains(out.String(), "hunter2") || !strings.Contains(out.String(), "PGPASSWORD=(hidden)") || !strings.Contains(out.String(), "PGPORT=55486") {
		t.Fatalf("env echo wrong:\n%s", out.String())
	}

	// Again: the file is now bp's, so no second backup.
	out.Reset()
	if err := InstallAgent(&out, c); err != nil {
		t.Fatal(err)
	}
	if strings.Contains(out.String(), "kept it as") {
		t.Fatalf("bp's own plist was backed up:\n%s", out.String())
	}
	if _, err := os.Stat(plist + ".bak.2"); err == nil {
		t.Fatal(".bak.2 written for bp's own plist")
	}

	// A second hand-made one does not overwrite the first backup.
	os.WriteFile(plist, []byte("<plist>second</plist>\n"), 0o644)
	if err := InstallAgent(io.Discard, c); err != nil {
		t.Fatal(err)
	}
	if b, _ := os.ReadFile(plist + ".bak.2"); string(b) != "<plist>second</plist>\n" {
		t.Fatalf(".bak.2 = %q", b)
	}
}
