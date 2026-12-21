package setup

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"time"

	"github.com/FRIKKern/barkpark/internal/logrotate"
)

// localServerURL is where a local bring-up lands with no --port; CONNECT
// points bp here after a successful run. SetupPlan.localURL honours --port.
const localServerURL = "http://localhost:4000"

// localRepoURL is what a curl-installed bp (no checkout anywhere above cwd)
// clones to bring up a local server. Mirrors deploy.sh's REPO.
const localRepoURL = "https://github.com/FRIKKern/barkpark.git"

// executeLocal brings up a local Barkpark dev server — either via docker-compose
// (plan.Docker) or the native Elixir/Postgres toolchain — then points bp at it
// and applies the plugin selection.
//
// DRY-RUN-FIRST: a dry run prints the ordered step plan + the exact commands
// WITHOUT running anything. A real run requires opts.Confirm because these steps
// reset a database (mix ecto.reset / ecto.create+seed) — never auto-run a
// destructive bring-up without an explicit confirm.
func executeLocal(plan SetupPlan, opts Options) error {
	w := opts.out()

	envValue, envSet := PluginsEnvValue(plan.Plugins)
	profile := plan.profileOrDefault()
	lc := resolveLocalContext()
	serverURL := plan.localURL()

	if opts.DryRun {
		// JSON dry-run is rendered by the caller from BuildPlan; print nothing.
		// No token is generated on a dry run — the seed step's EnvLine shows the
		// redacted placeholder.
		if !opts.json() {
			steps := localSteps(plan, lc, envValue, envSet, "")
			mode := "native toolchain"
			if plan.Docker {
				mode = "docker compose"
			}
			heading := fmt.Sprintf("setup local (%s) — would bring up a dev server at %s", mode, serverURL)
			printPlan(w, heading, localStepsAsSteps(steps))
			fmt.Fprintf(w, "\n  profile: %s\n", profileSummary(profile))
			fmt.Fprintf(w, "  plugins: %s\n", PluginsSummary(plan.Plugins))
			if plan.Docker {
				fmt.Fprintf(w, "  database: the stack's pgdata volume (if one exists, bp asks before docker compose down -v deletes it)\n")
			} else {
				fmt.Fprintf(w, "  database: %s (dropped and recreated; bp asks first if it already exists)\n", plan.localDBName())
			}
			fmt.Fprintf(w, "  then:    connect bp to %s (no execution — dry run)\n", serverURL)
		}
		return nil
	}

	// Real run gate: these steps reset a DB.
	if !opts.Confirm {
		return fmt.Errorf("setup local resets a database (%s) — re-run with --yes to confirm, or --dry-run to preview", destructiveStepName(plan))
	}

	// Dependency preflight before mutating anything. A missing REQUIRED dep
	// errors with the exact per-OS install command — bp prints it, it NEVER runs
	// brew/apt itself. Warn-only deps (vips) print and continue.
	for _, c := range localPreflightChecks(plan, lc) {
		if c.present {
			continue
		}
		if !c.required {
			if !opts.json() {
				fmt.Fprintf(w, "  warning: %s — %s\n", c.missing, c.hint())
			}
			continue
		}
		return fmt.Errorf("setup local: %s\n  %-13s %s\n  %-13s bp setup --target local%s --yes",
			c.missing, c.action+":", c.hint(), "then re-run:", dockerFlagSuffix(plan))
	}

	// Inverse preflight: a Barkpark server ALREADY answering on the local port
	// holds database connections, so the destructive reset step would die with
	// postgres ERROR 55006 (object_in_use). Fail early with the two ways out —
	// bp NEVER auto-kills a running server.
	if err := checkNoRunningServer(serverURL, plan); err != nil {
		return err
	}

	ctx := context.Background()

	// The reset drops data. When there is data to drop (the native dev
	// database, or the docker stack's database volume), ask first (default
	// no); off a terminal, refuse unless --drop-existing.
	if plan.Docker {
		reset, err := confirmDockerDrop(ctx, plan, lc, opts, w)
		if err != nil {
			return err
		}
		plan.dockerResetVolume = reset
	} else if err := confirmLocalDrop(ctx, plan, opts, w); err != nil {
		return err
	}

	// Clean profile: mint the admin token NOW (execute time, never plan time)
	// so the seed installs it and the chained connect persists it verified.
	adminToken := ""
	if profile == ProfileClean {
		tok, terr := GenerateAdminToken()
		if terr != nil {
			return fmt.Errorf("setup local: %w", terr)
		}
		adminToken = tok
	}
	steps := localSteps(plan, lc, envValue, envSet, adminToken)

	for _, s := range steps {
		if err := localExecStep(ctx, w, s); err != nil {
			return err
		}
	}

	// Bring-up succeeded — point bp here and apply the plugin selection by
	// reusing the CONNECT executor. The generated admin token (clean profile)
	// rides as the connection's bearer so the tier probe verifies it live.
	if !opts.json() {
		fmt.Fprintf(w, "\n>> Connecting bp to %s\n", serverURL)
	}
	connectPlan := SetupPlan{
		Target:    TargetConnect,
		Server:    serverURL,
		Token:     plan.Token,
		Workspace: plan.Workspace,
		Project:   plan.Project,
		Dataset:   plan.Dataset,
		Profile:   profile,
	}
	if adminToken != "" {
		connectPlan.Token = adminToken
	}
	// The demo profile mints no token: its seed installs the fixed dev token
	// docs/setup/SETUP.md names. Connect with it and print it last, saying
	// plainly what it is.
	lastToken, demo := adminToken, false
	if profile == ProfileDemo && plan.Token == "" {
		connectPlan.Token = demoDevToken
		lastToken, demo = demoDevToken, true
	}
	// Wire a Result even on the human path so the tier the probe resolved is
	// verifiable below (the JSON caller's pointer, when present, is reused).
	connOpts := opts
	var connResult Result
	if connOpts.Result == nil {
		connOpts.Result = &connResult
	}
	if err := localConnect(connectPlan, connOpts); err != nil {
		// The seed already installed the token: show it even though connect
		// failed, so a failed connect never swallows it.
		printAdminTokenLast(w, opts, lastToken, false, demo)
		return err
	}
	if adminToken != "" {
		// The probe ran with the freshly-minted token; anything below admin means
		// the seed did not install it (e.g. an existing unrevoked admin token made
		// the bootstrap skip). Surface it instead of silently saving a weak tier.
		if tier := connOpts.Result.Tier; tier != "admin" {
			return fmt.Errorf("setup local: generated admin token resolved tier %q, want admin — the seed may have skipped the token bootstrap (an unrevoked admin token already exists?)", tier)
		}
	}
	// Native path: the server bp started dies with the machine; teach the
	// restart line (with the env that must ride along: plugins, port, db).
	if !plan.Docker && !opts.json() {
		restart := "mix phx.server"
		if envSet {
			restart = "BARKPARK_PLUGINS=" + envValue + " " + restart
		}
		if env := plan.localEnv(); len(env) > 0 {
			restart = strings.Join(env, " ") + " " + restart
		}
		fmt.Fprintf(w, "\n  restart later with: cd %s && %s\n", lc.apiDir, restart)
	}
	if !opts.json() {
		fmt.Fprintf(w, "  Studio:             %s/studio\n", serverURL)
	}
	// The chained connect recorded a Result with target=connect; re-stamp it as
	// the outer "local" target so a JSON caller sees the mode it actually ran.
	if opts.Result != nil {
		opts.Result.Target = TargetLocal
	}
	// The admin token is the LAST line of output, so `| tail -n 1` gets it and
	// a reader never scrolls past it. Nothing may print after this.
	printAdminTokenLast(w, opts, lastToken, true, demo)
	return nil
}

