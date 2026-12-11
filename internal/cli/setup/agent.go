package setup

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"syscall"
	"text/template"
	"time"

	"github.com/FRIKKern/barkpark/internal/logrotate"
)

// A launchd agent that keeps a local Phoenix server up across logout and
// reboot, with a log that cannot grow without bound.
//
// launchd's StandardOutPath has no rotation, and launchd holds that file open
// for the life of the job, so a rename (newsyslog run without root, or by hand)
// frees nothing — the only fix from outside is truncating in place. Instead the
// agent runs bp itself (`bp setup agent run`), which starts `mix phx.server`
// with its stdout/stderr piped through logrotate.Writer: at most MaxMB per
// file, Keep old files, oldest dropped. The rotation state is the files on
// disk, so it survives restarts. No root, no extra job.
//
// StandardOutPath still exists, pointed at a separate small file that only
// catches bp's own output before the writer is open (a bad flag, a missing
// api dir); `run` cuts it back at each start, so a crash loop is bounded too.

// DefaultAgentLabel is the launchd label bp installs under.
const DefaultAgentLabel = "dev.barkpark.server"

// launchdLogMax bounds the launchd-owned file (bp's own startup errors only).
const launchdLogMax = 1 << 20

// AgentConfig is everything the plist and the supervisor need.
type AgentConfig struct {
	Label   string // launchd label, e.g. dev.barkpark.server
	BPPath  string // absolute path of the bp binary launchd runs
	APIDir  string // the checkout's api/ directory (mix runs here)
	LogFile string // the rotating server log
	MaxMB   int    // cap per file, MB
	Keep    int    // old files kept
	Port    int    // PORT for Phoenix
	PATH    string // PATH for launchd's minimal environment (mix, erl, git)
}

// DefaultAgentConfig fills the defaults: the running bp, the checkout found
// above cwd (else the managed clone), and ${BARKPARK_HOME:-~/.barkpark}/barkpark-server.log.
func DefaultAgentConfig() AgentConfig {
	bp, err := os.Executable()
	if err == nil {
		if r, rerr := filepath.EvalSymlinks(bp); rerr == nil {
			bp = r
		}
	}
	return AgentConfig{
		Label:   DefaultAgentLabel,
		BPPath:  bp,
		APIDir:  resolveLocalContext().apiDir,
		LogFile: filepath.Join(barkparkHome(), "barkpark-server.log"),
		MaxMB:   int(logrotate.DefaultMaxBytes >> 20),
		Keep:    logrotate.DefaultKeep,
		Port:    4000,
		PATH:    os.Getenv("PATH"),
	}
}

// LaunchdLogPath is the file launchd's StandardOutPath/StandardErrorPath use.
func (c AgentConfig) LaunchdLogPath() string {
	return filepath.Join(filepath.Dir(c.LogFile), "barkpark-server.launchd.log")
}

// MaxDiskBytes is the most the server log can take on disk: cap × (keep+1).
func (c AgentConfig) MaxDiskBytes() int64 {
	return (int64(c.MaxMB) << 20) * int64(c.Keep+1)
}

var labelRE = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9.-]*$`)

// Validate refuses a config that would write a broken or relative plist.
func (c AgentConfig) Validate() error {
	if !labelRE.MatchString(c.Label) {
		return fmt.Errorf("label %q: use letters, digits, dots and dashes", c.Label)
	}
	for name, p := range map[string]string{"bp path": c.BPPath, "api dir": c.APIDir, "log file": c.LogFile} {
		if p == "" || !filepath.IsAbs(p) {
			return fmt.Errorf("%s must be an absolute path, got %q", name, p)
		}
	}
	if c.MaxMB < 1 {
		return fmt.Errorf("--max-mb must be at least 1, got %d", c.MaxMB)
	}
	if c.Keep < 0 {
		return fmt.Errorf("--keep must be 0 or more, got %d", c.Keep)
	}
	if c.Port < 1 || c.Port > 65535 {
		return fmt.Errorf("--port must be 1–65535, got %d", c.Port)
	}
	return nil
}

// RunArgs is the argv launchd runs: bp setup agent run with every setting
// spelled out, so the plist alone says what the job does.
func (c AgentConfig) RunArgs() []string {
	return []string{
		c.BPPath, "setup", "agent", "run",
		"--api-dir", c.APIDir,
		"--log-file", c.LogFile,
		"--max-mb", strconv.Itoa(c.MaxMB),
		"--keep", strconv.Itoa(c.Keep),
		"--port", strconv.Itoa(c.Port),
	}
}

var plistTmpl = template.Must(template.New("plist").Funcs(template.FuncMap{"x": xmlEscape}).Parse(
	`<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<!-- Written by bp setup agent install. The server log rotates inside bp
     ({{.MaxMB}} MB × {{.Files}} files); StandardOutPath only catches bp's own startup errors. -->
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>{{x .Label}}</string>
	<key>ProgramArguments</key>
	<array>
{{- range .Args}}
		<string>{{x .}}</string>
{{- end}}
	</array>
	<key>WorkingDirectory</key>
	<string>{{x .APIDir}}</string>
	<key>EnvironmentVariables</key>
	<dict>
		<key>MIX_ENV</key>
		<string>dev</string>
		<key>PATH</key>
		<string>{{x .PATH}}</string>
	</dict>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<true/>
	<key>ThrottleInterval</key>
	<integer>10</integer>
	<key>StandardOutPath</key>
	<string>{{x .LaunchdLog}}</string>
	<key>StandardErrorPath</key>
	<string>{{x .LaunchdLog}}</string>
