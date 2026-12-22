package firstpublish

import (
	"os"
	"os/exec"
	"strings"
	"testing"
)

// The old script is a name for `bp vercel quick-setup` and nothing more. echo
// stands in for bp, so the test sees the arguments it gets.
func TestTheVercelScriptOnlyCallsBP(t *testing.T) {
	run := func(bp string, args ...string) string {
		cmd := exec.Command("bash", append([]string{"../../scripts/bp-vercel-quick-setup.sh"}, args...)...)
		cmd.Env = append(os.Environ(), "BP="+bp, "BARKPARK_ADMIN_TOKEN=")
		out, err := cmd.Output()
		if err != nil {
			t.Fatalf("%v: %v", args, err)
		}
		return strings.TrimSpace(string(out))
	}
	got := run("echo", "--site", "acme", "--admin-token", "s3cret", "--token-ssh", "root@box", "--seed", "my seed.json", "--no-deploy")
	if want := "-s barkpark vercel quick-setup --site acme --seed my seed.json --no-deploy"; got != want {
		t.Errorf("bp got %q, want %q", got, want)
	}
	if got, want := run("echo", "--server", "home"), "-s home vercel quick-setup"; got != want {
		t.Errorf("bp got %q, want %q", got, want)
	}
}