// demoDevToken is the fixed admin token the demo seed installs
// (api/lib/barkpark/seeds/demo.ex, docs/setup/SETUP.md). It is the same on
// every demo install, so it is no secret.
const demoDevToken = "barkpark-dev-token"

// printAdminTokenLast writes the one-time admin-token banner with the token
// itself as the final line. saved says whether the connect step stored it.
func printAdminTokenLast(w io.Writer, opts Options, adminToken string, saved, demo bool) {
	if adminToken == "" || opts.json() {
		return
	}
	if demo {
		fmt.Fprintf(w, "\n  admin token: the demo profile's fixed dev token, the same on every demo install.\n")
		fmt.Fprintf(w, "  Anyone who can reach this server can use it, so keep the server local. For a token of your own, use --profile clean.\n")
		fmt.Fprintln(w, adminToken)
		return
	}
	where := "connect failed, so it is NOT saved; store it now"
	if saved {
		where = "also saved to " + configHint() + " (0600)"
	}
	fmt.Fprintf(w, "\n  admin token (shown once; %s):\n", where)
	fmt.Fprintln(w, adminToken)
}

// Seams for the local executor. Tests replace them so a run never execs mix,
// probes a real Postgres or connects to a real server.
var (
	localPreflightChecks = localPreflight
	localExecStep        = execLocalStep
	localConnect         = executeConnect
)

