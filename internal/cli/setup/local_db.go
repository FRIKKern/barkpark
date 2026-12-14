package setup

import (
	"bufio"
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// defaultLocalPort is the port a local bring-up serves on when --port is absent.
// localServerURL is the same port as a URL.
const defaultLocalPort = 4000

// defaultLocalDBName is the database api/config/dev.exs uses when
// BARKPARK_DEV_DATABASE is unset.
const defaultLocalDBName = "barkpark_dev"

// dbNamePattern is the shape --db-name accepts: a plain, unquoted Postgres
// identifier. Anything else is refused before a step runs, so the name can sit
// in the existence probe's SQL without quoting tricks.
var dbNamePattern = regexp.MustCompile(`^[a-z_][a-z0-9_]{0,62}$`)

// localPortOrDefault is the port the local server listens on.
func (p SetupPlan) localPortOrDefault() int {
	if p.Port == 0 {
		return defaultLocalPort
	}
	return p.Port
}

// localURL is where the local bring-up lands; connect points bp here.
func (p SetupPlan) localURL() string {
	return "http://localhost:" + strconv.Itoa(p.localPortOrDefault())
}

// localDBName is the dev database the native bring-up resets.
func (p SetupPlan) localDBName() string {
	if strings.TrimSpace(p.DBName) == "" {
		return defaultLocalDBName
	}
	return strings.TrimSpace(p.DBName)
}

// validateLocal checks the local-only flags.
func validateLocal(p SetupPlan) error {
	if p.Port < 0 || p.Port > 65535 {
		return fmt.Errorf("setup local: --port %d must be between 1 and 65535", p.Port)
	}
	if name := strings.TrimSpace(p.DBName); name != "" {
		if !dbNamePattern.MatchString(name) {
			return fmt.Errorf("setup local: --db-name %q must be lower-case letters, digits and _ (start with a letter or _, at most 63)", name)
		}
		if p.Docker {
			return fmt.Errorf("setup local: --db-name is for the native path; the docker stack keeps its own database in a volume")
		}
	}
	return nil
}

// localEnv is the env every native mix step and the background server get:
// the database name (when not the default) and the port (when not the
// default). Unset means byte-identical to a plain `mix phx.server`.
func (p SetupPlan) localEnv() []string {
	var env []string
	if strings.TrimSpace(p.DBName) != "" {
		env = append(env, "BARKPARK_DEV_DATABASE="+p.localDBName())
	}
	if p.Port != 0 {
		env = append(env, "PORT="+strconv.Itoa(p.Port))
	}
	return env
}

// localDBExists reports whether the named database exists on the local
// Postgres the dev config points at. A seam: tests replace it so no test ever
// connects to a real database.
var localDBExists = probeLocalDB

// probeLocalDB asks the local Postgres, through psql, whether a database with
// this name exists. It uses the same host, role and password api/config/dev.exs
// uses (localhost, postgres/postgres), and PGPORT when the caller set it. It
// only reads pg_database; it never creates or drops anything.
func probeLocalDB(ctx context.Context, name string) (bool, error) {
	if !dbNamePattern.MatchString(name) {
		return false, fmt.Errorf("database name %q is not a plain identifier", name)
	}
	if _, err := exec.LookPath("psql"); err != nil {
		return false, errors.New("psql is not on PATH")
	}
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, "psql", "-X", "-q", "-t", "-A",
		"-h", "localhost", "-U", "postgres", "-d", "postgres",
		"-c", "SELECT 1 FROM pg_database WHERE datname = '"+name+"'")
	cmd.Env = append(os.Environ(), "PGCONNECT_TIMEOUT=5")
	if os.Getenv("PGPASSWORD") == "" {
		cmd.Env = append(cmd.Env, "PGPASSWORD=postgres")
	}
	out, err := cmd.Output()
	if err != nil {
		return false, fmt.Errorf("psql could not list databases: %v", err)
	}
	return strings.TrimSpace(string(out)) == "1", nil
}

