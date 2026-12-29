package bootstrap

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"maps"
	"net/http"
	"net/http/httptest"
	"reflect"
	"slices"
	"strings"
	"sync"
	"testing"

	"github.com/FRIKKern/barkpark/internal/provisioner/catalog"
)

// reviewServer answers a bootstrap as a Barkpark server that wants a stored
// draft reviewed before it goes live. The publish rule is the one in
// api/lib/barkpark/content/publish_batch.ex and publish_approval.ex: only a
// batch of exactly one create and one publish, of a document that was not there,
// passes without a review. This server never gives out a review, so every other
// publish is refused. A batch lands whole or not at all.
type reviewServer struct {
	mu        sync.Mutex
	workspace string
	schemas   map[string]bool
	drafts    map[string]map[string]any // type/id
	live      map[string]map[string]any
	refusals  []string
	strays    []string // requests a real server has no route for
}

const reviewAdminToken = "bp_admin_review_test"

func newReviewServer() *reviewServer {
	return &reviewServer{schemas: map[string]bool{}, drafts: map[string]map[string]any{}, live: map[string]map[string]any{}}
}

func (s *reviewServer) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	s.mu.Lock()
	defer s.mu.Unlock()
	w.Header().Set("Content-Type", "application/json")
	if r.Header.Get("Authorization") != "Bearer "+reviewAdminToken {
		s.refuse(w, 401, "unauthorized")
		return
	}
	body, _ := io.ReadAll(r.Body)
	var in map[string]any
	if r.Method != http.MethodGet {
		if !strings.HasPrefix(r.Header.Get("Content-Type"), "application/json") || json.Unmarshal(body, &in) != nil {
			s.refuse(w, 400, "malformed")
			return
		}
	}
	if r.Method == http.MethodPost && r.URL.Path == "/api/workspaces" {
		s.workspace, _ = in["slug"].(string)
		s.answer(w, 201, map[string]any{"workspace": map[string]any{"slug": s.workspace}})
		return
	}
	// Everything else belongs to the new workspace. The short address without
	// one reaches another workspace on a real server.
	path, scoped := strings.CutPrefix(r.URL.Path, "/w/"+s.workspace+"/p/default/v1/")
	if s.workspace == "" || !scoped {
		s.stray(w, r)
		return
	}
	doc := strings.Split(path, "/")
	switch {
	case r.Method == http.MethodPost && path == "schemas/production":
		name, _ := in["name"].(string)
		s.schemas[name] = true
		s.answer(w, 200, map[string]any{"ok": true})
	case r.Method == http.MethodPost && path == "tokens":
		s.answer(w, 201, map[string]any{"token": "bp_read_review_test"})
	case r.Method == http.MethodGet && path == "webhooks/production":
		s.answer(w, 200, map[string]any{"webhooks": []any{}})
	case r.Method == http.MethodPost && path == "webhooks/production":
		s.answer(w, 201, map[string]any{"webhook": map[string]any{"id": "wh-1"}})
	case r.Method == http.MethodGet && len(doc) == 5 && doc[0] == "data" && doc[1] == "doc" && doc[2] == "production":
		s.read(w, doc[3]+"/"+doc[4], r.URL.Query().Get("perspective"))
	case r.Method == http.MethodPost && path == "data/mutate/production":
		s.mutate(w, in)
	default:
		s.stray(w, r)
	}
}

