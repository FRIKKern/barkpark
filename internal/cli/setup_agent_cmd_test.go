package cli

import (
	"bytes"
	"strings"
	"testing"
)

func runSetupAgentHuman(t *testing.T, g globals, tail []string) (string, string, int) {
	t.Helper()
	var so, se bytes.Buffer
	w := newWriter(&so, &se)
	code := runSetup(w, g, tail)
	return so.String(), se.String(), code
}

// `bp setup agent print` routes past setup's own flag parser and prints a plist
// carrying the flags it was given.
func TestSetupAgentPrintCarriesFlags(t *testing.T) {
	out, errOut, code := runSetupAgentHuman(t, globals{}, []string{
		"agent", "print", "--api-dir", "/srv/barkpark/api", "--log-file=/var/tmp/bp/server.log",
		"--max-mb", "7", "--keep", "2", "--label", "dev.example.server",
	})
	if code != exitOK {
		t.Fatalf("exit %d, stderr %q", code, errOut)
	}
	for _, want := range []string{
		"<string>dev.example.server</string>",
		"<string>/srv/barkpark/api</string>",
		"<string>/var/tmp/bp/server.log</string>",
		"<string>7</string>",
		"<string>/var/tmp/bp/barkpark-server.launchd.log</string>",
	} {
		if !strings.Contains(out, want) {
			t.Errorf("plist lacks %s:\n%s", want, out)
		}
	}
}

func TestSetupAgentRefusesBadInput(t *testing.T) {
	cases := [][]string{
		{"agent", "print", "--max-mb", "zero"},
		{"agent", "print", "--keep"},
		{"agent", "print", "--bogus", "1"},
		{"agent", "print", "--max-mb", "0"},
		{"agent", "print", "--label", "a/b"},
		{"agent", "frobnicate"},
		{"agent"},
	}
	for _, tail := range cases {
		if _, _, code := runSetupAgentHuman(t, globals{}, tail); code != exitUsage {
			t.Errorf("%v: exit %d, want %d", tail, code, exitUsage)
		}
	}
}

func TestSetupAgentHelp(t *testing.T) {
	out, _, code := runSetupAgentHuman(t, globals{}, []string{"agent", "--help"})
	if code != exitOK || !strings.Contains(out, "bp setup agent install") || !strings.Contains(out, "max-mb × (keep+1)") {
		t.Fatalf("exit %d, help:\n%s", code, out)
	}
}

// --dry-run prints the plist and touches nothing.
func TestSetupAgentInstallDryRun(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	out, errOut, code := runSetupAgentHuman(t, globals{dryRun: true}, []string{"agent", "install", "--api-dir", "/srv/barkpark/api"})
	if code != exitOK {
		t.Fatalf("exit %d, stderr %q", code, errOut)
	}
	if !strings.Contains(out, "would write") || !strings.Contains(out, "<plist version=\"1.0\">") {
		t.Fatalf("dry run output:\n%s", out)
	}
}

// --env (both spellings, repeatable) reaches the plist; print hides a
// secret-looking value and refuses a malformed one.
func TestSetupAgentPrintEnv(t *testing.T) {
	out, errOut, code := runSetupAgentHuman(t, globals{}, []string{
		"agent", "print", "--api-dir", "/srv/barkpark/api",
		"--env", "PGPORT=55486", "--env=PGPASSWORD=hunter2",
	})
	if code != exitOK {
		t.Fatalf("exit %d, stderr %q", code, errOut)
	}
	if !strings.Contains(out, "<key>PGPORT</key>") || !strings.Contains(out, "<string>55486</string>") {
		t.Fatalf("PGPORT missing:\n%s", out)
	}
	if strings.Contains(out, "hunter2") || !strings.Contains(out, "<key>PGPASSWORD</key>") {
		t.Fatalf("password shown or key missing:\n%s", out)
	}
	if _, _, code := runSetupAgentHuman(t, globals{}, []string{"agent", "print", "--env", "NOEQUALS"}); code != exitUsage {
		t.Fatalf("malformed --env: exit %d, want %d", code, exitUsage)
	}
}
