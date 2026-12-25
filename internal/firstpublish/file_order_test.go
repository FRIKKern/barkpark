package firstpublish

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

// The fleet helper that files a work order must end with an order that is live,
// or say so: an order left as a draft reaches nobody.
func TestFileOrderIsLiveOrFailsAloud(t *testing.T) {
	t.Run("publish review", func(t *testing.T) { fileOrders(t, true) })
	t.Run("older server", func(t *testing.T) { fileOrders(t, false) })
}

func fileOrders(t *testing.T, review bool) {
	for _, tool := range []string{"bash", "python3", "curl"} {
		if _, err := exec.LookPath(tool); err != nil {
			t.Fatalf("this test needs %s: %v", tool, err)
		}
	}
	s := publishtest.New()
	s.Review = review
	loseThePublish := false
	var mu sync.Mutex // s and loseThePublish: the requests come from another program
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		defer mu.Unlock()
		s.ServeHTTP(w, r)
		if loseThePublish {
			delete(s.Live, "task/order-2")
		}
	}))
	defer srv.Close()
	index := filepath.Join(t.TempDir(), "index")
	file := func(id string) (string, error) { // called with mu held
		mu.Unlock()
		defer mu.Lock()
		cmd := exec.Command("bash", "../../.claude/skills/fleet-orchestrator/helpers/file-order.sh",
			id, "A title", "worker-1", "Do the thing.", "The thing is done")
		cmd.Env = append(os.Environ(), "BP_FLEET_SERVER="+srv.URL, "BP_FLEET_DATASET=production",
			"BP_FLEET_TOKEN=test", "FLEET_ORDER_INDEX="+index)
		out, err := cmd.CombinedOutput()
		return string(out), err
	}

	mu.Lock()
	defer mu.Unlock()
	out, err := file("order-1")
	if err != nil || !strings.Contains(out, "FILED order-1") || s.Live["task/order-1"] == nil || len(s.Drafts) != 0 {
		t.Fatalf("a new order: %v, live=%d drafts=%d\n%s", err, len(s.Live), len(s.Drafts), out)
	}
	s.Live["task/order-1"]["title"] = "In progress"
	if out, err = file("order-1"); err == nil || !strings.Contains(out, "nothing was filed") {
		t.Errorf("the same id again: %v\n%s", err, out)
	}
	if s.Live["task/order-1"]["title"] != "In progress" {
		t.Error("the order somebody is working on was written over")
	}
	loseThePublish = true
	if out, err = file("order-2"); err == nil || !strings.Contains(out, "PUBLISH_FAILED") {
		t.Errorf("an order that is not live passed: %v\n%s", err, out)
	}
	if raw, _ := os.ReadFile(index); strings.TrimSpace(string(raw)) != "order-1" {
		t.Errorf("the index holds %q, want only the filed order", raw)
	}
}

// A look-alike refusal is retried once, naming every order the server compared
// this one with.
func TestFileOrderNamesEveryLookAlike(t *testing.T) {
	s := publishtest.New()
	posts, retry := 0, ""
	var mu sync.Mutex // s, posts and retry
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		defer mu.Unlock()
		if r.Method == http.MethodPost {
			posts++
			if posts == 1 {
				w.WriteHeader(http.StatusConflict)
				_, _ = io.WriteString(w, `{"error":{"code":"duplicate_task","message":"looks like an existing one","details":{"advise":[{"id":"b-2"}],"similar":[{"id":"a-1"}]}}}`)
				return
			}
			raw, _ := io.ReadAll(r.Body)
			retry = string(raw)
			r.Body = io.NopCloser(strings.NewReader(retry))
		}
		s.ServeHTTP(w, r)
	}))
	defer srv.Close()
	cmd := exec.Command("bash", "../../.claude/skills/fleet-orchestrator/helpers/file-order.sh",
		"order-9", "A title", "worker-1", "Do the thing.", "The thing is done")
	cmd.Env = append(os.Environ(), "BP_FLEET_SERVER="+srv.URL, "BP_FLEET_DATASET=production",
		"BP_FLEET_TOKEN=test", "FLEET_ORDER_INDEX="+filepath.Join(t.TempDir(), "index"))
	out, err := cmd.CombinedOutput()
	mu.Lock()
	defer mu.Unlock()
	if err != nil || posts != 2 || s.Live["task/order-9"] == nil {
		t.Fatalf("%v, %d posts\n%s", err, posts, out)
	}
	if !strings.Contains(retry, `"distinct_from": ["a-1", "b-2"]`) {
		t.Errorf("the retry does not name both: %s", retry)
	}
}