// confirmLocalDrop is the gate in front of the reset step. The reset drops the
// dev database, so when that database already exists bp asks first (default
// no). Off a terminal it refuses unless --drop-existing was given. It never
// touches any other database: the reset step only ever sees the one name.
func confirmLocalDrop(ctx context.Context, plan SetupPlan, opts Options, w io.Writer) error {
	name := plan.localDBName()
	exists, perr := localDBExists(ctx, name)
	if perr == nil && !exists {
		return nil
	}
	what := fmt.Sprintf("database %q already exists", name)
	if perr != nil {
		what = fmt.Sprintf("bp could not check whether database %q exists (%v)", name, perr)
	}
	if plan.DropExisting {
		if !opts.json() {
			fmt.Fprintf(w, "  %s; --drop-existing given, so setup resets it\n", what)
		}
		return nil
	}
	keep := fmt.Sprintf("bp setup --target local --db-name %s_2 --yes", name)
	if opts.Stdin != nil && !opts.json() {
		fmt.Fprintf(w, "\n  %s.\n", what)
		fmt.Fprintf(w, "  setup drops and recreates it, which deletes everything in it. No other database is touched.\n")
		if askYes(opts.Stdin, w, fmt.Sprintf("Drop %s and start over?", name)) {
			return nil
		}
		return fmt.Errorf("setup local: kept database %q, nothing was run\n  %-17s %s", name, "use a new one:", keep)
	}
	return fmt.Errorf("setup local: %s, and setup would drop it, nothing was run\n  %-17s %s\n  %-17s bp setup --target local --drop-existing --yes",
		what, "use a new one:", keep, "or reset it:")
}

// askYes prints "<question> [y/N] " and reads one line. Only y or yes is a yes.
func askYes(in io.Reader, w io.Writer, question string) bool {
	fmt.Fprintf(w, "  %s [y/N] ", question)
	line, _ := bufio.NewReader(in).ReadString('\n')
	switch strings.ToLower(strings.TrimSpace(line)) {
	case "y", "yes":
		return true
	}
	return false
}

// dockerDBVolume reports the database volume of the compose stack at root,
// when it exists. A seam: tests replace it so no test ever calls docker.
var dockerDBVolume = probeDockerDBVolume

// probeDockerDBVolume asks docker for the stack's `pgdata` volume by the
// labels compose puts on it, under the project name compose resolves for root
// (directory name, or COMPOSE_PROJECT_NAME). It only lists; it never removes.
func probeDockerDBVolume(ctx context.Context, root string) (string, bool, error) {
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	out, err := runCaptureDir(ctx, root, "docker", "compose", "config", "--format", "json")
	if err != nil {
		return "", false, fmt.Errorf("docker compose config failed: %v", err)
	}
	var cfg struct {
		Name string `json:"name"`
	}
	brace := strings.Index(out, "{")
	if brace < 0 {
		return "", false, errors.New("docker compose config printed no JSON")
	}
	if err := json.NewDecoder(strings.NewReader(out[brace:])).Decode(&cfg); err != nil || cfg.Name == "" {
		return "", false, errors.New("docker compose config did not name the project")
	}
	list, err := runCaptureDir(ctx, root, "docker", "volume", "ls", "-q",
		"--filter", "label=com.docker.compose.project="+cfg.Name,
		"--filter", "label=com.docker.compose.volume=pgdata")
	if err != nil {
		return "", false, fmt.Errorf("docker volume ls failed: %v", err)
	}
	name := strings.TrimSpace(list)
	if name == "" {
		return cfg.Name + "_pgdata", false, nil
	}
	return strings.Fields(name)[0], true, nil
}