// execLocalStep runs one bring-up step: its WaitFor closure, or its argv with
// the MapErr post-processor, or plainly.
func execLocalStep(ctx context.Context, w io.Writer, s localStep) error {
	if s.WaitFor != nil {
		// A WaitFor step may still carry a Cmd for the dry-run display; the
		// closure is the real action (background start, health poll, …).
		return s.WaitFor(ctx, w)
	}
	if s.MapErr != nil {
		// Tee the step's output so the mapper can pattern-match it (e.g. the
		// reset step's object_in_use) while the user still sees it live.
		var buf bytes.Buffer
		if err := runStep(ctx, io.MultiWriter(w, &buf), s.step); err != nil {
			return s.MapErr(err, buf.String())
		}
		return nil
	}
	return runStep(ctx, w, s.step)
}

// buildLocalPlan builds the structured dry-run plan for the local bring-up. It
// mirrors the human plan exactly: the ordered bring-up steps, the plugin env,
// the destructive flag (it resets a DB), the dependency needs, and the
// connect-to target.
func buildLocalPlan(plan SetupPlan, _ Options) Plan {
	envValue, envSet := PluginsEnvValue(plan.Plugins)
	profile := plan.profileOrDefault()
	lc := resolveLocalContext()
	steps := localSteps(plan, lc, envValue, envSet, "") // no token at plan time

	p := Plan{
		Target:          TargetLocal,
		DryRun:          true,
		Destructive:     true, // resets a database
		RequiresConfirm: true, // --yes gates the real run
		Plugins:         planPlugins(plan.Plugins),
		Profile:         profile,
		ConnectTo:       plan.localURL(),
		Env:             map[string]string{"BARKPARK_SEED_PROFILE": profile},
	}
	if profile == ProfileClean {
		// Generated at execute time; the plan only ever shows the redaction.
		p.Env["BARKPARK_SEED_ADMIN_TOKEN"] = "****"
	}
	if envSet {
		p.Env["BARKPARK_PLUGINS"] = envValue
	}
	for _, kv := range plan.localEnv() {
		k, v, _ := strings.Cut(kv, "=")
		p.Env[k] = v
	}
	for _, c := range localPreflight(plan, lc) {
		p.Needs = append(p.Needs, PlanNeed{What: c.what, Present: c.present})
	}
	for _, s := range steps {
		p.addStep(s.Title, planCommand(s.step))
	}
	return p
}

// profileSummary renders the one-line human description of a seed profile for
// dry-run / confirm screens.
func profileSummary(profile string) string {
	if profile == ProfileDemo {
		return "demo (8 schemas, 27 docs)"
	}
	return "clean (papers + media)"
}

// planCommand renders a step's displayable command line for the structured plan
// (env prefix + cmd), or "" for narration-only steps.
func planCommand(s step) string {
	if s.Cmd == "" {
		return ""
	}
	if s.EnvLine != "" {
		return s.EnvLine + " " + s.Cmd
	}
	return s.Cmd
}

// localStep wraps a plan step with an optional inline wait closure. Docker
// bring-up needs a "wait for the db to be healthy" beat that is not a single
// shell command; WaitFor handles it inline while still appearing in the dry-run
// plan as narration.
type localStep struct {
	step
	WaitFor func(ctx context.Context, w writerLike) error

	// MapErr, when set, post-processes a failed runStep with the step's captured
	// output so a raw "exit status 1" can become an actionable error (e.g. the
	// reset step mapping postgres object_in_use onto "stop the dev server").
	MapErr func(err error, output string) error
}

