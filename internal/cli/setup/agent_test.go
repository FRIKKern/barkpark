package setup

import (
	"flag"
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
