package cli

import (
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"testing"

	"github.com/FRIKKern/barkpark/internal/firstpublish/publishtest"
)

// Run with BP_TEST_AS_BP=1, this test binary is bp. It lets a script be tested
// with the real order in which bp picks its server and token.
func init() {
	if os.Getenv("BP_TEST_AS_BP") == "1" {
		os.Exit(Execute(os.Args[1:]))
	}
}

// A token given to scripts/bp-vercel-quick-setup.sh is the one that is used,
// also when the server is saved with a token of its own.
func TestTheVercelScriptUsesTheTokenItIsGiven(t *testing.T) {
	store := publishtest.New()
	var mu sync.Mutex // seen: the requests come from another program
	seen := map[string]int{}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// bp asks what kind of server this is without a token. With one, it is counted.
		if r.Header.Get("Authorization") == "" && serveDevelopmentMeta(w, r) {
			return
		}
		mu.Lock()
		seen[r.Header.Get("Authorization")]++
		mu.Unlock()
		if strings.Contains(r.URL.Path, "/v1/data/") {
			store.ServeHTTP(w, r)
			return
		}
		_, _ = io.WriteString(w, `{"workspace":{"id":"w1"},"token":"read-tok"}`)
	}))
	defer srv.Close()

	home := t.TempDir()
	dir := filepath.Join(home, ".config", "barkpark")
	if err := os.MkdirAll(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	config := `{"server":"` + srv.URL + `","token":"saved-tok","known_servers":[{"name":"home","server":"` + srv.URL + `","token":"saved-tok"}]}`
	if err := os.WriteFile(filepath.Join(dir, "config.json"), []byte(config), 0o600); err != nil {
		t.Fatal(err)
	}
	script, err := filepath.Abs("../../scripts/bp-vercel-quick-setup.sh")
	if err != nil {
		t.Fatal(err)
	}
	run := func(env []string, args ...string) (string, error) { // called with mu held
		clear(seen)
		mu.Unlock()
		defer mu.Lock()
		cmd := exec.Command("bash", append([]string{script, "--site", "acme", "--no-deploy"}, args...)...)
		cmd.Dir = home
		// No other address can be reached: every one of them goes to a closed port.
		cmd.Env = append([]string{"BP=" + os.Args[0], "BP_TEST_AS_BP=1", "HOME=" + home, "XDG_CONFIG_HOME=" + home + "/.config",
			"PATH=" + os.Getenv("PATH"), "HTTP_PROXY=http://127.0.0.1:1", "HTTPS_PROXY=http://127.0.0.1:1", "NO_PROXY=127.0.0.1"}, env...)
		out, err := cmd.CombinedOutput()
		return string(out), err
	}
	mu.Lock()
	defer mu.Unlock()
	for name, c := range map[string]struct {
		env, args []string
		want      string
	}{
		"nothing given":              {nil, []string{"--server", "home"}, "saved-tok"},
		"--admin-token, saved name":  {nil, []string{"--server", "HOME", "--admin-token", "given-tok"}, "given-tok"},
		"--admin-token, address":     {nil, []string{"--server", srv.URL, "--admin-token", "given-tok"}, "given-tok"},
		"environment, saved name":    {[]string{"BARKPARK_ADMIN_TOKEN=given-tok"}, []string{"--server", "home"}, "given-tok"},
		"another token in the shell": {[]string{"BARKPARK_API_TOKEN=shell-tok", "BARKPARK_ADMIN_TOKEN=given-tok"}, []string{"--server", "home"}, "given-tok"},
	} {
		out, err := run(c.env, c.args...)
		if err != nil {
			t.Errorf("%s: %v\n%s", name, err, out)
		}
		if len(seen) != 1 || seen["Bearer "+c.want] == 0 {
			t.Errorf("%s: the server saw %v, want only %s\n%s", name, seen, c.want, out)
		}
	}
	out, err := run(nil, "--server", "nowhere", "--admin-token", "given-tok")
	if err == nil || len(seen) != 0 || !strings.Contains(out, "no saved server is called nowhere") || strings.Contains(out, "given-tok") {
		t.Errorf("an unknown name: %v, requests %v\n%s", err, seen, out)
	}
}