// writerLike is the minimal writer the wait closures need (io.Writer).
type writerLike = interface{ Write(p []byte) (int, error) }

// ── repo self-sufficiency ────────────────────────────────────────────────────

// localContext resolves WHERE the local bring-up runs: an existing checkout
// found above cwd, or the managed clone at ${BARKPARK_HOME:-~/.barkpark}/src
// for a curl-installed bp with no checkout anywhere.
type localContext struct {
	root     string // repo root every step runs under
	apiDir   string // <root>/api
	clone    bool   // no checkout found — a clone/pull step is prepended
	cloneNew bool   // clone=true and root does not exist yet (git clone vs pull)
}

// resolveLocalContext finds a checkout via locateRepo, else targets the managed
// clone dir (existing dir → pull --ff-only, absent → fresh shallow clone).
func resolveLocalContext() localContext {
	if root, err := locateRepo(); err == nil {
		return localContext{root: root, apiDir: filepath.Join(root, "api")}
	}
	root := filepath.Join(barkparkHome(), "src")
	lc := localContext{root: root, apiDir: filepath.Join(root, "api"), clone: true, cloneNew: true}
	if st, err := os.Stat(root); err == nil && st.IsDir() {
		lc.cloneNew = false
	}
	return lc
}

// locateRepo walks up from cwd (bounded, like locateDeployScript) looking for a
// barkpark checkout, identified by api/mix.exs. Returns the repo root.
func locateRepo() (string, error) {
	dir, err := os.Getwd()
	if err != nil {
		return "", err
	}
	for i := 0; i < 8; i++ {
		cand := filepath.Join(dir, "api", "mix.exs")
		if st, serr := os.Stat(cand); serr == nil && !st.IsDir() {
			return dir, nil
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			break
		}
		dir = parent
	}
	return "", fmt.Errorf("no barkpark checkout (api/mix.exs) found above %s", dir)
}

// barkparkHome is ${BARKPARK_HOME:-~/.barkpark} — the same convention
// bin/barkpark-pg uses (docs/setup/personal-local.md).
func barkparkHome() string {
	if h := strings.TrimSpace(os.Getenv("BARKPARK_HOME")); h != "" {
		return h
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return ".barkpark"
	}
	return filepath.Join(home, ".barkpark")
}

// phxLogPath is where the background Phoenix server's output lands.
func phxLogPath() string {
	return filepath.Join(barkparkHome(), "phx.log")
}

// ── dependency preflight ─────────────────────────────────────────────────────

// depCheck is one preflight prerequisite: what it is, whether it was found, a
// short "what's wrong" line, the action verb, and the per-OS install hints. bp
// only ever PRINTS the hint — running package managers from a Go binary is a
// support trap (sudo, Homebrew prompts, PATH drift), so there is no
// --install-deps and never will be in v1.
type depCheck struct {
	what     string
	present  bool
	required bool   // false = warn-only (vips)
	missing  string // "mix (Elixir) not found on PATH"
	action   string // "install it" / "install + start it"
	darwin   string
	linux    string
}

// hint returns the per-OS install command for this dependency.
func (c depCheck) hint() string {
	if runtime.GOOS == "darwin" {
		return c.darwin
	}
	return c.linux
}

// dockerFlagSuffix keeps the re-run hint faithful to the chosen mode.
func dockerFlagSuffix(plan SetupPlan) string {
	if plan.Docker {
		return " --docker"
	}
	return ""
}