</dict>
</plist>
`))

// RenderPlist returns the launchd plist for c.
func RenderPlist(c AgentConfig) ([]byte, error) {
	if err := c.Validate(); err != nil {
		return nil, err
	}
	var buf bytes.Buffer
	err := plistTmpl.Execute(&buf, map[string]any{
		"Label":      c.Label,
		"Args":       c.RunArgs(),
		"APIDir":     c.APIDir,
		"PATH":       c.PATH,
		"LaunchdLog": c.LaunchdLogPath(),
		"MaxMB":      c.MaxMB,
		"Files":      c.Keep + 1,
	})
	return buf.Bytes(), err
}

func xmlEscape(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '&':
			b.WriteString("&amp;")
		case '<':
			b.WriteString("&lt;")
		case '>':
			b.WriteString("&gt;")
		case '"':
			b.WriteString("&quot;")
		case '\'':
			b.WriteString("&apos;")
		default:
			b.WriteRune(r)
		}
	}
	return b.String()
}

// AgentPlistPath is ~/Library/LaunchAgents/<label>.plist.
func AgentPlistPath(label string) (string, error) {
	home, err := os.UserHomeDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(home, "Library", "LaunchAgents", label+".plist"), nil
}

// InstallAgent writes the plist and (re)loads it into the user's launchd
// domain: bootout of any job already under the label, then bootstrap. macOS only.
func InstallAgent(w io.Writer, c AgentConfig) error {
	if runtime.GOOS != "darwin" {
		return errors.New("bp setup agent install needs macOS launchd; on Linux run `bp setup agent run` under systemd --user")
	}
	body, err := RenderPlist(c)
	if err != nil {
		return err
	}
	if st, err := os.Stat(filepath.Join(c.APIDir, "mix.exs")); err != nil || st.IsDir() {
		return fmt.Errorf("no mix.exs in %s — pass --api-dir <checkout>/api", c.APIDir)
	}
	plistPath, err := AgentPlistPath(c.Label)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(plistPath), 0o755); err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(c.LogFile), 0o700); err != nil {
		return err
	}
	if err := os.WriteFile(plistPath, body, 0o644); err != nil {
		return err
	}
	fmt.Fprintf(w, ">> Wrote %s\n", plistPath)

	domain := "gui/" + strconv.Itoa(os.Getuid())
	// A job already loaded under this label must go first, or bootstrap fails
	// with "service already loaded". Not loaded is fine.
	_ = exec.Command("launchctl", "bootout", domain+"/"+c.Label).Run()
	if out, err := exec.Command("launchctl", "bootstrap", domain, plistPath).CombinedOutput(); err != nil {
		return fmt.Errorf("launchctl bootstrap %s %s: %v: %s", domain, plistPath, err, strings.TrimSpace(string(out)))
	}
	fmt.Fprintf(w, ">> Loaded %s/%s — server log %s (at most %d MB on disk)\n",
		domain, c.Label, c.LogFile, c.MaxDiskBytes()>>20)
	return nil
}

// RunAgent is `bp setup agent run`: start mix phx.server in c.APIDir with its
// output through a rotating writer, pass SIGTERM/SIGINT on to it (launchd's
// stop), and return when it exits so KeepAlive can restart it.
func RunAgent(c AgentConfig) error {
	if err := c.Validate(); err != nil {
		return err
	}
	sigs := make(chan os.Signal, 1)
	signal.Notify(sigs, os.Interrupt, syscall.SIGTERM)
	defer signal.Stop(sigs)
	env := []string{"PORT=" + strconv.Itoa(c.Port)}
	if os.Getenv("MIX_ENV") == "" {
		env = append(env, "MIX_ENV=dev")
	}
	return runSupervised(c, []string{"mix", "phx.server"}, env, sigs)
}

// runSupervised is RunAgent with the command and signal source injectable.
func runSupervised(c AgentConfig, argv, env []string, sigs <-chan os.Signal) error {
	// launchd reopens StandardOutPath at each spawn, so moving it aside here
	// bounds it at 2 × launchdLogMax even through a crash loop.
	_ = logrotate.RotateIfOver(c.LaunchdLogPath(), launchdLogMax, 1)

	w, err := logrotate.Open(c.LogFile, int64(c.MaxMB)<<20, c.Keep)
	if err != nil {
		return fmt.Errorf("open server log %s: %w", c.LogFile, err)
	}
	defer w.Close()

	cmd := exec.Command(argv[0], argv[1:]...)
	cmd.Dir = c.APIDir
	cmd.Env = append(os.Environ(), env...)
	cmd.Stdout = w
	cmd.Stderr = w
	// A dev watcher (esbuild/tailwind) that outlives the server could hold the
	// pipe open forever; stop waiting on it shortly after the server exits.
	cmd.WaitDelay = 5 * time.Second
	if err := cmd.Start(); err != nil {
		fmt.Fprintf(w, "%s bp setup agent: start %s: %v\n", stamp(), strings.Join(argv, " "), err)
		return fmt.Errorf("start %s: %w", strings.Join(argv, " "), err)
	}
	fmt.Fprintf(w, "%s bp setup agent: started %s (pid %d) in %s\n", stamp(), strings.Join(argv, " "), cmd.Process.Pid, c.APIDir)

	done := make(chan error, 1)
	go func() { done <- cmd.Wait() }()
	select {
	case err = <-done:
	case s := <-sigs:
		fmt.Fprintf(w, "%s bp setup agent: %v received, stopping pid %d\n", stamp(), s, cmd.Process.Pid)
		_ = cmd.Process.Signal(s)
		err = <-done
	}
	fmt.Fprintf(w, "%s bp setup agent: server exited: %v\n", stamp(), exitText(err))
	return err
}

func stamp() string { return time.Now().UTC().Format(time.RFC3339) }

func exitText(err error) string {
	if err == nil {
		return "status 0"
	}
	return err.Error()
}
