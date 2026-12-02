package apiclient

import (
	"context"
	"net/http"
	"net/http/httptest"
	"net/url"
	"sync"
	"testing"
	"time"
)

// Each ListenOptions field lands on the listen URL as the API names it, and an
// option left empty sends nothing.
func TestListenSuffixSendsEachOption(t *testing.T) {
	cases := []struct {
		name string
		opts ListenOptions
		want url.Values
	}{
		{"zero value", ListenOptions{}, url.Values{}},
		{"types", ListenOptions{Types: "post,article"}, url.Values{"types": {"post,article"}}},
		{"ids", ListenOptions{IDs: "a,b"}, url.Values{"ids": {"a,b"}}},
		{"perspective", ListenOptions{Perspective: "published"}, url.Values{"perspective": {"published"}}},
		{"no result", ListenOptions{NoResult: true}, url.Values{"includeResult": {"false"}}},
		{"query with params", ListenOptions{
			Query:  `*[_type == $t && count > $n]`,
			Params: map[string]string{"t": `"post"`, "n": `3`},
		}, url.Values{"query": {`*[_type == $t && count > $n]`}, "$t": {`"post"`}, "$n": {`3`}}},
		{"params without a query", ListenOptions{Params: map[string]string{"t": `"post"`}}, url.Values{}},
		{"since is a header, not a param", ListenOptions{Since: "42"}, url.Values{}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got, err := url.Parse(listenSuffix("production", tc.opts))
			if err != nil {
				t.Fatal(err)
			}
			if got.Path != "/v1/data/listen/production" {
				t.Errorf("path = %q", got.Path)
			}
			q := got.Query()
			if len(q) != len(tc.want) {
				t.Errorf("query = %v, want %v", q, tc.want)
			}
			for k, v := range tc.want {
				if q.Get(k) != v[0] {
					t.Errorf("%s = %q, want %q (query %v)", k, q.Get(k), v[0], q)
				}
			}
		})
	}
}

// --since: the first connect sends Last-Event-ID = Since; after a drop the
// reconnect resumes from the last id the stream delivered, not from Since.
func TestListenWithSinceResumesFromTheGivenIDThenTheLastSeen(t *testing.T) {
	var mu sync.Mutex
	var lastIDs []string
	var rawQueries []string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		lastIDs = append(lastIDs, r.Header.Get("Last-Event-ID"))
		rawQueries = append(rawQueries, r.URL.RawQuery)
		n := len(lastIDs)
		mu.Unlock()
		w.Header().Set("Content-Type", "text/event-stream")
		w.WriteHeader(http.StatusOK)
		if n == 1 {
			// A replayed event after id 42, then a drop.
			_, _ = w.Write([]byte("id: 43\nevent: mutation\ndata: {\"eventId\":43}\n\n"))
			return
		}
		_, _ = w.Write([]byte("id: 44\nevent: mutation\ndata: {\"eventId\":44}\n\n"))
		if fl, ok := w.(http.Flusher); ok {
			fl.Flush()
		}
		<-r.Context().Done()
	}))
	defer srv.Close()

	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	c := New(Config{BaseURL: srv.URL, Dataset: "production"})
	c.listenBackoffFloor = time.Millisecond

	var got []string
	err := c.ListenWith(ctx, ListenOptions{Since: "42", Perspective: "published"}, func(_, data string) error {
		got = append(got, data)
		if len(got) == 2 {
			cancel()
		}
		return nil
	}, nil)
	if err != nil {
		t.Fatalf("ListenWith: %v", err)
	}
	if len(got) != 2 || got[0] != `{"eventId":43}` || got[1] != `{"eventId":44}` {
		t.Fatalf("events = %v", got)
	}
	mu.Lock()
	defer mu.Unlock()
	if len(lastIDs) < 2 || lastIDs[0] != "42" || lastIDs[1] != "43" {
		t.Errorf("Last-Event-ID per connect = %q, want [42 43]", lastIDs)
	}
	for i, rq := range rawQueries {
		if rq != "perspective=published" {
			t.Errorf("connect %d query = %q, want the options on every connect", i, rq)
		}
	}
}