// localPreflight builds the ordered dependency checks for the chosen path.
// Docker: docker CLI + a running daemon. Native: mix, postgres answering on
// :5432 (required), vips (warn-only — image derivatives degrade without it).
// git is required on either path when the repo must be cloned.
func localPreflight(plan SetupPlan, lc localContext) []depCheck {
	var checks []depCheck
	if lc.clone {
		checks = append(checks, depCheck{
			what:     "git",
			present:  lookExec("git"),
			required: true,
			missing:  "`git` not found on PATH (needed to clone the barkpark repo)",
			action:   "install it",
			darwin:   "xcode-select --install",
			linux:    "sudo apt-get install -y git",
		})
	}
	if plan.Docker {
		checks = append(checks, depCheck{
			what:     "docker (daemon running)",
			present:  lookExec("docker") && dockerDaemonUp(),
			required: true,
			missing:  "docker is not available (CLI missing or the daemon is not running)",
			action:   "install + start it",
			darwin:   "install Docker Desktop (https://www.docker.com/products/docker-desktop) and start it",
			linux:    "curl -fsSL https://get.docker.com | sh && sudo systemctl start docker",
		})
		return checks
	}
	checks = append(checks,
		depCheck{
			what:     "mix (Elixir)",
			present:  lookExec("mix"),
			required: true,
			missing:  "`mix` (Elixir) not found on PATH",
			action:   "install it",
			darwin:   "brew install elixir",
			linux:    "sudo apt-get install -y elixir erlang-dev",
		},
		depCheck{
			what:     "postgres on localhost:5432",
			present:  tcpAnswering("localhost:5432"),
			required: true,
			missing:  "postgres is not answering on localhost:5432",
			action:   "install + start it",
			darwin:   "brew install postgresql@17 && brew services start postgresql@17",
			linux:    "sudo apt-get install -y postgresql postgresql-contrib && sudo systemctl start postgresql",
		},
		depCheck{
			what:     "vips (image processing)",
			present:  lookExec("vips"),
			required: false, // warn-only: media uploads work, derivatives degrade
			missing:  "`vips` not found on PATH (media image derivatives will be degraded)",
			action:   "install it",
			darwin:   "brew install vips",
			linux:    "sudo apt-get install -y libvips-dev libvips-tools",
		},
	)
	return checks
}

// tcpAnswering reports whether something accepts a TCP connection at addr
// within a short dial timeout (the postgres liveness probe).
func tcpAnswering(addr string) bool {
	conn, err := net.DialTimeout("tcp", addr, 1500*time.Millisecond)
	if err != nil {
		return false
	}
	conn.Close()
	return true
}

// dockerDaemonUp reports whether `docker info` succeeds (CLI present AND the
// daemon answering).
func dockerDaemonUp() bool {
	_, err := runCapture(context.Background(), "docker", "info")
	return err == nil
}

// checkNoRunningServer is the inverse server preflight: it FAILS when a
// Barkpark server already answers at baseURL, because that server holds
// database connections and the destructive reset step would die with postgres
// ERROR 55006 (object_in_use). The error spells out the only two ways forward;
// bp never kills the running server itself.
func checkNoRunningServer(baseURL string, plan SetupPlan) error {
	if !barkparkAnswering(baseURL) {
		return nil
	}
	host := baseURL
	if u, err := url.Parse(baseURL); err == nil && u.Host != "" {
		host = u.Host
	}
	return fmt.Errorf("setup local: a Barkpark dev server is already running on %s and holds database connections — `%s` would fail (object_in_use)\n  %-13s stop it (Ctrl-C in its terminal), then re-run: bp setup --target local%s --yes\n  %-13s use the running server instead: bp setup --target connect --server %s",
		host, destructiveStepName(plan), "option 1:", dockerFlagSuffix(plan), "option 2:", baseURL)
}

// barkparkAnswering reports whether something that LOOKS like Barkpark answers
// at baseURL: a 2xx JSON body on /v1/capabilities (the same endpoint
// waitServerUp gates on) or on /status.json. A connection refused, a non-2xx,
// or a non-JSON body all read as "no server".
//
// The fallback is /status.json, NOT the legacy /api/schemas: that route pipes
// through BarkparkWeb.Plugs.LegacyDeprecation and carries a published
// `sunset: Wed, 31 Dec 2026 23:59:59 GMT`, so after removal an OLDER running
// server (one that predates /v1/capabilities) would read as "no server" and
// `bp setup --target local` would run its destructive step into a live DB.
// /status.json answers a JSON object, so the `{`/`[` body shape still holds.
func barkparkAnswering(baseURL string) bool {
	client := &http.Client{Timeout: 2 * time.Second}
	for _, path := range []string{"/v1/capabilities", "/status.json"} {
		resp, err := client.Get(baseURL + path)
		if err != nil {
			continue
		}
		body, _ := io.ReadAll(io.LimitReader(resp.Body, 512))
		resp.Body.Close()
		if resp.StatusCode < 200 || resp.StatusCode >= 300 {
			continue
		}
		trimmed := bytes.TrimSpace(body)
		if len(trimmed) > 0 && (trimmed[0] == '{' || trimmed[0] == '[') {
			return true
		}
	}
	return false
}

