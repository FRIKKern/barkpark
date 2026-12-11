package setup

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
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
	if p.DropExisting && p.Docker {
		return fmt.Errorf("setup local: --drop-existing is for the native path; the docker stack keeps its own database in a volume")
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
		fmt.Fprintf(w, "  Drop %s and start over? [y/N] ", name)
		line, _ := bufio.NewReader(opts.Stdin).ReadString('\n')
		switch strings.ToLower(strings.TrimSpace(line)) {
		case "y", "yes":
			return nil
		}
		return fmt.Errorf("setup local: kept database %q, nothing was run\n  %-17s %s", name, "use a new one:", keep)
	}
	return fmt.Errorf("setup local: %s, and setup would drop it, nothing was run\n  %-17s %s\n  %-17s bp setup --target local --drop-existing --yes",
		what, "use a new one:", keep, "or reset it:")
}
