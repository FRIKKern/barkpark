package deploy

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// TestAzureBaseInstallGetsAnAsdfItCanUse runs the script's own
// install_asdf_beam in bash, in an empty home, against a fake git that lays out
// what asdf's repository holds: asdf.sh and bin/asdf up to v0.15, neither of
// them on the default branch or from v0.16 on. No network, nothing is built.
func TestAzureBaseInstallGetsAnAsdfItCanUse(t *testing.T) {
	bash, err := exec.LookPath("bash")
	if err != nil {
		t.Fatal("bash not on PATH")
	}
	src := repoFile(t, "deploy/azure-base-install.sh")
	start := strings.Index(src, "\ninstall_asdf_beam() {\n")
	if start < 0 {
		t.Fatal("install_asdf_beam not found in deploy/azure-base-install.sh")
	}
	body := src[start:]
	end := strings.Index(body, "\n}\n")
	if end < 0 {
		t.Fatal("the end of install_asdf_beam was not found")
	}
	body = body[:end+3]

	const fakes = `set -euo pipefail
log() { :; }
mix() { :; }
yes() { :; }
git() {
  local ref="" prev="" a
  for a in "$@"; do
    [ "$prev" != --branch ] || ref="$a"
    prev="$a"
  done
  mkdir -p "$prev"
  case "$ref" in
    v0.[0-9].*|v0.1[0-5].*)
      mkdir -p "$prev/bin"
      printf '#!/bin/sh\necho "$*" >> "$ASDF_CALLS"\n' > "$prev/bin/asdf"
      chmod +x "$prev/bin/asdf"
      : > "$prev/asdf.sh" ;;
  esac
}
`
	home := t.TempDir()
	calls := filepath.Join(home, "calls")
	cmd := exec.Command(bash, "-c", fakes+body+"install_asdf_beam\n")
	// A PATH without the developer's own asdf, which would hide a missing one.
	cmd.Env = []string{
		"PATH=/usr/bin:/bin", "HOME=" + home, "ASDF_DIR=" + home + "/.asdf", "ASDF_CALLS=" + calls,
		"ERLANG_VERSION=beam-pin", "ELIXIR_VERSION=lang-pin",
	}
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("install_asdf_beam failed: %v\n%s", err, out)
	}
	got, err := os.ReadFile(calls)
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{
		"install erlang beam-pin", "install elixir lang-pin",
		"global erlang beam-pin", "global elixir lang-pin",
	} {
		if !strings.Contains(string(got), want+"\n") {
			t.Errorf("asdf was never called with %q; calls:\n%s", want, got)
		}
	}
}