// wrapEctoResetErr maps a failed reset step onto an actionable error when its
// output shows postgres refused the drop because live sessions hold the
// database (ERROR 55006 object_in_use). checkNoRunningServer catches the
// dev-server-on-:4000 case before any step runs; this covers every other
// holder — an `iex -S mix` shell, a psql session, a server on a non-default
// port. Unrelated failures pass through untouched.
func wrapEctoResetErr(err error, output string) error {
	return wrapEctoResetErrAt(localServerURL)(err, output)
}

// wrapEctoResetErrAt is wrapEctoResetErr naming the server URL of this run.
func wrapEctoResetErrAt(serverURL string) func(error, string) error {
	return func(err error, output string) error { return wrapEctoResetErrURL(err, output, serverURL) }
}

func wrapEctoResetErrURL(err error, output, serverURL string) error {
	if !strings.Contains(output, "object_in_use") && !strings.Contains(output, "is being accessed by other users") {
		return err
	}
	return fmt.Errorf("%w\n  the database is held by other sessions (object_in_use) — a running dev server or iex shell?\n  %-13s stop them (Ctrl-C in their terminals), then re-run\n  %-13s if a dev server is already up, use it instead: bp setup --target connect --server %s",
		err, "option 1:", "option 2:", serverURL)
}

// ── step plans ───────────────────────────────────────────────────────────────

// cloneStep is the prepended bring-up step when no checkout exists: a fresh
// shallow clone into the managed dir, or a fast-forward pull on a re-run.
func cloneStep(lc localContext) localStep {
	if lc.cloneNew {
		return localStep{step: step{
			Title: "clone the barkpark repo (no checkout found above the working directory)",
			Cmd:   fmt.Sprintf("git clone --depth 1 %s %s", localRepoURL, lc.root),
			Argv:  []string{"git", "clone", "--depth", "1", localRepoURL, lc.root},
		}}
	}
	return localStep{step: step{
		Title: "update the managed barkpark clone (fast-forward only)",
		Cmd:   fmt.Sprintf("git -C %s pull --ff-only", lc.root),
		Argv:  []string{"git", "-C", lc.root, "pull", "--ff-only"},
	}}
}

