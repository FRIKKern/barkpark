package main

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"testing"

	"github.com/FRIKKern/barkpark/internal/apiclient"
)

// The TUI's list and reference picker read through QueryResult, which sent no
// limit: every read got the route's default 100-row page and dropped
// `hasMore`, so a type with 131 documents listed 100 with a count of 100 and a
// reference to the 101st could not be picked (stranger walk, 2026-10-01).

// pagedServer answers /query/<type> with `total` gadget rows, honouring
// ?limit (default 100) and reporting hasMore the way the query route does.
func pagedServer(t *testing.T, total int) (*httptest.Server, *[]string) {
	t.Helper()
	var mu sync.Mutex
	var queries []string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		queries = append(queries, r.URL.RawQuery)
		mu.Unlock()
		limit := 100
		if l, err := strconv.Atoi(r.URL.Query().Get("limit")); err == nil && l > 0 {
			limit = l
		}
		n := total
		if n > limit {
			n = limit
		}
		docs := make([]map[string]any, 0, n)
		for i := 1; i <= n; i++ {
			docs = append(docs, map[string]any{"_id": fmt.Sprintf("gadget-%d", i), "_type": "gadget", "title": fmt.Sprintf("Gadget %d", i)})
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"result": map[string]any{"documents": docs, "hasMore": total > limit}})
	}))
	t.Cleanup(srv.Close)
	return srv, &queries
}

func pagedListModel(srv *httptest.Server) model {
	node := &StructureNode{Title: "Gadget", TypeName: "gadget"}
	m := model{
		ds:     apiclient.New(apiclient.Config{BaseURL: srv.URL, Token: "t", Dataset: "production"}),
		focus:  focusState{Target: FocusPane, PaneIndex: 0},
		width:  120,
		height: 40,
	}
	m.panes = []Pane{m.buildDocListPane(node)}
	return m
}

func TestDocListMarksATruncatedPageAndLoadsMore(t *testing.T) {
	srv, _ := pagedServer(t, 131)
	m := pagedListModel(srv)
	p := m.panes[0]
	if len(p.Items) != 100 || !p.HasMore || docListCount(p) != "100+" {
		t.Fatalf("first page: %d items, HasMore=%v, count %q — want 100, true, \"100+\"", len(p.Items), p.HasMore, docListCount(p))
	}

	m.loadMoreDocs()
	p = m.panes[0]
	if len(p.Items) != 131 || p.HasMore || docListCount(p) != "131" {
		t.Fatalf("after +: %d items, HasMore=%v, count %q — want 131, false, \"131\"", len(p.Items), p.HasMore, docListCount(p))
	}
	// A refresh rebuild keeps the extended page.
	if again := m.buildDocListPane(p.Node); len(again.Items) != 131 {
		t.Errorf("rebuild after + listed %d, want the extended 131", len(again.Items))
	}
}

func TestDocListThatFitsShowsAPlainCount(t *testing.T) {
	srv, _ := pagedServer(t, 3)
	m := pagedListModel(srv)
	if p := m.panes[0]; len(p.Items) != 3 || p.HasMore || docListCount(p) != "3" {
		t.Fatalf("got %d items, HasMore=%v, count %q", len(p.Items), p.HasMore, docListCount(p))
	}
}

func TestRefPickerAsksForEveryCandidate(t *testing.T) {
	srv, queries := pagedServer(t, 131)
	m := pagedListModel(srv)
	*queries = nil
	m.openRefPicker(Field{Name: "author", Type: FieldReference, RefType: "gadget"})
	if len(m.refPicker.items) != 131 {
		t.Errorf("picker offered %d candidates, want all 131", len(m.refPicker.items))
	}
	if len(*queries) != 1 {
		t.Fatalf("want one query, got %v", *queries)
	}
	q := (*queries)[0]
	for _, want := range []string{"limit=1000", "fields=title"} {
		if !strings.Contains(q, want) {
			t.Errorf("picker query %q missing %s", q, want)
		}
	}
}

// A desk list sorts by its declared orderings, as Studio's desk_order does:
// the node's own, else the schema's desk.orderings, else no ?order= at all.
// The TUI dropped both and listed every type newest-edited first.

// orderServer answers /v1/schemas with one gadget schema carrying deskJSON,
// and any other path as an empty query page, recording each query string.
func orderServer(t *testing.T, deskJSON string) (*apiclient.Client, *[]string) {
	t.Helper()
	var mu sync.Mutex
	var queries []string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.Contains(r.URL.Path, "/v1/schemas/") {
			fmt.Fprintf(w, `{"schemas":[{"name":"gadget","title":"Gadget","desk":%s}]}`, deskJSON)
			return
		}
		mu.Lock()
		queries = append(queries, r.URL.RawQuery)
		mu.Unlock()
		fmt.Fprint(w, `{"result":{"documents":[],"hasMore":false}}`)
	}))
	t.Cleanup(srv.Close)
	return apiclient.New(apiclient.Config{BaseURL: srv.URL, Token: "t", Dataset: "production"}), &queries
}

// listOrderSent loads the schemas, builds the gadget list from the desk node
// JSON and returns the ?order= its one query sent ("" = none) and whether the
// param was there at all.
func listOrderSent(t *testing.T, deskJSON, nodeJSON string) (string, bool) {
	t.Helper()
	ds, queries := orderServer(t, deskJSON)
	loaded, err := ds.LoadSchemas()
	if err != nil {
		t.Fatalf("LoadSchemas: %v", err)
	}
	prev := schemas
	t.Cleanup(func() { schemas = prev })
	schemas = loaded

	var n apiclientDeskNode
	if err := json.Unmarshal([]byte(nodeJSON), &n); err != nil {
		t.Fatalf("decode node: %v", err)
	}
	node := fromDeskNode(n)
	m := model{ds: ds}
	m.buildDocListPane(node)
	if len(*queries) != 1 {
		t.Fatalf("want one query, got %v", *queries)
	}
	q, err := url.ParseQuery((*queries)[0])
	if err != nil {
		t.Fatalf("parse query %q: %v", (*queries)[0], err)
	}
	_, has := q["order"]
	return q.Get("order"), has
}

func TestDocListSendsTheNodesOrderings(t *testing.T) {
	order, _ := listOrderSent(t,
		`{"orderings":[{"field":"_updatedAt","direction":"desc"}]}`,
		`{"type":"document_type_list","typeName":"gadget","orderings":[{"field":"title","direction":"asc"}]}`)
	if order != "title:asc" {
		t.Errorf("order = %q, want the node's title:asc (it wins over the schema's)", order)
	}
}

func TestDocListFallsBackToTheSchemasDeskOrderings(t *testing.T) {
	order, _ := listOrderSent(t,
		`{"orderings":[{"field":"title","direction":"desc"},{"field":"price.amount"},{"field":"bad field","direction":"asc"},{"field":"x","direction":"up"}]}`,
		`{"type":"document_type_list","typeName":"gadget"}`)
	if order != "title:desc,price.amount:asc" {
		t.Errorf("order = %q, want the schema's title:desc,price.amount:asc (unusable entries skipped)", order)
	}
}

func TestDocListWithNoOrderingsSendsNoOrder(t *testing.T) {
	if order, has := listOrderSent(t, `{}`, `{"type":"document_type_list","typeName":"gadget"}`); has {
		t.Errorf("sent order=%q, want no order param (the server's default)", order)
	}
}
