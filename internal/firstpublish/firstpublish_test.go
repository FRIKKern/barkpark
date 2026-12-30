package firstpublish

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/FRIKKern/barkpark/internal/firstpublish/publishtest"
)

func target(t *testing.T, h http.Handler) Target {
	t.Helper()
	srv := httptest.NewServer(h)
	t.Cleanup(srv.Close)
	return Target{Base: srv.URL, Dataset: "production",
		Do: func(ctx context.Context, method, u string, body []byte) (int, []byte, error) {
			req, err := http.NewRequestWithContext(ctx, method, u, strings.NewReader(string(body)))
			if err != nil {
				return 0, nil, err
			}
			req.Header.Set("Content-Type", "application/json")
			resp, err := http.DefaultClient.Do(req)
			if err != nil {
				return 0, nil, err
			}
			defer resp.Body.Close()
			b, err := io.ReadAll(resp.Body)
			return resp.StatusCode, b, err
		}}
}

func post(title string) map[string]any {
	return map[string]any{"_id": "p1", "_type": "post", "title": title, "n": 1,
		"tags": []any{map[string]any{"name": "a"}}}
}

func TestPublishNewAndAgain(t *testing.T) {
	s := publishtest.New()
	tg := target(t, s)
	for i, want := range []Outcome{Published, Same} {
		if got, err := tg.Publish(context.Background(), post("Hi")); err != nil || got != want {
			t.Fatalf("run %d: %v, %v, want %v", i+1, got, err, want)
		}
	}
	if len(s.Writes) != 1 || strings.Join(s.Writes[0], "+") != "create+publish" {
		t.Fatalf("writes = %v, want one create+publish", s.Writes)
	}
}

// Holds with and without the rule: an older server would let us write over it.
func TestPublishNeverTouchesWhatIsThere(t *testing.T) {
	for _, review := range []bool{true, false} {
		s := publishtest.New()
		s.Review = review
		tg := target(t, s)
		s.Live["post/p1"] = map[string]any{"title": "Edited"}
		if got, err := tg.Publish(context.Background(), post("Hi")); err != nil || got != Kept {
			t.Errorf("review=%v live: %v, %v, want Kept", review, got, err)
		}
		s.Drafts["post/p1"] = map[string]any{"title": "Half done"}
		if got, err := tg.Publish(context.Background(), post("Hi")); err != nil || got != Kept {
			t.Errorf("review=%v live + draft: %v, %v, want Kept", review, got, err)
		}
		delete(s.Live, "post/p1")
		if got, err := tg.Publish(context.Background(), post("Hi")); err != nil || got != Draft {
			t.Errorf("review=%v draft: %v, %v, want Draft", review, got, err)
		}
		if len(s.Writes) != 0 {
			t.Errorf("review=%v: wrote %v", review, s.Writes)
		}
	}
}

func TestCheckWritesNothing(t *testing.T) {
	s := publishtest.New()
	tg := target(t, s)
	if known, err := tg.Check(context.Background(), post("Hi")); err != nil || !known {
		t.Errorf("today's server: known=%v err=%v", known, err)
	}
	s.DryRun = false // an older server ignores the flag and would write
	if known, err := tg.Check(context.Background(), post("Hi")); err != nil || known {
		t.Errorf("older server: known=%v err=%v", known, err)
	}
	if len(s.Writes) != 0 || len(s.Drafts)+len(s.Live) != 0 {
		t.Fatalf("the check wrote: %v", s.Writes)
	}
	s.Refuse = 403
	if _, err := tg.Check(context.Background(), post("Hi")); err == nil || !strings.Contains(err.Error(), "403") {
		t.Errorf("a refusal is not reported: %v", err)
	}
	s.Refuse, s.RefuseCode = 422, "workspace_scope_required"
	if _, err := tg.Check(context.Background(), post("Hi")); err == nil {
		t.Error("a sure refusal passed as \"cannot answer\"")
	}
	s.Refuse, s.RefuseCode = 400, "malformed" // a server that knows no empty batch
	if known, err := tg.Check(context.Background(), post("Hi")); err != nil || known {
		t.Errorf("malformed: known=%v err=%v", known, err)
	}
}

