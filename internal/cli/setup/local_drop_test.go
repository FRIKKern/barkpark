package setup

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

// fakeLocalBox stands in for the machine a local bring-up runs on: the
// databases a Postgres holds, and a record of every step bp ran. Its reset
// step does what `mix ecto.reset` does to the database the step's env names
// (BARKPARK_DEV_DATABASE, else barkpark_dev): drop it and create it again.
// No test here execs mix, opens a real database or starts a server.
type fakeLocalBox struct {
	dbs        map[string]string // name -> content marker
	probed     []string          // names localDBExists was asked about
	ran        []localStep       // every step bp executed, in order
	connected  bool
	connectErr error
	volume     string // the docker stack's pgdata volume content, "" = absent
	connToken  string // the token connect was handed
}

func newFakeLocalBox(t *testing.T, dbs ...string) *fakeLocalBox {
	t.Helper()
	box := &fakeLocalBox{dbs: map[string]string{}}
	for _, name := range dbs {
		box.dbs[name] = "someone's content"
	}

	// A checkout above cwd, so no clone step; BARKPARK_HOME in a temp dir.
	root := t.TempDir()
	if err := os.MkdirAll(filepath.Join(root, "api"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "api", "mix.exs"), []byte("# fake\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	chdir(t, root)
	t.Setenv("BARKPARK_HOME", t.TempDir())

	oldExists, oldPre, oldExec, oldConnect, oldVol := localDBExists, localPreflightChecks, localExecStep, localConnect, dockerDBVolume
	t.Cleanup(func() {
		localDBExists, localPreflightChecks, localExecStep, localConnect, dockerDBVolume = oldExists, oldPre, oldExec, oldConnect, oldVol
	})
	dockerDBVolume = func(context.Context, string) (string, bool, error) {
		return "barkpark_pgdata", box.volume != "", nil
	}
	localDBExists = func(_ context.Context, name string) (bool, error) {
		box.probed = append(box.probed, name)
		_, ok := box.dbs[name]
		return ok, nil
	}
	localPreflightChecks = func(SetupPlan, localContext) []depCheck { return nil }
	localExecStep = func(_ context.Context, w io.Writer, s localStep) error {
		box.ran = append(box.ran, s)
		fmt.Fprintf(w, ">> %s\n", s.Title)
		if strings.Join(s.Argv, " ") == "docker compose down -v --remove-orphans" {
			box.volume = "" // the stack's database and uploads are gone
		}
		if len(s.Argv) >= 4 && strings.Join(s.Argv[:4], " ") == "docker compose up -d" && box.volume == "" {
			box.volume = "fresh seed"
		}
		if len(s.Argv) >= 2 && s.Argv[0] == "mix" && s.Argv[1] == "ecto.reset" {
			name := envValue(s.Env, "BARKPARK_DEV_DATABASE")
			if name == "" {
				name = "barkpark_dev"
			}
			delete(box.dbs, name)        // ecto.drop
			box.dbs[name] = "fresh seed" // ecto.create + migrate + seed
		}
		return nil
	}
	localConnect = func(plan SetupPlan, opts Options) error {
		w := opts.out()
		box.connToken = plan.Token
		fmt.Fprintf(w, "connected to %s\n  bp whoami: admin\n  next: bp capabilities\n", plan.Server)
		if box.connectErr != nil {
			return box.connectErr
		}
		box.connected = true
		if opts.Result != nil {
			opts.Result.Tier = "admin"
		}
		return nil
	}
	return box
}

// envValue returns NAME's value from a KEY=VALUE list, or "".
func envValue(env []string, name string) string {
	for _, kv := range env {
		if k, v, ok := strings.Cut(kv, "="); ok && k == name {
			return v
		}
	}
	return ""
}

// closedPort returns a port above the OS's ephemeral floor that nothing
// listens on, so the running-server preflight sees no server.
func closedPort(t *testing.T) int {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	port := ln.Addr().(*net.TCPAddr).Port
	ln.Close()
	return port
}

// adminTokenFromSteps returns the token bp handed the seed step.
func adminTokenFromSteps(t *testing.T, ran []localStep) string {
	t.Helper()
	for _, s := range ran {
		if tok := envValue(s.Env, "BARKPARK_SEED_ADMIN_TOKEN"); tok != "" {
			return tok
		}
	}
	t.Fatal("no step carried BARKPARK_SEED_ADMIN_TOKEN")
	return ""
}

func ranReset(ran []localStep) bool {
	for _, s := range ran {
		if len(s.Argv) >= 2 && s.Argv[1] == "ecto.reset" {
			return true
		}
	}
	return false
}

// TestLocalExistingDBRefusedOffTerminal: barkpark_dev exists and the run is
// not on a terminal (no Stdin). Even with --yes, bp refuses before any step,
// exits with an error that names both ways out, and barkpark_dev keeps its
// content.
func TestLocalExistingDBRefusedOffTerminal(t *testing.T) {
	box := newFakeLocalBox(t, "barkpark_dev")
	var out bytes.Buffer
	err := Execute(SetupPlan{Target: TargetLocal, Port: closedPort(t)}, Options{Confirm: true, Out: &out})
	if err == nil {
		t.Fatal("setup local must refuse to drop an existing barkpark_dev off a terminal")
	}
	for _, want := range []string{`database "barkpark_dev" already exists`, "nothing was run", "--db-name", "--drop-existing"} {
		if !strings.Contains(err.Error(), want) {
			t.Fatalf("error missing %q:\n%s", want, err)
		}
	}
	if len(box.ran) != 0 || box.connected {
		t.Fatalf("no step may run after the refusal, ran %d steps, connected=%v", len(box.ran), box.connected)
	}
	if box.dbs["barkpark_dev"] != "someone's content" {
		t.Fatalf("barkpark_dev was touched: %q", box.dbs["barkpark_dev"])
	}
}

// TestLocalExistingDBAsksDefaultNo: on a terminal bp asks before dropping, and
// an empty answer (Enter) is no: nothing runs and barkpark_dev is untouched.
func TestLocalExistingDBAsksDefaultNo(t *testing.T) {
	for _, answer := range []string{"\n", "n\n", "no\n", ""} {
		t.Run(strconv.Quote(answer), func(t *testing.T) {
			box := newFakeLocalBox(t, "barkpark_dev")
			var out bytes.Buffer
			err := Execute(SetupPlan{Target: TargetLocal, Port: closedPort(t)},
				Options{Confirm: true, Out: &out, Stdin: strings.NewReader(answer)})
			if !strings.Contains(out.String(), "Drop barkpark_dev and start over? [y/N]") {
				t.Fatalf("bp did not ask before dropping; output:\n%s", out.String())
			}
			if err == nil || !strings.Contains(err.Error(), `kept database "barkpark_dev"`) {
				t.Fatalf("answer %q must keep the database, got err %v", answer, err)
			}
			if len(box.ran) != 0 {
				t.Fatalf("answer %q: %d steps ran, want 0", answer, len(box.ran))
			}
			if box.dbs["barkpark_dev"] != "someone's content" {
				t.Fatalf("barkpark_dev was touched: %q", box.dbs["barkpark_dev"])
			}
		})
	}
}

// TestLocalExistingDBAsksYesResets: answering y is the explicit yes; only then
// does the reset step run, and it resets barkpark_dev and nothing else.
func TestLocalExistingDBAsksYesResets(t *testing.T) {
	box := newFakeLocalBox(t, "barkpark_dev", "other_db")
	var out bytes.Buffer
	if err := Execute(SetupPlan{Target: TargetLocal, Port: closedPort(t)},
		Options{Confirm: true, Out: &out, Stdin: strings.NewReader("y\n")}); err != nil {
		t.Fatalf("setup after y: %v\n%s", err, out.String())
	}
	if !ranReset(box.ran) {
		t.Fatal("the reset step must run after y")
	}
	if box.dbs["barkpark_dev"] != "fresh seed" || box.dbs["other_db"] != "someone's content" {
		t.Fatalf("want barkpark_dev reset and other_db untouched, got %v", box.dbs)
	}
}

// TestLocalNewDBNameLeavesBarkparkDevUntouched is the self-hoster's path on a
// box where barkpark_dev already exists: --db-name picks a new database and
// --port a new port. No question is needed (that database does not exist),
// every mix step and the server get the name and port, and barkpark_dev keeps
// its content.
func TestLocalNewDBNameLeavesBarkparkDevUntouched(t *testing.T) {
	box := newFakeLocalBox(t, "barkpark_dev")
	port := closedPort(t)
	var out bytes.Buffer
	plan := SetupPlan{Target: TargetLocal, Port: port, DBName: "bp_selfhost_test"}
	if err := Execute(plan, Options{Confirm: true, Out: &out}); err != nil {
		t.Fatalf("setup with a new --db-name: %v\n%s", err, out.String())
	}
	if strings.Contains(out.String(), "[y/N]") {
		t.Fatalf("a database that does not exist needs no question:\n%s", out.String())
	}
	for _, name := range box.probed {
		if name != "bp_selfhost_test" {
			t.Fatalf("bp probed %q; it should only ask about the database it resets", name)
		}
	}
	if box.dbs["barkpark_dev"] != "someone's content" {
		t.Fatalf("barkpark_dev was touched: %q", box.dbs["barkpark_dev"])
	}
	if box.dbs["bp_selfhost_test"] != "fresh seed" {
		t.Fatalf("bp_selfhost_test was not created: %v", box.dbs)
	}
	wantPort := "PORT=" + strconv.Itoa(port)
	for _, s := range box.ran {
		isMixDB := len(s.Argv) >= 2 && s.Argv[0] == "mix" && s.Argv[1] == "ecto.reset"
		if isMixDB && envValue(s.Env, "BARKPARK_DEV_DATABASE") != "bp_selfhost_test" {
			t.Fatalf("reset step env %v lacks BARKPARK_DEV_DATABASE=bp_selfhost_test", s.Env)
		}
		if strings.HasPrefix(s.Title, "start Phoenix") && !strings.Contains(s.EnvLine, wantPort) {
			t.Fatalf("server start shows %q, want %s", s.EnvLine, wantPort)
		}
	}
	if !strings.Contains(out.String(), "http://localhost:"+strconv.Itoa(port)) {
		t.Fatalf("output never names the chosen port:\n%s", out.String())
	}
}

// TestLocalDropExistingFlagIsTheExplicitYes: --drop-existing lets a run off a
// terminal reset a database that exists, and says so.
func TestLocalDropExistingFlagIsTheExplicitYes(t *testing.T) {
	box := newFakeLocalBox(t, "barkpark_dev")
	var out bytes.Buffer
	if err := Execute(SetupPlan{Target: TargetLocal, Port: closedPort(t), DropExisting: true},
		Options{Confirm: true, Out: &out}); err != nil {
		t.Fatalf("setup --drop-existing: %v", err)
	}
	if !strings.Contains(out.String(), "--drop-existing given") || !ranReset(box.ran) {
		t.Fatalf("want the reset to run and be announced:\n%s", out.String())
	}
}

// TestLocalProbeFailureIsNotAYes: when bp cannot tell whether the database
// exists, it does not assume it is safe to drop.
func TestLocalProbeFailureIsNotAYes(t *testing.T) {
	box := newFakeLocalBox(t)
	localDBExists = func(context.Context, string) (bool, error) { return false, errors.New("psql is not on PATH") }
	err := Execute(SetupPlan{Target: TargetLocal, Port: closedPort(t)}, Options{Confirm: true, Out: io.Discard})
	if err == nil || !strings.Contains(err.Error(), "could not check") {
		t.Fatalf("want a refusal that says the check failed, got %v", err)
	}
	if len(box.ran) != 0 {
		t.Fatalf("%d steps ran after a failed probe", len(box.ran))
	}
}

// TestLocalAdminTokenIsLastLine: when the wizard finishes, the admin token the
// seed installed is the last line of output, after the connect receipt, the
// restart line and the Studio URL.
func TestLocalAdminTokenIsLastLine(t *testing.T) {
	box := newFakeLocalBox(t)
	var out bytes.Buffer
	if err := Execute(SetupPlan{Target: TargetLocal, Port: closedPort(t), DBName: "bp_token_test"},
		Options{Confirm: true, Out: &out}); err != nil {
		t.Fatalf("setup: %v\n%s", err, out.String())
	}
	token := adminTokenFromSteps(t, box.ran)
	lines := strings.Split(strings.TrimRight(out.String(), "\n"), "\n")
	if last := lines[len(lines)-1]; last != token {
		t.Fatalf("last line is %q, want the admin token; output:\n%s", last, out.String())
	}
	if strings.Count(out.String(), token) != 1 {
		t.Fatalf("the admin token must be printed exactly once")
	}
	for _, want := range []string{"connected to", "restart later with:", "Studio:", "admin token (shown once"} {
		if !strings.Contains(out.String(), want) {
			t.Fatalf("output missing %q before the token:\n%s", want, out.String())
		}
	}
}

// TestLocalAdminTokenLastLineWhenConnectFails: a failed connect still shows
// the token the seed installed, as the last line, and says it is not saved.
func TestLocalAdminTokenLastLineWhenConnectFails(t *testing.T) {
	box := newFakeLocalBox(t)
	box.connectErr = errors.New("connect: probe failed")
	var out bytes.Buffer
	err := Execute(SetupPlan{Target: TargetLocal, Port: closedPort(t), DBName: "bp_token_test"},
		Options{Confirm: true, Out: &out})
	if err == nil {
		t.Fatal("want the connect error")
	}
	token := adminTokenFromSteps(t, box.ran)
	lines := strings.Split(strings.TrimRight(out.String(), "\n"), "\n")
	if last := lines[len(lines)-1]; last != token {
		t.Fatalf("last line is %q, want the admin token", last)
	}
	if !strings.Contains(out.String(), "NOT saved") {
		t.Fatalf("output must say the token is not saved:\n%s", out.String())
	}
}

// TestLocalJSONNeverPrintsToken: -o json keeps the token out of the prose.
func TestLocalJSONNeverPrintsToken(t *testing.T) {
	box := newFakeLocalBox(t)
	var out bytes.Buffer
	if err := Execute(SetupPlan{Target: TargetLocal, Port: closedPort(t), DBName: "bp_token_test"},
		Options{Confirm: true, Out: &out, JSON: true, Result: &Result{}}); err != nil {
		t.Fatalf("setup: %v", err)
	}
	if token := adminTokenFromSteps(t, box.ran); strings.Contains(out.String(), token) {
		t.Fatal("JSON mode printed the admin token in prose")
	}
}

// TestValidateLocalFlags: --port and --db-name are checked before anything runs.
func TestValidateLocalFlags(t *testing.T) {
	bad := []SetupPlan{
		{Target: TargetLocal, Port: 70000},
		{Target: TargetLocal, DBName: "Barkpark-Dev"},
		{Target: TargetLocal, DBName: "x; DROP DATABASE barkpark_dev"},
		{Target: TargetLocal, DBName: "bp_x", Docker: true},
	}
	for _, p := range bad {
		if err := p.Validate(); err == nil {
			t.Errorf("Validate(%+v) = nil, want an error", p)
		}
	}
	good := []SetupPlan{
		{Target: TargetLocal},
		{Target: TargetLocal, Port: 4100, DBName: "barkpark_local"},
		{Target: TargetLocal, Port: 4100, Docker: true},
		{Target: TargetLocal, DropExisting: true, Docker: true},
	}
	for _, p := range good {
		if err := p.Validate(); err != nil {
			t.Errorf("Validate(%+v) = %v", p, err)
		}
	}
}

// TestBuildLocalPlanCarriesPortAndDB: the dry-run plan names the chosen port
// and database.
func TestBuildLocalPlanCarriesPortAndDB(t *testing.T) {
	newFakeLocalBox(t)
	p := buildLocalPlan(SetupPlan{Target: TargetLocal, Port: 4100, DBName: "barkpark_local"}, Options{})
	if p.ConnectTo != "http://localhost:4100" {
		t.Fatalf("ConnectTo = %q", p.ConnectTo)
	}
	if p.Env["PORT"] != "4100" || p.Env["BARKPARK_DEV_DATABASE"] != "barkpark_local" {
		t.Fatalf("env = %v", p.Env)
	}
	var reset string
	for _, s := range p.Steps {
		if strings.Contains(s.Command, "ecto.reset") {
			reset = s.Command
		}
	}
	if !strings.Contains(reset, "BARKPARK_DEV_DATABASE=barkpark_local") {
		t.Fatalf("reset command %q does not name the database", reset)
	}
}
