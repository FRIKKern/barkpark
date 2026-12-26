// Package publishtest is a small stand-in for the server's document routes,
// with the publish review rule, for tests of commands that publish. Its
// refusals are the ones a real server gave to the same batches on 2026-12-22.
package publishtest

import (
	"encoding/json"
	"io"
	"net/http"
	"strings"
	"sync"
)

// Store holds the drafts and live documents of one dataset.
type Store struct {
	mu sync.Mutex
	// Review refuses to publish a stored draft (428), like today's server.
	Review bool
	// DryRun honours dryRun. An older server ignores it and writes.
	DryRun bool
	// Refuse answers every write with this status when set.
	Refuse int
	// RefuseCode is the error code that goes with Refuse, "refused" when empty.
	RefuseCode string
	Live       map[string]map[string]any
	Drafts     map[string]map[string]any
	// Writes are the stored batches, one list of operation names each.
	Writes [][]string
	// Refused are the error codes answered.
	Refused []string
}

// New is a server with publish review.
func New() *Store {
	return &Store{Review: true, DryRun: true, Live: map[string]map[string]any{}, Drafts: map[string]map[string]any{}}
}

func clone(m map[string]map[string]any) map[string]map[string]any {
	c := make(map[string]map[string]any, len(m))
	for k, v := range m {
		c[k] = v
	}
	return c
}

// ServeHTTP answers the document read and the mutate route, scoped or flat.
func (s *Store) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	s.mu.Lock()
	defer s.mu.Unlock()
	w.Header().Set("Content-Type", "application/json")
	if _, rest, ok := strings.Cut(r.URL.Path, "/v1/data/doc/"); ok && r.Method == http.MethodGet {
		s.read(w, r, rest)
		return
	}
	if strings.Contains(r.URL.Path, "/v1/data/mutate/") && r.Method == http.MethodPost {
		s.mutate(w, r)
		return
	}
	s.fail(w, 404, "not_found")
}

func (s *Store) fail(w http.ResponseWriter, status int, code string) {
	s.Refused = append(s.Refused, code)
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(map[string]any{"error": map[string]any{"code": code, "message": code}})
}

func (s *Store) read(w http.ResponseWriter, r *http.Request, rest string) {
	key := rest[strings.Index(rest, "/")+1:] // type/id
	doc, id := s.Live[key], key[strings.Index(key, "/")+1:]
	draft := false
	if d, ok := s.Drafts[key]; ok && r.URL.Query().Get("perspective") == "drafts" {
		doc, id, draft = d, "drafts."+id, true
	}
	if doc == nil {
		w.WriteHeader(404)
		_, _ = io.WriteString(w, `{"error":{"code":"not_found"}}`)
		return
	}
	out := map[string]any{}
	for k, v := range doc {
		out[k] = v
	}
	out["_id"], out["_draft"] = id, draft
	_ = json.NewEncoder(w).Encode(map[string]any{"result": out})
}

func (s *Store) mutate(w http.ResponseWriter, r *http.Request) {
	// The real server reads a body as JSON only when it is named as JSON.
	if !strings.HasPrefix(r.Header.Get("Content-Type"), "application/json") {
		s.fail(w, 400, "malformed")
		return
	}
	if s.RefuseCode != "" {
		s.fail(w, s.Refuse, s.RefuseCode)
		return
	}
	var req struct {
		Mutations []map[string]map[string]any `json:"mutations"`
		DryRun    bool                        `json:"dryRun"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		s.fail(w, 400, "malformed")
		return
	}
	if s.Refuse != 0 {
		s.fail(w, s.Refuse, "refused")
		return
	}
	if req.Mutations == nil {
		s.fail(w, 400, "malformed")
		return
	}
	live, drafts := clone(s.Live), clone(s.Drafts)
	atomicCreate := len(req.Mutations) == 2 && req.Mutations[0]["create"] != nil && req.Mutations[1]["publish"] != nil
	ops, results := []string{}, []map[string]any{}
	for _, m := range req.Mutations {
		if len(m) != 1 { // the real server runs one of them and ignores the rest
			s.fail(w, 400, "malformed")
			return
		}
		for op, v := range m {
			ops = append(ops, op)
			str := func(k string) string { x, _ := v[k].(string); return x }
			id, typ := strings.TrimPrefix(str("_id"), "drafts."), str("_type")
			if op == "publish" {
				id, typ = str("id"), str("type")
			}
			if op != "create" && op != "createOrReplace" && op != "publish" {
				s.fail(w, 400, "malformed")
				return
			}
			if strings.TrimSpace(id) == "" || strings.TrimSpace(typ) == "" {
				s.fail(w, 422, "validation_failed")
				return
			}
			key := typ + "/" + id
			switch op {
			case "create", "createOrReplace":
				if op == "create" && drafts[key] != nil {
					s.fail(w, 409, "conflict")
					return
				}
				drafts[key] = v
			case "publish":
				if drafts[key] == nil {
					s.fail(w, 404, "not_found")
					return
				}
				if brief, _ := drafts[key]["brief"].(map[string]any); typ == "task" && (brief["version"] == nil || brief["blocks"] == nil) {
					s.fail(w, 409, "halted")
					return
				}
				if s.Review && (!atomicCreate || live[key] != nil) {
					s.fail(w, 428, "publish_approval_required")
					return
				}
				live[key] = drafts[key]
				delete(drafts, key)
			}
			results = append(results, map[string]any{"id": id, "operation": op})
		}
	}
	answer := map[string]any{"transactionId": "tx", "results": results}
	if req.DryRun && s.DryRun {
		answer["dryRun"] = true
	} else {
		s.Live, s.Drafts = live, drafts
		if len(ops) > 0 {
			s.Writes = append(s.Writes, ops)
		}
	}
	_ = json.NewEncoder(w).Encode(answer)
}