func TestPublishWaitsOutARateLimit(t *testing.T) {
	old := rateWait
	rateWait = time.Millisecond
	defer func() { rateWait = old }()
	s, limited := publishtest.New(), 2
	tg := target(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodPost && limited > 0 {
			limited--
			w.WriteHeader(http.StatusTooManyRequests)
			return
		}
		s.ServeHTTP(w, r)
	}))
	if got, err := tg.Publish(context.Background(), post("Hi")); err != nil || got != Published {
		t.Fatalf("%v, %v", got, err)
	}
}

func TestDocsRefusesWhatItCannotPublish(t *testing.T) {
	docs, err := Docs([]byte(`{"mutations":[{"createOrReplace":{"_id":"drafts.a"}},{"create":{"_id":"b","_type":"tag"}}]}`), "post")
	if err != nil || len(docs) != 2 || ID(docs[0]) != "a" || docs[0]["_type"] != "post" || docs[1]["_type"] != "tag" {
		t.Fatalf("docs = %v, %v", docs, err)
	}
	for _, bad := range []string{`{"patch":{"id":"a"}}`, `{"create":{"title":"x"}}`, `{"createOrReplace":{"_id":"a"},"publish":true}`, `{"create":{"_id":"drafts."}}`, `{"create":{"_id":"  "}}`, `{"create":{"_id":"drafts. "}}`, `{"nonsense":{"_id":"a"}}`, `{"create":{"_id":"a"},"publish":{"id":"a","type":"post"}}`, ``} {
		if _, err := Docs([]byte(`{"mutations":[`+bad+`]}`), "post"); err == nil {
			t.Errorf("%s was accepted", bad)
		}
	}
	if _, err := Docs([]byte(`{"mutations":[{"create":{"_id":"a"}}]}`), ""); err == nil {
		t.Error("a document without a type was accepted")
	}
}

func TestPublishCommandNamesTheRightPlace(t *testing.T) {
	doc := map[string]any{"_id": "p1", "_type": "post"}
	for _, c := range []struct{ base, dataset, want string }{
		{"https://x", "production", "bp doc publish post p1"},
		{"https://x/w/default/p/default", "production", "bp doc publish post p1"},
		{"https://x/w/acme/p/default", "staging", "bp doc publish post p1 -w acme -p default -d staging"},
	} {
		if got := (Target{Base: c.base, Dataset: c.dataset}).PublishCommand(doc); got != c.want {
			t.Errorf("%s %s: %s, want %s", c.base, c.dataset, got, c.want)
		}
	}
}

// The document's own dry run is the one that sees a fault in the document.
func TestCheckReportsWhatTheDocumentIsRefusedFor(t *testing.T) {
	s := publishtest.New()
	task := map[string]any{"_id": "t1", "_type": "task", "title": "No brief"}
	if _, err := target(t, s).Check(context.Background(), task); err == nil || !strings.Contains(err.Error(), "409") {
		t.Errorf("err = %v, want the server's 409", err)
	}
	if len(s.Writes) != 0 {
		t.Errorf("the check wrote %v", s.Writes)
	}
}

// A document that is there does not mean that the server takes our writes.
func TestCheckAsksAlsoWhenTheDocumentIsThere(t *testing.T) {
	s := publishtest.New()
	s.Live["post/p1"] = map[string]any{"title": "Hi"}
	tg := target(t, s)
	if known, err := tg.Check(context.Background(), post("Hi")); err != nil || !known {
		t.Errorf("known=%v err=%v", known, err)
	}
	s.Refuse, s.RefuseCode = 403, "forbidden"
	if _, err := tg.Check(context.Background(), post("Hi")); err == nil {
		t.Error("the refusal is hidden by the document that is there")
	}
}

// Somebody creates the document between our look and our write.
func TestPublishLooksAgainWhenSomebodyWasFirst(t *testing.T) {
	for want, put := range map[Outcome]func(*publishtest.Store){
		Kept:  func(s *publishtest.Store) { s.Live["post/p1"] = map[string]any{"title": "Theirs"} },
		Draft: func(s *publishtest.Store) { s.Drafts["post/p1"] = map[string]any{"title": "Theirs"} },
	} {
		s := publishtest.New()
		first := true
		tg := target(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.Method == http.MethodPost && first {
				first = false
				put(s)
			}
			s.ServeHTTP(w, r)
		}))
		if got, err := tg.Publish(context.Background(), post("Hi")); err != nil || got != want {
			t.Errorf("%v, %v, want %v", got, err, want)
		}
		if first || len(s.Writes) != 0 || len(s.Refused) != 1 {
			t.Errorf("wrote %v, refused %v", s.Writes, s.Refused)
		}
	}
}
