package cli

import (
	"bytes"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/FRIKKern/barkpark/internal/firstpublish/publishtest"
	"github.com/FRIKKern/barkpark/internal/manifest"
)

// storeServer is a dataset under the publish review rule, with a post schema.
func storeServer(t *testing.T) (*publishtest.Store, string) {
	t.Helper()
	s := publishtest.New()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.Contains(r.URL.Path, "/v1/schemas") {
			_, _ = io.WriteString(w, `{"schemas":[{"name":"post","fields":[{"name":"title","type":"string"},{"name":"n","type":"number"}]}]}`)
			return
		}
		s.ServeHTTP(w, r)
	}))
	t.Cleanup(srv.Close)
	return s, srv.URL
}

func seedPost(url string, args ...string) (string, int) {
	var so, se bytes.Buffer
	w := newWriter(&so, &se)
	w.output = "table"
	code := runSeed(w, globals{}, manifest.Context{Server: url, Dataset: "production"}, append([]string{"post"}, args...))
	return so.String() + se.String(), code
}

func TestSeedPublishUnderTheReviewRule(t *testing.T) {
	s, url := storeServer(t)
	out, code := seedPost(url, "--count", "2", "--publish")
	if code != exitOK || len(s.Live) != 2 || !strings.Contains(out, "seeded 2 post published doc(s)") {
		t.Fatalf("exit=%d live=%d\n%s", code, len(s.Live), out)
	}
	out, code = seedPost(url, "--count", "2", "--publish")
	if code != exitOK || len(s.Writes) != 2 || !strings.Contains(out, "seed-post-1 is already published with the same content") {
		t.Fatalf("second run: exit=%d writes=%v\n%s", code, s.Writes, out)
	}
}

// A draft from an earlier `bp seed` is somebody's to read and publish: the
// command says so and does not claim it is live.
func TestSeedPublishNamesADraftThatIsAlreadyThere(t *testing.T) {
	s, url := storeServer(t)
	if out, code := seedPost(url, "--count", "1"); code != exitOK {
		t.Fatalf("seed: exit=%d\n%s", code, out)
	}
	out, code := seedPost(url, "--count", "2", "--publish")
	if code == exitOK || len(s.Live) != 1 || s.Live["post/seed-post-2"] == nil {
		t.Fatalf("exit=%d live=%v\n%s", code, s.Live, out)
	}
	for _, want := range []string{"not all published", "bp doc publish post seed-post-1"} {
		if !strings.Contains(out, want) {
			t.Errorf("output lacks %q:\n%s", want, out)
		}
	}
}

func TestVercelSeedPublishUnderTheReviewRule(t *testing.T) {
	s, url := storeServer(t)
	s.Live["post/p2"] = map[string]any{"title": "Edited by Kari"}
	file := filepath.Join(t.TempDir(), "seed.json")
	seed := `{"mutations":[{"createOrReplace":{"_id":"p1","_type":"post","title":"One"}},{"createOrReplace":{"_id":"p2","title":"Two"}}]}`
	if err := os.WriteFile(file, []byte(seed), 0o600); err != nil {
		t.Fatal(err)
	}
	var so, se bytes.Buffer
	if err := vercelSeed(newWriter(&so, &se), url, "production", "tok", file, "post"); err != nil {
		t.Fatal(err)
	}
	out := so.String() + se.String()
	if s.Live["post/p1"] == nil || s.Live["post/p2"]["title"] != "Edited by Kari" {
		t.Errorf("live = %v", s.Live)
	}
	for _, want := range []string{"p2 is already published with other content", "published 1 of 2"} {
		if !strings.Contains(out, want) {
			t.Errorf("output lacks %q:\n%s", want, out)
		}
	}
}