// confirmDockerDrop is the docker path's gate, with the same rule as the
// native one: when the stack's database volume already exists, the run would
// delete it (docker compose down -v), so bp asks first (default no) on a
// terminal and refuses off one unless --drop-existing. It reports whether the
// reset step should run. Nothing outside this one compose stack is touched.
func confirmDockerDrop(ctx context.Context, plan SetupPlan, lc localContext, opts Options, w io.Writer) (bool, error) {
	if lc.clone && lc.cloneNew {
		return false, nil // no checkout yet, so no stack and no volume
	}
	vol, exists, perr := dockerDBVolume(ctx, lc.root)
	if perr == nil && !exists {
		return false, nil
	}
	what := fmt.Sprintf("the docker stack's database volume %q already exists", vol)
	if perr != nil {
		what = fmt.Sprintf("bp could not check whether the docker stack's database volume exists (%v)", perr)
	}
	if plan.DropExisting {
		if !opts.json() {
			fmt.Fprintf(w, "  %s; --drop-existing given, so setup removes it\n", what)
		}
		return true, nil
	}
	keep := fmt.Sprintf("bp setup --target connect --server %s (after: docker compose up -d)", plan.localURL())
	if opts.Stdin != nil && !opts.json() {
		fmt.Fprintf(w, "\n  %s.\n", what)
		fmt.Fprintf(w, "  setup removes it with docker compose down -v, which deletes the stack's database and uploads.\n")
		if askYes(opts.Stdin, w, "Delete it and start over?") {
			return true, nil
		}
		return false, fmt.Errorf("setup local: kept the docker stack's data, nothing was run\n  %-17s %s", "use it as it is:", keep)
	}
	return false, fmt.Errorf("setup local: %s, and setup would delete it, nothing was run\n  %-17s %s\n  %-17s bp setup --target local --docker --drop-existing --yes",
		what, "use it as it is:", keep, "or reset it:")
}

// ensureComposeEnv writes <root>/.env with generated secrets for every value
// docker-compose.yml requires, mode 600, unless a .env already exists: new
// keys would lock the stack out of data the old ones encrypted. It never
// prints a secret. A new .env also gets the plan's first-install plugin line
// (firstInstallPlugins: BARKPARK_PLUGINS=bulldocs,media,tasks on a clean
// install); an existing one keeps its plugins, so an upgrade changes nothing.
func ensureComposeEnv(w writerLike, root string, plan SetupPlan) error {
	path := filepath.Join(root, ".env")
	if _, err := os.Stat(path); err == nil {
		fmt.Fprintf(asWriter(w), ">> kept the existing %s\n", path)
		return nil
	}
	secret := func(n int) (string, error) {
		b := make([]byte, n)
		if _, err := rand.Read(b); err != nil {
			return "", err
		}
		return base64.StdEncoding.EncodeToString(b), nil
	}
	var b strings.Builder
	b.WriteString("# Written by bp setup --target local --docker. Keep it: the keys encrypt data in the database volume.\n")
	for _, kv := range []struct {
		name string
		n    int
	}{
		{"SECRET_KEY_BASE", 64},
		{"BARKPARK_CLOAK_KEY", 32},
		{"BARKPARK_KEK", 32},
		{"PREVIEW_JWT_SECRET", 32},
		{"BARKPARK_RELEASE_CAPTURE_HMAC_SECRET", 32},
	} {
		v, err := secret(kv.n)
		if err != nil {
			return fmt.Errorf("generate %s: %w", kv.name, err)
		}
		fmt.Fprintf(&b, "%s=%s\n", kv.name, v)
	}
	b.WriteString("PHX_HOST=localhost\nPHX_SCHEME=http\n")
	if plugins, set := plan.firstInstallPlugins(); set {
		b.WriteString("# The plugins this box runs. List more to turn other add-ons on.\n")
		fmt.Fprintf(&b, "BARKPARK_PLUGINS=%s\n", plugins)
	}
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		return fmt.Errorf("write %s: %w", path, err)
	}
	if _, err := f.WriteString(b.String()); err != nil {
		f.Close()
		return fmt.Errorf("write %s: %w", path, err)
	}
	if err := f.Close(); err != nil {
		return fmt.Errorf("write %s: %w", path, err)
	}
	fmt.Fprintf(asWriter(w), ">> wrote %s (mode 600) with generated secrets\n", path)
	return nil
}