func (s *reviewServer) answer(w http.ResponseWriter, status int, v map[string]any) {
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func (s *reviewServer) refuse(w http.ResponseWriter, status int, code string) {
	s.refusals = append(s.refusals, fmt.Sprintf("%d %s", status, code))
	s.answer(w, status, map[string]any{"error": map[string]any{"code": code, "message": code}})
}

func (s *reviewServer) stray(w http.ResponseWriter, r *http.Request) {
	s.strays = append(s.strays, r.Method+" "+r.URL.Path)
	s.answer(w, 404, map[string]any{"error": map[string]any{"code": "not_found"}})
}

func (s *reviewServer) read(w http.ResponseWriter, key, perspective string) {
	doc, id := s.live[key], key[strings.Index(key, "/")+1:]
	draft := perspective == "drafts" && s.drafts[key] != nil
	if draft {
		doc, id = s.drafts[key], "drafts."+id
	}
	if doc == nil {
		s.answer(w, 404, map[string]any{"error": map[string]any{"code": "not_found"}})
		return
	}
	doc = maps.Clone(doc)
	doc["_id"], doc["_draft"] = id, draft
	s.answer(w, 200, map[string]any{"result": doc})
}

func (s *reviewServer) mutate(w http.ResponseWriter, in map[string]any) {
	muts, isList := in["mutations"].([]any)
	if !isList {
		s.refuse(w, 400, "malformed")
		return
	}
	op := func(i int, name string) map[string]any {
		if i >= len(muts) {
			return nil
		}
		m, _ := muts[i].(map[string]any)
		v, _ := m[name].(map[string]any)
		if len(m) != 1 {
			return nil
		}
		return v
	}
	pair := len(muts) == 2 && op(0, "create") != nil && op(1, "publish") != nil
	drafts, live := maps.Clone(s.drafts), maps.Clone(s.live)
	created := "" // the document this batch itself created
	results := []any{}
	for i := range muts {
		if p := op(i, "publish"); p != nil {
			id, _ := p["id"].(string)
			typ, _ := p["type"].(string)
			key := typ + "/" + strings.TrimPrefix(id, "drafts.")
			switch {
			case id == "" || typ == "":
				s.refuse(w, 400, "malformed")
				return
			case drafts[key] == nil:
				s.refuse(w, 404, "not_found")
				return
			case p["publishApproval"] != nil: // no review was given out
				s.refuse(w, 409, "publish_review_stale")
				return
			case !pair || created != key || live[key] != nil:
				s.refuse(w, 428, "publish_approval_required")
				return
			}
			live[key] = drafts[key]
			delete(drafts, key)
			results = append(results, map[string]any{"id": id, "operation": "publish"})
			continue
		}
		name := "create"
		doc := op(i, name)
		if doc == nil {
			name = "createOrReplace"
			doc = op(i, name)
		}
		id, _ := doc["_id"].(string)
		typ, _ := doc["_type"].(string)
		key := typ + "/" + strings.TrimPrefix(id, "drafts.")
		switch {
		case id == "" || typ == "":
			s.refuse(w, 400, "malformed")
			return
		case name == "create" && drafts[key] != nil:
			s.refuse(w, 409, "conflict")
			return
		case name == "create":
			created = key
		}
		drafts[key] = doc
		results = append(results, map[string]any{"id": id, "operation": name})
	}
	s.drafts, s.live = drafts, live
	s.answer(w, 200, map[string]any{"transactionId": "tx", "results": results})
}

// Every template Cloud offers must come up on a server that wants a review, and
// its sample content must be what readers see.
func TestEveryTemplatePublishesOnAServerThatWantsAReview(t *testing.T) {
	want := []string{"astro-search-starter", "blog-starter", "place-directory", "search-starter", "website-starter"}
	if got := catalog.Names(); !slices.Equal(got, want) {
		t.Errorf("templates are %v, this test knows %v", got, want)
	}
	for _, name := range want {
		t.Run(name, func(t *testing.T) {
			entry, ok := catalog.Get(name)
			if !ok {
				t.Fatal("not in the catalog")
			}
			schemas, err := entry.SchemaBytes()
			if err != nil {
				t.Fatal(err)
			}
			seed, err := entry.SeedBytes()
			if err != nil {
				t.Fatal(err)
			}
			var file struct {
				Mutations []map[string]map[string]any `json:"mutations"`
			}
			if err := json.Unmarshal(seed, &file); err != nil {
				t.Fatal(err)
			}
			samples := map[string]map[string]any{}
			for _, m := range file.Mutations {
				for _, doc := range m {
					samples[fmt.Sprintf("%v/%v", doc["_type"], doc["_id"])] = doc
				}
			}
			if len(samples) == 0 || len(samples) != len(file.Mutations) {
				t.Fatalf("%d samples in %d seed entries", len(samples), len(file.Mutations))
			}

			store := newReviewServer()
			srv := httptest.NewServer(store)
			defer srv.Close()
			_, err = Run(context.Background(), Client{BaseURL: srv.URL, AdminToken: reviewAdminToken, HTTPClient: srv.Client()}, Spec{
				Template: entry.Manifest, SchemaFiles: schemas, SeedFile: seed, WorkspaceName: "Acme Co", WorkspaceSlug: "acme",
			})
			if err != nil {
				t.Errorf("the setup failed: %v", err)
			}
			store.mu.Lock()
			defer store.mu.Unlock()
			for key, doc := range samples {
				if !reflect.DeepEqual(store.live[key], doc) {
					t.Errorf("%s: readers see %v, want the sample", key, store.live[key])
				}
				if typ, _, _ := strings.Cut(key, "/"); !store.schemas[typ] {
					t.Errorf("%s: its schema was not installed", key)
				}
			}
			if len(store.live) != len(samples) || len(store.drafts) != 0 {
				t.Errorf("%d published and %d drafts, want %d and 0", len(store.live), len(store.drafts), len(samples))
			}
			if len(store.refusals) != 0 || len(store.strays) != 0 {
				t.Errorf("refused: %v, no such address: %v", store.refusals, store.strays)
			}
		})
	}
}

// The test above is worth something only while its server refuses what a real
// one refuses.
func TestTheReviewServerIsNotLenient(t *testing.T) {
	const (
		create  = `{"create":{"_id":"a","_type":"post","title":"A"}}`
		replace = `{"createOrReplace":{"_id":"a","_type":"post","title":"A"}}`
		publish = `{"publish":{"id":"a","type":"post"}}`
	)
	for name, c := range map[string]struct {
		batches []string
		status  int // of the last batch
		live    int
	}{
		"create and publish":               {[]string{create + "," + publish}, 200, 1},
		"publish in a request of its own":  {[]string{create, publish}, 428, 0},
		"replace and publish":              {[]string{replace + "," + publish}, 428, 0},
		"a draft stored earlier":           {[]string{replace, create + "," + publish}, 409, 0},
		"publish of another, stored draft": {[]string{create, `{"create":{"_id":"b","_type":"post"}},` + publish}, 428, 0},
		"a third operation":                {[]string{create + "," + publish + `,{"create":{"_id":"b","_type":"post"}}`}, 428, 0},
		"already live":                     {[]string{create + "," + publish, create + "," + publish}, 428, 1},
		"nothing to publish":               {[]string{publish}, 404, 0},
		"no type":                          {[]string{create + `,{"publish":{"id":"a"}}`}, 400, 0},
		"a made-up review":                 {[]string{create, `{"publish":{"id":"a","type":"post","publishApproval":{"review":"x","confirm":true}}}`}, 409, 0},
	} {
		store := newReviewServer()
		store.workspace = "acme"
		status := 0
		for _, batch := range c.batches {
			r := httptest.NewRequest(http.MethodPost, "/w/acme/p/default/v1/data/mutate/production", strings.NewReader(`{"mutations":[`+batch+`]}`))
			r.Header.Set("Content-Type", "application/json")
			r.Header.Set("Authorization", "Bearer "+reviewAdminToken)
			w := httptest.NewRecorder()
			store.ServeHTTP(w, r)
			status = w.Code
		}
		if status != c.status || len(store.live) != c.live {
			t.Errorf("%s: %d with %d live, want %d with %d", name, status, len(store.live), c.status, c.live)
		}
	}
}