// localSteps builds the ordered bring-up plan for either path, every step
// rooted at the resolved checkout (lc.root / lc.apiDir). Every command is
// rendered for the dry run; the destructive DB step is explicit so the confirm
// gate message can name it. adminToken is the freshly-generated clean-profile
// token on a real run, "" at plan/dry-run time — the seed step's EnvLine always
// shows the redacted **** so the live value never echoes.
func localSteps(plan SetupPlan, lc localContext, envValue string, envSet bool, adminToken string) []localStep {
	pluginEnv := ""
	var pluginRealEnv []string
	if envSet {
		pluginEnv = "BARKPARK_PLUGINS=" + envValue
		pluginRealEnv = []string{"BARKPARK_PLUGINS=" + envValue}
	}
	profile := plan.profileOrDefault()
	serverURL := plan.localURL()

	// --db-name and --port ride on every native mix step and the server.
	localEnv := plan.localEnv()
	localEnvLine := strings.Join(localEnv, " ")
	joinLine := func(parts ...string) string {
		var keep []string
		for _, p := range parts {
			if p != "" {
				keep = append(keep, p)
			}
		}
		return strings.Join(keep, " ")
	}

	// Seed env: the display line (redacted) and the real process env.
	seedEnvLine := joinLine(localEnvLine, "BARKPARK_SEED_PROFILE="+profile)
	seedEnv := append(append([]string{}, localEnv...), "BARKPARK_SEED_PROFILE="+profile)
	if profile == ProfileClean {
		seedEnvLine += " BARKPARK_SEED_ADMIN_TOKEN=****"
		if adminToken != "" {
			seedEnv = append(seedEnv, "BARKPARK_SEED_ADMIN_TOKEN="+adminToken)
		}
	}

	var steps []localStep
	if lc.clone {
		steps = append(steps, cloneStep(lc))
	}

	if plan.Docker {
		// The api image is a `mix release`: it has no mix, and its entrypoint
		// migrates and seeds on every boot. So the docker path seeds by booting:
		// `docker compose up` hands the seed profile and the admin token to the
		// entrypoint through the docker client's environment (compose passes
		// bare `- BARKPARK_SEED_ADMIN_TOKEN` through), never through argv. A
		// reset is `docker compose down -v`, and it runs only when the stack's
		// database volume already exists and the user said yes (confirmLocalDrop).
		upEnv := append(append([]string{}, seedEnv...), pluginRealEnv...)
		if plan.dockerResetVolume {
			steps = append(steps, localStep{step: step{
				Title: "reset: remove the earlier stack and its database volume",
				Cmd:   "docker compose down -v --remove-orphans",
				Argv:  []string{"docker", "compose", "down", "-v", "--remove-orphans"},
				Dir:   lc.root,
			}})
		}
		return append(steps,
			localStep{
				step: step{
					Title: "write .env with generated secrets (an existing .env is kept)",
					Cmd:   "(bp writes " + filepath.Join(lc.root, ".env") + ", mode 600)",
				},
				WaitFor: func(ctx context.Context, w writerLike) error {
					return ensureComposeEnv(w, lc.root, plan)
				},
			},
			localStep{step: step{
				Title:   "build the image and start the stack (the server migrates and seeds as it boots)",
				Cmd:     "docker compose up -d --build",
				Argv:    []string{"docker", "compose", "up", "-d", "--build"},
				Dir:     lc.root,
				EnvLine: joinLine(seedEnvLine, pluginEnv),
				// compose maps ${PORT:-4000} on the host and passes the seed env
				// and BARKPARK_PLUGINS through from this process environment.
				Env: upEnv,
			}},
			localStep{
				step: step{Title: "wait for the API to answer on " + serverURL},
				WaitFor: func(ctx context.Context, w writerLike) error {
					// The first boot runs every migration and the seed.
					return waitServerUp(ctx, w, serverURL, 300*time.Second)
				},
			},
		)
	}
	serverEnv := append(append([]string{}, localEnv...), pluginRealEnv...)

	// Native path.
	return append(steps,
		localStep{step: step{
			Title: "verify Elixir/mix is installed",
			Cmd:   "mix --version",
			Argv:  []string{"mix", "--version"},
		}},
		localStep{step: step{
			Title: "fetch Elixir deps",
			Cmd:   "mix deps.get",
			Argv:  []string{"mix", "deps.get"},
			Dir:   lc.apiDir,
		}},
		localStep{step: step{
			Title:   "reset + seed the database (drop, create, migrate, seed)",
			Cmd:     "mix ecto.reset",
			Argv:    []string{"mix", "ecto.reset"},
			Dir:     lc.apiDir,
			EnvLine: seedEnvLine,
			Env:     seedEnv,
		}, MapErr: wrapEctoResetErrAt(serverURL)},
		localStep{
			step: step{
				Title:   fmt.Sprintf("start Phoenix in the background on :%d (logs: %s)", plan.localPortOrDefault(), phxLogPath()),
				Cmd:     "mix phx.server",
				Dir:     lc.apiDir,
				EnvLine: joinLine(localEnvLine, pluginEnv),
			},
			// runStep would BLOCK on mix phx.server (cmd.Run waits forever), so the
			// real action is a detached background start + the capabilities poll
			// below — verified at build time, exactly the nohup+poll fallback the
			// plan specified.
			WaitFor: func(ctx context.Context, w writerLike) error {
				return startPhoenixBackground(w, lc.apiDir, serverEnv)
			},
		},
		localStep{
			step: step{Title: "wait for the API to answer on " + serverURL},
			WaitFor: func(ctx context.Context, w writerLike) error {
				// Generous: the first dev boot compiles the whole Phoenix app.
				return waitServerUp(ctx, w, serverURL, 300*time.Second)
			},
		},
	)
}

