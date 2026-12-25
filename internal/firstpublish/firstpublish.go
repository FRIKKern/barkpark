// Package firstpublish publishes documents a setup command writes itself: the
// sample content of a new site, a roster row for a new box.
//
// A server with publish review lets a person confirm what readers will see
// before a stored draft goes live. A new document needs no review when it is
// created and published in ONE request of exactly those two operations, so
// that is the only write this package makes. A document that is already there
// may hold somebody's edits: it is never written over and never published
// from here, on any server.
package firstpublish

import (
	"context"
	"encoding/json"
	"fmt"
	"math/big"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"time"
)

// Outcome says what the server holds after Publish.
type Outcome int

const (
	// Published: the document was new and is now live.
	Published Outcome = iota
	// Same: it was live already with the content we would have written.
	Same
	// Kept: it is live with other content, which was left alone.
	Kept
	// Draft: it exists only as a draft. Readers do not see it, and only a
	// person may publish it (`bp doc publish`).
	Draft
)

// Live reports whether readers can see the document.
func (o Outcome) Live() bool { return o != Draft }

// Target is one dataset on one server.
type Target struct {
	// Base is the server URL, with the /w/<ws>/p/<project> part when scoped.
	Base    string
	Dataset string
	// Do sends one JSON request with the caller's credential.
	Do func(ctx context.Context, method, url string, body []byte) (int, []byte, error)
	// Screen, when set, may refuse a 2xx write answer that confirms nothing.
	Screen func(status int, body []byte) error
}

// StatusError is an answer from the server that is not the one we need. The
// body is a field, not part of the text, because it may repeat the request.
type StatusError struct {
	Step   string
	Status int
	Body   []byte
}

func (e *StatusError) Error() string { return fmt.Sprintf("%s: status %d", e.Step, e.Status) }

// Docs reads the documents out of a {"mutations":[…]} seed. A seed that is to
// be published may hold nothing but documents with an id: any other operation
// could not be published in the same request, and is refused here, before
// anything is sent. A document without a _type gets fallbackType.
func Docs(seed []byte, fallbackType string) ([]map[string]any, error) {
	var env struct {
		Mutations []map[string]any `json:"mutations"`
	}
	if err := decode(seed, &env); err != nil {
		return nil, fmt.Errorf("parse seed mutations: %w", err)
	}
	docs := make([]map[string]any, 0, len(env.Mutations))
	for i, m := range env.Mutations {
		var doc map[string]any
		if len(m) == 1 {
			for _, op := range []string{"createOrReplace", "create", "createIfNotExists"} {
				if d, ok := m[op].(map[string]any); ok {
					doc = d
				}
			}
		}
		if doc == nil {
			return nil, fmt.Errorf("seed entry %d is not a single document to create, so it cannot be published with the rest", i+1)
		}
		if ID(doc) == "" {
			return nil, fmt.Errorf("seed entry %d has no _id, so it cannot be published", i+1)
		}
		if t, _ := doc["_type"].(string); strings.TrimSpace(t) == "" {
			doc["_type"] = strings.TrimSpace(fallbackType)
		}
		if doc["_type"] == "" {
			return nil, fmt.Errorf("seed entry %d (%s) has no _type, so it cannot be published", i+1, ID(doc))
		}
		docs = append(docs, doc)
	}
	if len(docs) == 0 {
		return nil, fmt.Errorf("the seed holds no documents to publish")
	}
	return docs, nil
}

// ID is the document's id without the draft prefix.
func ID(doc map[string]any) string {
	id, _ := doc["_id"].(string)
	return strings.TrimSpace(strings.TrimPrefix(strings.TrimSpace(id), "drafts."))
}

var plainWord = regexp.MustCompile(`^[A-Za-z0-9_./:@%+-]+$`)

