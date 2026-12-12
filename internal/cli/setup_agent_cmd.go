package cli

import (
	"fmt"
	"path/filepath"
	"strconv"
	"strings"

	"github.com/FRIKKern/barkpark/internal/cli/setup"
)

// runSetupAgent is `bp setup agent <print|install|run>`: a launchd agent that
// keeps the local Phoenix server up, with its log rotated by bp (see
// setup/agent.go for why bp owns the rotation rather than launchd or newsyslog).
func runSetupAgent(out *writer, g globals, tail []string) int {
	if g.help || hasHelpFlag(tail) || len(tail) == 0 {
		printSetupAgentHelp(out)
		if len(tail) == 0 && !g.help {
			return exitUsage
		}
		return exitOK
	}
	verb := tail[0]
	if verb == "run" {
		// Before the flags: a bad flag in the plist fails every 10 s and
		// each failure lands in launchd's file.
		setup.CapLaunchdLog(tail[1:])
	}
	c, err := parseAgentFlags(tail[1:])
	if err != nil {
		out.userErr("setup agent %s: %v", verb, err)
		return exitUsage
	}
	switch verb {
	case "print":
		body, err := setup.RenderPlistForDisplay(c)
		if err != nil {
			out.userErr("setup agent print: %v", err)
			return exitUsage
		}
		fmt.Fprint(out.stdout, string(body))
		return exitOK
	case "install":
		if err := c.Validate(); err != nil {
			out.userErr("setup agent install: %v", err)
			return exitUsage
		}
		if g.dryRun {
			p, _ := setup.AgentPlistPath(c.Label)
			body, _ := setup.RenderPlistForDisplay(c)
			out.outf("would write %s and load it with launchctl bootstrap gui/<uid>:\n", p)
			fmt.Fprint(out.stdout, string(body))
			return exitOK
		}
		if err := setup.InstallAgent(out.stdout, c); err != nil {
			out.userErr("setup agent install: %v", err)
			return exitGeneric
		}
		return exitOK
	case "run":
		if err := setup.RunAgent(c); err != nil {
			out.userErr("setup agent run: %v", err)
			return exitGeneric
		}
		return exitOK
	default:
		out.userErr("setup agent: unknown verb %q (want print, install or run)", verb)
		return exitUsage
	}
}

// parseAgentFlags reads --label, --api-dir, --log-file, --max-mb, --keep,
// --port and --env (both "--flag value" and "--flag=value") over the defaults.
// Only the first "=" splits a flag from its value, so --env=K=V works.
func parseAgentFlags(args []string) (setup.AgentConfig, error) {
	c := setup.DefaultAgentConfig()
	for i := 0; i < len(args); i++ {
		a := args[i]
		name, val, hasVal := strings.Cut(a, "=")
		if !strings.HasPrefix(name, "--") {
			return c, fmt.Errorf("unexpected argument %q", a)
		}
		if !hasVal {
			if i+1 >= len(args) {
				return c, fmt.Errorf("%s needs a value", name)
			}
			i++
			val = args[i]
		}
		switch name {
		case "--label":
			c.Label = val
		case "--env":
			c.Env = append(c.Env, val)
		case "--api-dir":
			c.APIDir = absOrSelf(val)
		case "--log-file":
			c.LogFile = absOrSelf(val)
		case "--max-mb", "--keep", "--port":
			n, err := strconv.Atoi(val)
			if err != nil {
				return c, fmt.Errorf("%s wants a whole number, got %q", name, val)
			}
			switch name {
			case "--max-mb":
				c.MaxMB = n
			case "--keep":
				c.Keep = n
			default:
				c.Port = n
			}
		default:
			return c, fmt.Errorf("unknown flag %s", name)
		}
	}
	return c, nil
}

func absOrSelf(p string) string {
	if a, err := filepath.Abs(p); err == nil {
		return a
	}
	return p
}

func printSetupAgentHelp(out *writer) {
	const help = `bp setup agent — keep a local Barkpark server running under launchd (macOS),
with a server log that bp rotates so it cannot fill the disk.

USAGE
  bp setup agent print   [flags]   print the launchd plist; change nothing
  bp setup agent install [flags]   write ~/Library/LaunchAgents/<label>.plist and load it
  bp setup agent run     [flags]   what launchd runs: mix phx.server, log rotated

FLAGS
  --label <l>       launchd label (default: dev.barkpark.server)
  --api-dir <dir>   the checkout's api/ directory (default: found above cwd)
  --log-file <f>    server log (default: ~/.barkpark/barkpark-server.log)
  --max-mb <n>      rotate when the log reaches n MB (default: 20)
  --keep <n>        old log files kept, oldest dropped (default: 5)
  --port <n>        Phoenix port (default: 4000)
  --env KEY=VALUE   extra environment for the server, e.g. PGPORT=55486 or a
                    database URL; repeatable. Secret-looking values are not
                    printed back. PATH comes from the shell that runs install.
  --dry-run         install: print the plist and path, write nothing

On disk the server log takes at most max-mb × (keep+1): 120 MB by default.
Installing over a hand-written agent: compare its EnvironmentVariables and
carry what the server needs with --env, then bootout its label first
(launchctl bootout gui/$(id -u)/<old label>), or pass --label <old label>.
A plist bp did not write is kept as <label>.plist.bak before it is replaced.
Ctrl-C in a manual run stops the server with SIGTERM.`
	out.outf("%s", help)
}