// openPhxLog opens the dev server's log for append, owner-only: the log carries
// request logs and any error that echoes parameters, and the server runs with the
// setup's seed environment. Directory 0700, file 0600 — and an existing file or
// directory left looser by an older bp is tightened (OpenFile's mode applies only
// on create).
func openPhxLog(logPath string) (*os.File, error) {
	dir := filepath.Dir(logPath)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, fmt.Errorf("create %s: %w", dir, err)
	}
	if err := os.Chmod(dir, 0o700); err != nil {
		return nil, fmt.Errorf("chmod %s: %w", dir, err)
	}
	f, err := os.OpenFile(logPath, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		return nil, fmt.Errorf("open phx log %s: %w", logPath, err)
	}
	if err := f.Chmod(0o600); err != nil {
		f.Close()
		return nil, fmt.Errorf("chmod phx log %s: %w", logPath, err)
	}
	return f, nil
}

// startPhoenixBackground starts `mix phx.server` detached (own session, output
// to ~/.barkpark/phx.log) so it survives bp exiting, and returns immediately —
// waitServerUp gates the connect chain on the server actually answering.
func startPhoenixBackground(w writerLike, apiDir string, env []string) error {
	logPath := phxLogPath()
	// The detached server writes phx.log directly (bp exits), so the cap is
	// applied at each start: an over-cap log moves to phx.log.1…5 first. For a
	// long-running server use `bp setup agent`, which rotates while it runs.
	if err := logrotate.RotateIfOver(logPath, logrotate.DefaultMaxBytes, logrotate.DefaultKeep); err != nil {
		return fmt.Errorf("rotate %s: %w", logPath, err)
	}
	f, err := openPhxLog(logPath)
	if err != nil {
		return err
	}
	defer f.Close()

	cmd := backgroundCommand("mix", "phx.server")
	cmd.Dir = apiDir
	if len(env) > 0 {
		cmd.Env = append(os.Environ(), env...)
	}
	cmd.Stdout = f
	cmd.Stderr = f
	if err := cmd.Start(); err != nil {
		return fmt.Errorf("start mix phx.server: %w", err)
	}
	fmt.Fprintf(asWriter(w), ">> Started Phoenix in the background (pid %d, logs: %s)\n", cmd.Process.Pid, logPath)
	go func() { _ = cmd.Wait() }() // reap if it dies while bp is still running
	return nil
}

// waitServerUp polls GET <baseURL>/v1/capabilities until a 2xx or the timeout.
// It is the readiness gate between the bring-up steps and the connect chain.
func waitServerUp(ctx context.Context, w writerLike, baseURL string, timeout time.Duration) error {
	fmt.Fprintf(asWriter(w), ">> Waiting for %s/v1/capabilities to answer…\n", baseURL)
	deadline := time.Now().Add(timeout)
	client := &http.Client{Timeout: 3 * time.Second}
	for time.Now().Before(deadline) {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		resp, err := client.Get(baseURL + "/v1/capabilities")
		if err == nil {
			resp.Body.Close()
			if resp.StatusCode >= 200 && resp.StatusCode < 300 {
				fmt.Fprintln(asWriter(w), "   server is up")
				return nil
			}
		}
		time.Sleep(2 * time.Second)
	}
	return fmt.Errorf("timed out waiting for %s to answer (check the logs: %s)", baseURL, phxLogPath())
}

// localStepsAsSteps projects []localStep down to []step for the shared dry-run
// renderer (the WaitFor closures carry no display state beyond their Title).
func localStepsAsSteps(in []localStep) []step {
	out := make([]step, len(in))
	for i, s := range in {
		out[i] = s.step
	}
	return out
}

// destructiveStepName returns the human name of the DB-resetting step for the
// confirm-gate error message.
func destructiveStepName(plan SetupPlan) string {
	if plan.Docker {
		return "docker compose down -v (when the stack's database volume exists)"
	}
	return "mix ecto.reset"
}

// backgroundCommand builds an exec.Cmd detached from bp's process group so the
// child outlives bp's exit and never holds the terminal. The detach mechanism is
// platform-specific — see local_unix.go (Setsid) and local_windows.go
// (CREATE_NEW_PROCESS_GROUP).