// PublishCommand is the bp command with which a person reads and publishes a
// draft of doc in this workspace, project and dataset.
func (t Target) PublishCommand(doc map[string]any) string {
	typ, _ := doc["_type"].(string)
	words := []string{"bp", "doc", "publish", typ, ID(doc)}
	if u, err := url.Parse(t.Base); err == nil {
		// …/w/<workspace>/p/<project>
		if s := strings.Split(strings.Trim(u.Path, "/"), "/"); len(s) >= 4 && s[len(s)-4] == "w" && s[len(s)-2] == "p" {
			if ws, project := s[len(s)-3], s[len(s)-1]; ws != "default" || project != "default" {
				words = append(words, "-w", ws, "-p", project)
			}
		}
	}
	if t.Dataset != "production" {
		words = append(words, "-d", t.Dataset)
	}
	for i, w := range words {
		if !plainWord.MatchString(w) {
			words[i] = "'" + strings.ReplaceAll(w, "'", `'\''`) + "'"
		}
	}
	return strings.Join(words, " ")
}

// Publish puts doc live if it is new, and otherwise says what is there. The
// look comes first: on a server without publish review, create + publish over
// a live document would replace it.
func (t Target) Publish(ctx context.Context, doc map[string]any) (Outcome, error) {
	if out, found, err := t.look(ctx, doc); err != nil || found {
		return out, err
	}
	status, body, err := t.write(ctx, doc, false)
	if err != nil {
		return 0, err
	}
	if status == http.StatusConflict || status == http.StatusPreconditionRequired {
		// Somebody may have created it between the look and the write. A draft
		// of theirs answers 409 here, and a live document 428.
		if out, found, lerr := t.look(ctx, doc); lerr == nil && found {
			return out, nil
		}
	}
	if !ok(status) {
		return 0, &StatusError{"publish", status, body}
	}
	if t.Screen != nil {
		if err := t.Screen(status, body); err != nil {
			return 0, err
		}
	}
	return Published, nil
}

// Check asks whether Publish would be accepted, and writes nothing. known is
// false when the server cannot answer that: an older one ignored dryRun and
// wrote for real, so an empty batch is always tried first. It shows whether
// dryRun is honoured, and whether the server takes writes from this caller.
func (t Target) Check(ctx context.Context, doc map[string]any) (known bool, err error) {
	probe, _ := json.Marshal(map[string]any{"mutations": []any{}, "dryRun": true})
	status, body, err := t.send(ctx, http.MethodPost, t.mutateURL(), probe)
	if err != nil {
		return false, err
	}
	// Only "malformed" can mean that the server does not know an empty batch.
	// Every other refusal, such as a workspace it cannot find, is an answer.
	if status == http.StatusBadRequest && errorCode(body) == "malformed" {
		return false, nil
	}
	if !ok(status) {
		return false, &StatusError{"publish check", status, body}
	}
	if !honoursDryRun(body) {
		return false, nil
	}
	// The empty batch showed that the server takes writes from us at all. A
	// document that is already there is not written, so it needs no more.
	if _, found, err := t.look(ctx, doc); err != nil || found {
		return err == nil, err
	}
	status, body, err = t.write(ctx, doc, true)
	if err != nil {
		return false, err
	}
	if !ok(status) {
		return false, &StatusError{"publish check", status, body}
	}
	return true, nil
}

// look reads the document as an editor sees it, and its live version when the
// first answer was a draft.
func (t Target) look(ctx context.Context, doc map[string]any) (out Outcome, found bool, err error) {
	stored, err := t.read(ctx, doc, "drafts")
	if err != nil || stored == nil {
		return 0, false, err
	}
	id, _ := stored["_id"].(string)
	if draft, _ := stored["_draft"].(bool); draft || strings.HasPrefix(id, "drafts.") {
		if stored, err = t.read(ctx, doc, "published"); err != nil {
			return 0, false, err
		}
		if stored == nil {
			return Draft, true, nil
		}
	}
	raw, err := json.Marshal(doc)
	if err != nil {
		return 0, false, err
	}
	var want map[string]any // the same Go types as the answer
	if err := decode(raw, &want); err != nil {
		return 0, false, err
	}
	for k, v := range want {
		if !strings.HasPrefix(k, "_") && !covers(stored[k], v) {
			return Kept, true, nil
		}
	}
	return Same, true, nil
}

