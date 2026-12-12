package setup

import (
	"bytes"
	"context"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

// The docker path's reset is `docker compose down -v`, which deletes the
// stack's database volume. These tests hold it to the native rule: ask first
// (default no) on a terminal, refuse off one unless --drop-existing. All fakes
// (newFakeLocalBox): no test calls docker.

func ranDown(ran []localStep) bool {
	for _, s := range ran {
		if strings.Join(s.Argv, " ") == "docker compose down -v --remove-orphans" {
			return true
		}
	}
	return false
}

func dockerPlan(t *testing.T) SetupPlan {
	return SetupPlan{Target: TargetLocal, Docker: true, Port: closedPort(t)}
}

// TestDockerExistingVolumeRefusedOffTerminal: an earlier stack's volume
// exists and the run is not on a terminal. Even with --yes, nothing runs and
// the volume keeps its data.
func TestDockerExistingVolumeRefusedOffTerminal(t *testing.T) {
	box := newFakeLocalBox(t)
	box.volume = "someone's content"
	err := Execute(dockerPlan(t), Options{Confirm: true, Out: io.Discard})
	if err == nil {
		t.Fatal("setup --docker must refuse to delete an existing volume off a terminal")
	}
	for _, want := range []string{`volume "barkpark_pgdata" already exists`, "nothing was run", "--drop-existing", "--target connect"} {
		if !strings.Contains(err.Error(), want) {
			t.Fatalf("error missing %q:\n%s", want, err)
		}
	}
	if len(box.ran) != 0 || box.volume != "someone's content" {
		t.Fatalf("ran %d steps, volume %q; want 0 and untouched", len(box.ran), box.volume)
	}
}

// TestDockerExistingVolumeAsksDefaultNo: on a terminal bp asks, and Enter or
// n keeps the data and runs nothing.
func TestDockerExistingVolumeAsksDefaultNo(t *testing.T) {
	for _, answer := range []string{"\n", "n\n", ""} {
		t.Run(strconv.Quote(answer), func(t *testing.T) {
			box := newFakeLocalBox(t)
			box.volume = "someone's content"
			var out bytes.Buffer
			err := Execute(dockerPlan(t), Options{Confirm: true, Out: &out, Stdin: strings.NewReader(answer)})
			if !strings.Contains(out.String(), "Delete it and start over? [y/N]") {
				t.Fatalf("bp did not ask; output:\n%s", out.String())
			}
			if err == nil || !strings.Contains(err.Error(), "kept the docker stack's data") {
				t.Fatalf("want a kept-data refusal, got %v", err)
			}
			if len(box.ran) != 0 || box.volume != "someone's content" {
				t.Fatalf("ran %d steps, volume %q", len(box.ran), box.volume)
			}
		})
	}
}

// TestDockerExistingVolumeYesResets: y runs `down -v` before `up`, so the
// stack boots on a fresh volume and the seed installs the new token.
func TestDockerExistingVolumeYesResets(t *testing.T) {
	box := newFakeLocalBox(t)
	box.volume = "someone's content"
	var out bytes.Buffer
	if err := Execute(dockerPlan(t), Options{Confirm: true, Out: &out, Stdin: strings.NewReader("y\n")}); err != nil {
		t.Fatalf("setup after y: %v\n%s", err, out.String())
	}
	if !ranDown(box.ran) || box.volume != "fresh seed" {
		t.Fatalf("want down -v then a fresh volume, got ran-down=%v volume=%q", ranDown(box.ran), box.volume)
	}
	if strings.Join(box.ran[0].Argv, " ") != "docker compose down -v --remove-orphans" {
		t.Fatalf("the reset must be the first step, got %q", box.ran[0].Title)
	}
}

// TestDockerDropExistingFlag: --drop-existing is the explicit yes off a terminal.
func TestDockerDropExistingFlag(t *testing.T) {
	box := newFakeLocalBox(t)
	box.volume = "someone's content"
	plan := dockerPlan(t)
	plan.DropExisting = true
	var out bytes.Buffer
	if err := Execute(plan, Options{Confirm: true, Out: &out}); err != nil {
		t.Fatalf("setup --docker --drop-existing: %v", err)
	}
	if !ranDown(box.ran) || !strings.Contains(out.String(), "--drop-existing given") {
		t.Fatalf("want the reset to run and be announced:\n%s", out.String())
	}
}

// TestDockerFreshNoQuestionNoReset: no volume yet, so no question and no
// `down -v`; the seed profile and token reach `docker compose up` through its
// environment, never its argv; the token is the last line.
func TestDockerFreshNoQuestionNoReset(t *testing.T) {
	box := newFakeLocalBox(t)
	var out bytes.Buffer
	if err := Execute(dockerPlan(t), Options{Confirm: true, Out: &out}); err != nil {
		t.Fatalf("setup --docker: %v\n%s", err, out.String())
	}
	if strings.Contains(out.String(), "[y/N]") || ranDown(box.ran) {
		t.Fatalf("a fresh stack needs no question and no reset:\n%s", out.String())
	}
	var up *localStep
	for i := range box.ran {
		if strings.HasPrefix(strings.Join(box.ran[i].Argv, " "), "docker compose up -d --build") {
			up = &box.ran[i]
		}
	}
	if up == nil {
		t.Fatal("no docker compose up -d --build step ran")
	}
	token := envValue(up.Env, "BARKPARK_SEED_ADMIN_TOKEN")
	if token == "" || envValue(up.Env, "BARKPARK_SEED_PROFILE") != ProfileClean {
		t.Fatalf("up env %v lacks the seed profile or token", up.Env)
	}
	if strings.Contains(strings.Join(up.Argv, " "), token) {
		t.Fatal("the admin token rides docker's argv")
	}
	lines := strings.Split(strings.TrimRight(out.String(), "\n"), "\n")
	if lines[len(lines)-1] != token {
		t.Fatalf("last line %q is not the admin token", lines[len(lines)-1])
	}
	for _, s := range box.ran {
		if len(s.Argv) > 0 && s.Argv[0] == "mix" {
			t.Fatalf("the docker path ran mix (%v); the image has no mix", s.Argv)
		}
	}
}

// TestDockerProbeFailureIsNotAYes: when bp cannot tell whether the volume
// exists, it does not assume it is safe to delete.
func TestDockerProbeFailureIsNotAYes(t *testing.T) {
	box := newFakeLocalBox(t)
	dockerDBVolume = func(context.Context, string) (string, bool, error) {
		return "", false, errors.New("docker compose config failed")
	}
	err := Execute(dockerPlan(t), Options{Confirm: true, Out: io.Discard})
	if err == nil || !strings.Contains(err.Error(), "could not check") || len(box.ran) != 0 {
		t.Fatalf("want a refusal with nothing run, got err=%v ran=%d", err, len(box.ran))
	}
}

// TestEnsureComposeEnv: writes every secret compose requires at mode 600, and
// keeps an existing .env byte for byte.
func TestEnsureComposeEnv(t *testing.T) {
	dir := t.TempDir()
	var out bytes.Buffer
	if err := ensureComposeEnv(&out, dir, SetupPlan{Target: TargetLocal, Docker: true}); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(dir, ".env")
	st, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if st.Mode().Perm() != 0o600 {
		t.Fatalf(".env mode %o, want 600", st.Mode().Perm())
	}
	body, _ := os.ReadFile(path)
	for _, key := range []string{"SECRET_KEY_BASE=", "BARKPARK_CLOAK_KEY=", "BARKPARK_KEK=", "PREVIEW_JWT_SECRET=", "BARKPARK_RELEASE_CAPTURE_HMAC_SECRET=", "PHX_HOST=localhost"} {
		if !strings.Contains(string(body), "\n"+key) {
			t.Fatalf(".env lacks %s", key)
		}
	}
	for _, line := range strings.Split(string(body), "\n") {
		if k, v, ok := strings.Cut(line, "="); ok && strings.Contains(out.String(), v) && k != "PHX_HOST" && k != "PHX_SCHEME" {
			t.Fatalf("the output printed the value of %s", k)
		}
	}
	if err := os.WriteFile(path, []byte("MINE=1\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := ensureComposeEnv(io.Discard, dir, SetupPlan{Target: TargetLocal, Docker: true}); err != nil {
		t.Fatal(err)
	}
	if got, _ := os.ReadFile(path); string(got) != "MINE=1\n" {
		t.Fatalf("an existing .env was changed: %q", got)
	}
}

// TestComposeEnvFirstInstallPlugins (plan v2 step 2.5): a clean FIRST install
// writes BARKPARK_PLUGINS=bulldocs,media,tasks to its new .env; an existing
// .env is untouched; the demo profile writes no plugin line, so every plugin
// stays on; an explicit --plugins choice is what gets written.
func TestComposeEnvFirstInstallPlugins(t *testing.T) {
	pluginLines := func(body string) []string {
		var out []string
		for _, line := range strings.Split(body, "\n") {
			if strings.HasPrefix(line, "BARKPARK_PLUGINS=") {
				out = append(out, line)
			}
		}
		return out
	}
	cases := []struct {
		name string
		plan SetupPlan
		want []string
	}{
		{"clean by default", SetupPlan{Target: TargetLocal, Docker: true}, []string{"BARKPARK_PLUGINS=bulldocs,media,tasks"}},
		{"clean by name", SetupPlan{Target: TargetLocal, Docker: true, Profile: ProfileClean}, []string{"BARKPARK_PLUGINS=" + CleanPlugins}},
		{"demo keeps every plugin", SetupPlan{Target: TargetLocal, Docker: true, Profile: ProfileDemo}, nil},
		{"explicit --plugins wins", SetupPlan{Target: TargetLocal, Docker: true, Plugins: []string{"bulldocs", "frt"}}, []string{"BARKPARK_PLUGINS=bulldocs,frt"}},
		{"explicit kill switch", SetupPlan{Target: TargetLocal, Docker: true, Plugins: []string{}}, []string{"BARKPARK_PLUGINS="}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			if err := ensureComposeEnv(io.Discard, dir, tc.plan); err != nil {
				t.Fatal(err)
			}
			body, err := os.ReadFile(filepath.Join(dir, ".env"))
			if err != nil {
				t.Fatal(err)
			}
			if got := pluginLines(string(body)); strings.Join(got, "|") != strings.Join(tc.want, "|") {
				t.Fatalf("plugin lines %q, want %q", got, tc.want)
			}
		})
	}

	t.Run("an existing .env keeps its plugins", func(t *testing.T) {
		for _, existing := range []string{
			"SECRET_KEY_BASE=old\n",                            // an upgrader with no line: still every plugin
			"SECRET_KEY_BASE=old\nBARKPARK_PLUGINS=frt,quiz\n", // an upgrader with a list
		} {
			dir := t.TempDir()
			path := filepath.Join(dir, ".env")
			if err := os.WriteFile(path, []byte(existing), 0o600); err != nil {
				t.Fatal(err)
			}
			var out bytes.Buffer
			if err := ensureComposeEnv(&out, dir, SetupPlan{Target: TargetLocal, Docker: true}); err != nil {
				t.Fatal(err)
			}
			if got, _ := os.ReadFile(path); string(got) != existing {
				t.Fatalf("an existing .env was changed: %q, want %q", got, existing)
			}
			if !strings.Contains(out.String(), "kept the existing") {
				t.Fatalf("want a kept line, got %q", out.String())
			}
		}
	})
}

// TestDemoProfileLastLineIsTheDevToken: the demo seed installs the fixed
// barkpark-dev-token (docs/setup/SETUP.md). bp connects with it and prints it
// last, after a line that says plainly it is the shared demo token.
func TestDemoProfileLastLineIsTheDevToken(t *testing.T) {
	for _, docker := range []bool{false, true} {
		t.Run("docker="+strconv.FormatBool(docker), func(t *testing.T) {
			box := newFakeLocalBox(t)
			plan := SetupPlan{Target: TargetLocal, Profile: ProfileDemo, Docker: docker, Port: closedPort(t)}
			if !docker {
				plan.DBName = "bp_demo_test"
			}
			var out bytes.Buffer
			if err := Execute(plan, Options{Confirm: true, Out: &out}); err != nil {
				t.Fatalf("setup --profile demo: %v\n%s", err, out.String())
			}
			lines := strings.Split(strings.TrimRight(out.String(), "\n"), "\n")
			if last := lines[len(lines)-1]; last != demoDevToken {
				t.Fatalf("last line %q, want %s", last, demoDevToken)
			}
			if !strings.Contains(out.String(), "the same on every demo install") {
				t.Fatalf("the output must say the demo token is shared:\n%s", out.String())
			}
			if box.connToken != demoDevToken {
				t.Fatalf("connect got token %q, want the demo token", box.connToken)
			}
			for _, s := range box.ran {
				if envValue(s.Env, "BARKPARK_SEED_ADMIN_TOKEN") != "" {
					t.Fatal("the demo profile must not mint a seed admin token")
				}
			}
		})
	}
}
