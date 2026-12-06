package apiclient

import (
	"context"
	"net/http"
	"net/http/httptest"
	"sync"
	"testing"
	"time"
)

// Since only seeds the cursor: once a frame with a later id arrives, a
// reconnect resumes from that id, not from Since, and keeps the same filters.
func TestListenWithSinceThenResumesFromTheLastIDSeen(t *testing.T) {
	var (
		mu      sync.Mutex
		resumes []string
		queries []string
	)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		resumes = append(resumes, r.Header.Get("Last-Event-ID"))
		queries = append(queries, r.URL.Query().Get("query"))
		n := len(resumes)
		mu.Unlock()

		w.Header().Set("Content-Type", "text/event-stream")
		w.WriteHeader(http.StatusOK)
		if n == 1 {
			_, _ = w.Write([]byte("id: 42\nevent: mutation\ndata: {\"eventId\":42}\n\n"))
			return // drop: the client reconnects
		}
		_, _ = w.Write([]byte("id: 43\nevent: mutation\ndata: {\"eventId\":43}\n\n"))
		if fl, ok := w.(http.Flusher); ok {
			fl.Flush()
		}
		<-r.Context().Done()
	}))
	defer srv.Close()

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	c := New(Config{BaseURL: srv.URL, Dataset: "production"})
	c.listenBackoffFloor = time.Millisecond

	opts := ListenOptions{Query: `*[_type == "post"]`, Since: "41"}
	done := make(chan error, 1)
	go func() {
		done <- c.ListenWith(ctx, opts, func(_, data string) error {
			if data == `{"eventId":43}` {
				cancel()
			}
			return nil
		}, nil)
	}()
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("ListenWith = %v, want nil after cancel", err)
		}
	case <-time.After(10 * time.Second):
		t.Fatal("ListenWith did not return within 10s")
	}

	mu.Lock()
	defer mu.Unlock()
	if len(resumes) != 2 || resumes[0] != "41" || resumes[1] != "42" {
		t.Errorf("Last-Event-ID per connect = %q, want [41 42]", resumes)
	}
	for i, q := range queries {
		if q != `*[_type == "post"]` {
			t.Errorf("connect %d query = %q, want the --query kept", i+1, q)
		}
	}
}