func (t Target) read(ctx context.Context, doc map[string]any, perspective string) (map[string]any, error) {
	typ, _ := doc["_type"].(string)
	status, body, err := t.send(ctx, http.MethodGet, strings.TrimRight(t.Base, "/")+"/v1/data/doc/"+url.PathEscape(t.Dataset)+
		"/"+url.PathEscape(typ)+"/"+url.PathEscape(ID(doc))+"?perspective="+perspective, nil)
	if err != nil {
		return nil, err
	}
	if status == http.StatusNotFound {
		return nil, nil
	}
	if !ok(status) {
		return nil, &StatusError{"read before publish", status, body}
	}
	var env map[string]any
	if err := decode(body, &env); err != nil {
		return nil, fmt.Errorf("read before publish: the answer is not a document")
	}
	if inner, is := env["result"].(map[string]any); is {
		env = inner
	}
	if ID(env) == "" {
		return nil, fmt.Errorf("read before publish: the answer is not a document")
	}
	return env, nil
}

func (t Target) mutateURL() string {
	return strings.TrimRight(t.Base, "/") + "/v1/data/mutate/" + url.PathEscape(t.Dataset)
}

func (t Target) write(ctx context.Context, doc map[string]any, dryRun bool) (int, []byte, error) {
	req := map[string]any{"mutations": []any{
		map[string]any{"create": doc},
		map[string]any{"publish": map[string]any{"id": ID(doc), "type": doc["_type"]}},
	}}
	if dryRun {
		req["dryRun"] = true
	}
	body, err := json.Marshal(req)
	if err != nil {
		return 0, nil, err
	}
	return t.send(ctx, http.MethodPost, t.mutateURL(), body)
}

// A server allows 60 writes a minute by default and a seed takes one per
// document, so a 429 is waited out for up to about a minute.
var (
	rateWait  = 5 * time.Second
	rateTries = 13
)

func (t Target) send(ctx context.Context, method, u string, body []byte) (status int, resp []byte, err error) {
	for try := 1; ; try++ {
		status, resp, err = t.Do(ctx, method, u, body)
		if err != nil || status != http.StatusTooManyRequests || try >= rateTries {
			return status, resp, err
		}
		select {
		case <-ctx.Done():
			return 0, nil, ctx.Err()
		case <-time.After(rateWait):
		}
	}
}

func ok(status int) bool { return status >= 200 && status < 300 }

func honoursDryRun(body []byte) bool {
	var r struct {
		DryRun bool `json:"dryRun"`
	}
	return json.Unmarshal(body, &r) == nil && r.DryRun
}

func errorCode(body []byte) string {
	var r struct {
		Error struct {
			Code string `json:"code"`
		} `json:"error"`
	}
	_ = json.Unmarshal(body, &r)
	return r.Error.Code
}

func decode(raw []byte, into any) error {
	d := json.NewDecoder(strings.NewReader(string(raw)))
	d.UseNumber()
	return d.Decode(into)
}

// covers reports whether stored holds everything in want. The server may add
// keys of its own inside an object (a _key on a list item), which is no edit.
func covers(stored, want any) bool {
	switch w := want.(type) {
	case nil:
		return stored == nil
	case map[string]any:
		s, is := stored.(map[string]any)
		if !is {
			return false
		}
		for k, v := range w {
			if !covers(s[k], v) {
				return false
			}
		}
		for k := range s {
			if _, ours := w[k]; !ours && !strings.HasPrefix(k, "_") {
				return false
			}
		}
		return true
	case []any:
		s, is := stored.([]any)
		if !is || len(s) != len(w) {
			return false
		}
		for i := range w {
			if !covers(s[i], w[i]) {
				return false
			}
		}
		return true
	case json.Number:
		s, is := stored.(json.Number)
		if !is {
			return false
		}
		a, ok1 := new(big.Rat).SetString(string(w))
		b, ok2 := new(big.Rat).SetString(string(s))
		return ok1 && ok2 && a.Cmp(b) == 0
	default:
		return stored == want
	}
}
