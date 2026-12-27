// Package apiclient is a framework-free HTTP client for the Barkpark Phoenix
// API. It has ZERO Bubble Tea dependency and is shared by the TUI today and the
// CLI later. Real-time change detection is surfaced through the OnChange
// callback rather than a tea.Program reference, so the same client drives both
// an interactive TUI and a one-shot CLI.
package apiclient

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"

	"github.com/FRIKKern/barkpark/internal/apierr"
	"github.com/FRIKKern/barkpark/internal/httpx"
	"github.com/FRIKKern/barkpark/internal/textcut"
)

// DefaultTimeout is the per-request HTTP timeout when Config.Timeout is zero.
// The legacy DataStore hardcoded 5s; the batch/CLI path can raise it via Config.
const DefaultTimeout = 5 * time.Second

// maxManifestBytes caps the /v1/capabilities body read — real manifests are
// tens-to-hundreds of KB, so 8MB is generous headroom that still refuses an
// unbounded stream from a misconfigured/hostile base_url.
const maxManifestBytes = 8 << 20

// maxDocBytes caps the per-document body buffered by Get. 64MB is generous for a
// single document while still refusing an unbounded/hostile stream.
const maxDocBytes = 64 << 20

// WorkspaceInfo is one membership-scoped workspace from GET /api/workspaces.
type WorkspaceInfo struct {
	ID   string `json:"id"`
	Slug string `json:"slug"`
	Name string `json:"name"`
}

// ProjectInfo is one project from GET /api/workspaces/:slug/projects.
type ProjectInfo struct {
	ID   string `json:"id"`
	Slug string `json:"slug"`
	Name string `json:"name"`
}

// Config holds the connection + scope settings for a Client.
type Config struct {
	BaseURL   string
	Token     string
	Workspace string
	Project   string
	Dataset   string
	// Perspective selects which view of the dataset Query reads:
	// "published" (public default), "drafts" (Studio-style: drafts overlaid on
	// published), or "raw" (everything). An EMPTY string means "do not send a
	// perspective param" — the server then applies its own default (published).
	// The CLI's manifest-driven doc reads leave this empty so they keep the
	// published default; the TUI sets it to "drafts" so editing surfaces show
	// unpublished work. See ConfigFromEnv for the BARKPARK_PERSPECTIVE override.
	Perspective string
	// Timeout is the per-request HTTP timeout. Zero means DefaultTimeout.
	// (The SSE listener always uses an unbounded timeout, independent of this.)
	Timeout time.Duration

	// SessionKey and SessionDoc are the two session headers a task close
	// carries (task-e4cbf4cd9f672c33): X-Barkpark-Session, the SECRET
	// claim-session key the server HMACs onto claim.closed_session, and
	// X-Barkpark-Session-Doc, the PUBLIC slug of the type:session document the
	// server auto-logs a `task-closed` event to. apiclient sits BELOW
	// internal/cli and cannot import its resolvers, so it never resolves these
	// itself: the CLI fills them through the same sessionKey / session-doc
	// binding its manifest path uses (internal/cli/session_doc_header.go).
	// Empty sends no header — a sessionless close stays byte-identical.
	// The key (never the doc) also rides claim and pulse
	// (task-9af836a40731b63a), so a board / TUI / hook claim records
	// claim.session_origin like `bp task claim` does.
	SessionKey string
	SessionDoc string
}

// firstEnv returns the value of the first name set to a non-empty string, or ""
// when none is. Order IS the precedence.
func firstEnv(names ...string) string {
	for _, n := range names {
		if v := os.Getenv(n); v != "" {
			return v
		}
	}
	return ""
}

// ConfigFromEnv builds a Config from the BARKPARK_* environment variables,
// applying the same defaults the TUI's main() used inline.
//
// KEPT DELIBERATELY, not residue (decided 2026-09-16, wbqs-go-dead-exports).
// It has no call site today — the CLI reads the env layer through envContext so
// an UNSET var cannot mask the persisted config (internal/cli/cli.go
// resolveContext/envContext/bakedDefaults), and that relocation is what left this
// function caller-free. It stays because it is the DECLARED shape of the env
// contract for an embedder that wants the historical one-call floor, and because
// internal/cli's TestApiclientChainMatchesTheCliChain parses THIS function's body
// by name to prove the two alias chains have not drifted. Deleting the function
// reds that guard; re-point the guard before ever removing it.
func ConfigFromEnv() Config {
	// axi-b4: the same alias chain internal/cli's envContext resolves through
	// (ServerEnvNames / TokenEnvNames). Duplicated rather than imported because
	// apiclient sits BELOW cli and must not depend upward; the cli-side test
	// asserts the two chains agree, so a name added there reds here.
	baseURL := firstEnv("BARKPARK_API_URL", "BARKPARK_SERVER", "BARKPARK_URL")
	if baseURL == "" {
		baseURL = "http://localhost:4000"
	}

	token := firstEnv("BARKPARK_API_TOKEN", "BARKPARK_TOKEN")
	if token == "" {
		token = "barkpark-dev-token"
	}

	workspace := os.Getenv("BARKPARK_WORKSPACE")
	if workspace == "" {
		workspace = "default"
	}
	project := os.Getenv("BARKPARK_PROJECT")
	if project == "" {
		project = "default"
	}
	dataset := os.Getenv("BARKPARK_DATASET")
	if dataset == "" {
		dataset = "production"
	}

	return Config{
		BaseURL:     baseURL,
		Token:       token,
		Workspace:   workspace,
		Project:     project,
		Dataset:     dataset,
		Perspective: PerspectiveFromEnv(),
	}
}

// PerspectiveFromEnv resolves the dataset view for the interactive TUI: the
// BARKPARK_PERSPECTIVE env var when set to a recognised value (published|drafts|
// raw), else the TUI default "drafts" so editing surfaces show unpublished work.
// An unrecognised value falls back to the "drafts" default rather than passing
// junk to the server. This is the TUI/apiclient default ONLY — the CLI's
// manifest-driven reads never call this and keep the published default.
func PerspectiveFromEnv() string {
	switch os.Getenv("BARKPARK_PERSPECTIVE") {
	case "published", "drafts", "raw":
		return os.Getenv("BARKPARK_PERSPECTIVE")
	default:
		return "drafts"
	}
}

// Client is a framework-free HTTP client that talks to the Phoenix API.
type Client struct {
	baseURL string
	token   string
	// Workspace/Project/Dataset scope the /v1/ endpoints onto the
	// /w/:workspace_slug/p/:project_slug routing. Defaults: "default"/"default"/"production".
	Workspace string
	Project   string
	Dataset   string
	// Perspective is the dataset view Query reads ("published"/"drafts"/"raw").
	// Empty means "send no perspective param" — the server defaults to published.
	Perspective string
	client      *http.Client
	// sessionKey / sessionDoc: see Config.SessionKey / Config.SessionDoc. The
	// key rides close, claim and pulse (closeHeaders, leaseHeaders); the doc
	// rides close only.
	sessionKey string
	sessionDoc string
	// OnChange, if set, is invoked when a real SSE mutation frame reports that
	// the dataset changed. It replaces the old tea.Program coupling: the TUI sets
	// it to program.Send(DataStoreRefreshMsg{}); a CLI may leave it nil. The
	// NDJSON poll fallback fires OnChangeFallback (below) instead, when that is
	// set — so a caller can tell a live event from a poll-driven refresh.
	OnChange func()
	// OnChangeFallback, if set, is invoked INSTEAD of OnChange when a change is
	// detected by the NDJSON poll fallback (pollOnce) rather than a live SSE
	// frame. It lets a caller render an honest connection state: a client stuck
	// reconnecting, refreshing purely off the poll, must not read as ● live.
	// Unset (the desk TUI, which only wires OnChange) → poll-detected changes
	// fall through to OnChange, so that caller is behaviourally unchanged.
	OnChangeFallback func()
	// OnLivePulse, if set, is invoked whenever the SSE stream proves itself
	// alive: the server's `event: welcome` frame on subscribe, the `: keepalive`
	// comment it emits every 30s of quiet, and every mutation frame. Unlike
	// OnChange it carries NO "data changed" meaning — it only says "the live
	// stream is genuinely connected right now", which is what lets a caller
	// render an honest ● live over a QUIET dataset (mutation frames alone would
	// read as ◐ polling whenever nothing happens to change). Nil-safe; the desk
	// TUI leaves it unset.
	OnLivePulse func()
	mu          sync.RWMutex
	lastHash    string
	// listenBackoffFloor overrides Listen's reconnect backoff floor. Zero means
	// the 1s default; tests set a tiny value so the capped 5xx-retry path runs
	// in milliseconds instead of tens of seconds.
	listenBackoffFloor time.Duration
	// retry is the GET-only transient-500 retry installed by New. It is held
	// here (not just inside client.Transport) so Retries can report the count —
	// a retry nobody can count is a retry that hides a sick server. See retry.go.
	retry *retryTransport
}

// New constructs a Client from cfg, applying defaults for any empty scope field
// and a DefaultTimeout when Timeout is zero.
func New(cfg Config) *Client {
	if cfg.Workspace == "" {
		cfg.Workspace = "default"
	}
	if cfg.Project == "" {
		cfg.Project = "default"
	}
	if cfg.Dataset == "" {
		cfg.Dataset = "production"
	}
	timeout := cfg.Timeout
	if timeout <= 0 {
		timeout = DefaultTimeout
	}
	// Every Client gets the narrow transient-500 retry (retry.go): GET only,
	// HTTP 500 only, error.code "internal_error" only, announced on stderr.
	// Installed here rather than at ~20 call sites so there is ONE owner of the
	// policy and no read path can be forgotten.
	rt := &retryTransport{
		onRetry:                 stderrRetryNotifier,
		onExhausted:             stderrExhaustedNotifier,
		onBackpressure:          stderrBackpressureNotifier,
		onBackpressureExhausted: stderrBackpressureExhaustedNotifier,
	}
	return &Client{
		baseURL:     cfg.BaseURL,
		token:       cfg.Token,
		Workspace:   cfg.Workspace,
		Project:     cfg.Project,
		Dataset:     cfg.Dataset,
		Perspective: cfg.Perspective,
		sessionKey:  strings.TrimSpace(cfg.SessionKey),
		sessionDoc:  strings.TrimSpace(cfg.SessionDoc),
		// httpx.CheckRedirect for the same reason the retry lives here: ONE owner.
		// Go's default policy rewrites a redirected POST into a bodyless GET, so
		// every typed write on this client could silently become a read that
		// reported the redirect target's 200 as success.
		client: &http.Client{Timeout: timeout, Transport: rt, CheckRedirect: httpx.CheckRedirect},
		retry:  rt,
	}
}

// BaseURL returns the configured API base URL.
func (c *Client) BaseURL() string { return c.baseURL }

// Token returns the configured bearer token.
func (c *Client) Token() string { return c.token }

// SetToken sets the API token for authenticated requests.
func (c *Client) SetToken(token string) { c.token = token }

// ScopedURL builds a workspace/project-scoped /v1/ endpoint of the form
//
//	<base>/w/<workspace>/p/<project><suffix>
//
// where suffix is a leading-slash path segment (e.g. "/v1/data/mutate/<dataset>").
// This is the single place that knows the scoped URL scheme — Client.scopedURL
// and the CLI's migrateEndpoint.scopedURL both delegate here so the scheme has
// exactly one owner.
//
// base is normalized with base so a base carrying a
// trailing slash (e.g. "https://api.example.com/") does not splice a doubled
// "//w/". The workspace/project slugs are PathEscaped — parity with the escaped
// dataset/type/id segments in the suffix (and with the JS SDK's scope builder). A
// slug carrying a space, '/', '#', '?', or non-ASCII would otherwise splice a
// broken/ambiguous path. suffix is already-built (its dynamic segments are
// PathEscaped at the call site), so it's passed through untouched.
// @canonical capability:url-scoped-build aka:scopedURL,scoped_url doc:docs/cards/cli.md
func ScopedURL(base, workspace, project, suffix string) string {
	return fmt.Sprintf("%s/w/%s/p/%s%s", strings.TrimRight(base, "/"), url.PathEscape(workspace), url.PathEscape(project), suffix)
}

// scopedURL delegates to the package-level ScopedURL with the Client's configured
// base URL and workspace/project scope.
func (c *Client) scopedURL(suffix string) string {
	return ScopedURL(c.baseURL, c.Workspace, c.Project, suffix)
}

// flatURL builds a NOT-scoped endpoint (no /w/<ws>/p/<proj> prefix) of the
// form <base><path>, normalizing a trailing slash on the base the same way
// ScopedURL does — a bare c.baseURL+path splice would otherwise produce
// "//v1/..." when BARKPARK_API_URL/-s carries a trailing slash, which Phoenix
// 404s. path is already-built (its dynamic segments PathEscaped at the call
// site) and is passed through untouched.
func (c *Client) flatURL(path string) string {
	return strings.TrimRight(c.baseURL, "/") + path
}

// authGet issues a GET to url with the Client's bearer token attached.
// Scoped /v1/ reads run ResolveWorkspace, which fails closed (403) for an
// anonymous caller — so every read must carry the token, exactly like
// Mutate/listenSSE do for their requests.
func (c *Client) authGet(url string) (*http.Response, error) {
	req, err := http.NewRequest("GET", url, nil)
	if err != nil {
		return nil, err
	}
	if c.token != "" {
		req.Header.Set("Authorization", "Bearer "+c.token)
	}
	return c.client.Do(req)
}

// ConditionalGetResult carries the outcome of GetConditional: the HTTP status,
// the response body (nil on 304), the response ETag header (if any), and the
// raw Retry-After header (if any).
//
// RetryAfter is carried UNPARSED and unvalidated. HTTP allows two forms
// (delta-seconds and an HTTP-date) and a caller that acts on it owns the policy
// question — how long is too long to wait inside an interactive CLI — which the
// transport has no business answering. Empty means the server sent no header;
// see manifest.retryAfterDelay for the one caller that reads it today.
type ConditionalGetResult struct {
	StatusCode int
	Body       []byte
	ETag       string
	RetryAfter string
}

// GetConditional issues an authenticated GET to an ABSOLUTE url, attaching
// If-None-Match when ifNoneMatch is non-empty so the server can answer 304 Not
// Modified. It returns the status, the body (read fully, nil on 304), and the
// response ETag. The body read is bounded at maxManifestBytes — the right cap
// for the manifest/capabilities-sized payloads this helper was written for.
// Callers whose responses legitimately grow past that (the task board's corpus
// fetch crossed it at 9.1 MB) use GetConditionalBounded with their own cap.
func (c *Client) GetConditional(url, ifNoneMatch string) (*ConditionalGetResult, error) {
	return c.getConditionalBounded(url, ifNoneMatch, maxManifestBytes, "capabilities manifest response")
}

// GetConditionalBounded is GetConditional with a caller-owned body cap. It
// exists for authenticated APIs whose valid payloads are larger than the
// capabilities manifest while still requiring a hard memory-safety ceiling. A
// response larger than maxBytes errors instead of being silently truncated — a
// truncated JSON body would parse as garbage or, worse, as a plausible prefix.
// The cap is a refusal, never a trim; callers must choose a positive,
// contract-specific maxBytes, and the manifest's established 8 MiB limit is
// unchanged.
func (c *Client) GetConditionalBounded(url, ifNoneMatch string, maxBytes int64) (*ConditionalGetResult, error) {
	return c.getConditionalBounded(url, ifNoneMatch, maxBytes, "response")
}

// GetConditionalCallerOwnsBackpressure is GetConditional for a caller that has a
// BETTER answer to a 429 than waiting — a validated cache, a queue, its own
// paced re-ask. The transport hands such a 429 straight back, unretried and
// unannounced, so the two layers do not stack their waits on top of each other.
//
// internal/manifest.Fetch is the caller this exists for: it re-asks once after
// the interval the refusal named and otherwise serves a cached manifest, which
// no amount of transport backoff improves on. See WithCallerOwnedBackpressure.
func (c *Client) GetConditionalCallerOwnsBackpressure(url, ifNoneMatch string) (*ConditionalGetResult, error) {
	return c.getConditionalBoundedCtx(WithCallerOwnedBackpressure(context.Background()),
		url, ifNoneMatch, maxManifestBytes, "capabilities manifest response")
}

func (c *Client) getConditionalBounded(url, ifNoneMatch string, maxBytes int64, subject string) (*ConditionalGetResult, error) {
	return c.getConditionalBoundedCtx(context.Background(), url, ifNoneMatch, maxBytes, subject)
}

func (c *Client) getConditionalBoundedCtx(ctx context.Context, url, ifNoneMatch string, maxBytes int64, subject string) (*ConditionalGetResult, error) {
	if maxBytes <= 0 {
		return nil, fmt.Errorf("%s limit must be positive", subject)
	}
	req, err := http.NewRequestWithContext(ctx, "GET", url, nil)
	if err != nil {
		return nil, err
	}
	if c.token != "" {
		req.Header.Set("Authorization", "Bearer "+c.token)
	}
	if ifNoneMatch != "" {
		req.Header.Set("If-None-Match", ifNoneMatch)
	}

	resp, err := c.client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()

	res := &ConditionalGetResult{
		StatusCode: resp.StatusCode,
		ETag:       resp.Header.Get("ETag"),
		RetryAfter: resp.Header.Get("Retry-After"),
	}
	if resp.StatusCode != http.StatusNotModified {
		body, err := io.ReadAll(io.LimitReader(resp.Body, maxBytes+1))
		if err != nil {
			return nil, err
		}
		if int64(len(body)) > maxBytes {
			return nil, fmt.Errorf("%s exceeds %d bytes — refusing to parse a truncated body", subject, maxBytes)
		}
		res.Body = body
	}
	return res, nil
}

// MutationResult is one entry of the mutate endpoint's "results" array: the
// (possibly server-assigned) document id, the applied operation, and the
// resulting document envelope. The mutate controller responds with
// {"transactionId": …, "results": [{"id": …, "operation": …, "document": …}]}.
type MutationResult struct {
	ID        string          `json:"id"`
	Operation string          `json:"operation"`
	Document  json.RawMessage `json:"document"`
}

// Mutate sends a mutation to the Phoenix API (Sanity format).
func (c *Client) Mutate(mutations []map[string]interface{}) error {
	_, err := c.MutateResults(mutations)
	return err
}

// MutateResults keeps the legacy contract for operations that need no
// receipt. Create and Duplicate check the returned id themselves.
func (c *Client) MutateResults(mutations []map[string]interface{}) ([]MutationResult, error) {
	receipt, err := c.mutate(mutations, false)
	if receipt == nil {
		return nil, err
	}
	return receipt.Results, nil
}

type mutationReceipt struct {
	TransactionID string           `json:"transactionId"`
	Results       []MutationResult `json:"results"`
	DryRun        bool             `json:"dryRun"`
	Error         json.RawMessage  `json:"error"`
}

// ErrSaveUnconfirmed leaves the edited values with the user for verification.
var ErrSaveUnconfirmed = errors.New("save not confirmed by the server")

// SavePatch requires the mutate controller's receipt for this document.
// Patching a published id can return the new draft's id.
func (c *Client) SavePatch(typeName, id string, fields map[string]any) error {
	patch := map[string]any{"id": id, "type": typeName, "set": fields}
	receipt, err := c.mutate([]map[string]any{{"patch": patch}}, true)
	if err != nil {
		return err
	}
	if receipt == nil || receipt.DryRun || receipt.Error != nil ||
		strings.TrimSpace(receipt.TransactionID) == "" || len(receipt.Results) != 1 {
		return ErrSaveUnconfirmed
	}
	r := receipt.Results[0]
	draft := "drafts." + strings.TrimPrefix(id, "drafts.")
	if id == "" || r.Operation != "update" || (r.ID != id && r.ID != draft) {
		return ErrSaveUnconfirmed
	}
	return nil
}

// Match encoding/json's case folding, including non-ASCII field names.
func foldReceiptRune(r rune) rune {
	for {
		next := unicode.SimpleFold(r)
		if next <= r {
			return next
		}
		r = next
	}
}

// Only the receipt and each result are protocol objects. Leave document
// and other field values opaque, even if they contain a key named results.
func uniqueSaveFields(dec *json.Decoder, receipt bool) bool {
	if start, err := dec.Token(); err != nil || start != json.Delim('{') {
		return false
	}
	seen := make(map[string]bool)
	var value json.RawMessage
	for dec.More() {
		token, err := dec.Token()
		name, ok := token.(string)
		if err != nil || !ok {
			return false
		}
		key := strings.Map(foldReceiptRune, name)
		if seen[key] {
			return false
		}
		seen[key] = true
		if receipt && strings.EqualFold(name, "results") {
			if start, err := dec.Token(); err != nil || start != json.Delim('[') {
				return false
			}
			for dec.More() {
				if !uniqueSaveFields(dec, false) {
					return false
				}
			}
			if end, err := dec.Token(); err != nil || end != json.Delim(']') {
				return false
			}
		} else if dec.Decode(&value) != nil {
			return false
		}
	}
	end, err := dec.Token()
	return err == nil && end == json.Delim('}')
}

// A nil receipt on HTTP success leaves the outcome unknown.
func (c *Client) mutate(mutations []map[string]any, checkSave bool) (*mutationReceipt, error) {
	endpoint := c.scopedURL("/v1/data/mutate/" + c.Dataset)
	body, err := json.Marshal(map[string]interface{}{"mutations": mutations})
	if err != nil {
		return nil, err
	}

	req, err := http.NewRequest("POST", endpoint, bytes.NewReader(body))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/json")
	if c.token != "" {
		req.Header.Set("Authorization", "Bearer "+c.token)
	}

	resp, err := c.client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK && resp.StatusCode != http.StatusCreated {
		respBody, _ := io.ReadAll(io.LimitReader(resp.Body, 64*1024))
		return nil, humanAPIError(resp.StatusCode, respBody)
	}

	var out mutationReceipt
	var raw json.RawMessage
	var target any = &out
	if checkSave {
		target = &raw
	}
	dec := json.NewDecoder(resp.Body)
	if dec.Decode(target) != nil || dec.Decode(&struct{}{}) != io.EOF {
		return nil, nil
	}
	if checkSave && (!uniqueSaveFields(json.NewDecoder(bytes.NewReader(raw)), true) || json.Unmarshal(raw, &out) != nil) {
		return nil, nil
	}
	return &out, nil
}

// humanAPIError turns the server's error envelope into a one-line human
// message — the TUI status bar gets "validation_failed: priority must be an
// integer 0..4" instead of a raw JSON blob. Unknown shapes fall back to the
// body verbatim (clamped) so nothing is ever swallowed.
//
// THE DECODE NOW LIVES IN internal/apierr, the one reader every surface shares.
// This function used to carry its own copy, and its previous comment recorded
// exactly why: internal/cli's rendering was "duplicated rather than imported —
// apiclient sits BELOW cli per ConfigFromEnv's axi-b4 note and must not depend
// upward". That constraint is real (cli imports apiclient, so the reverse edge
// is an import cycle) but the conclusion was wrong: the shared code belongs
// BELOW both, not above one. apierr is that leaf, so this reads the envelope
// through the same parser the CLI does instead of a private twin that drifts.
//
// apierr.DetailParts IS this file's old humanDetailParts algorithm, adopted as
// the canonical one because it was the most capable of the eight decoders — so
// this migration is byte-identical for every details shape.
//
// The 200-rune clamp on the unknown-shape fallback STAYS. This is a one-line
// TUI status bar and the budget is a display decision, not an envelope
// decision; widening it is a separate call with its own pinned test. What
// changed here is which parser runs, not what this surface is allowed to print.
func humanAPIError(status int, body []byte) error {
	if env, ok := apierr.Parse(body); ok {
		if env.Code == "publish_approval_required" {
			return errPublishNeedsReview
		}
		return fmt.Errorf("%s", env.Summary())
	}
	raw := textcut.EllipsisRunes(strings.TrimSpace(string(body)), 200)
	return fmt.Errorf("error %d: %s", status, raw)
}

// Publish promotes a document's draft to published via the publish mutation.
// id is the BARE published id (no "drafts." prefix), matching the documented
// mutate contract ({"publish":{"id":"x","type":"post"}}); the server's
// Content.publish_document derives the drafts. twin itself.
func (c *Client) Publish(typeName, id string) error {
	mutation := map[string]interface{}{
		"publish": map[string]interface{}{
			"id":   id,
			"type": typeName,
		},
	}
	err := c.Mutate([]map[string]interface{}{mutation})
	if errors.Is(err, errPublishNeedsReview) {
		return fmt.Errorf("%w: bp doc publish %s %s", err, typeName, id)
	}
	return err
}

// errPublishNeedsReview is the server's 428: it publishes a stored draft only
// after somebody has read the whole change and confirmed it.
var errPublishNeedsReview = errors.New("the change must be read and confirmed first, outside this app")

// Unpublish demotes a published document back to a draft via the unpublish
// mutation. id is the BARE published id, exactly like Publish; the server's
// Content.unpublish_document moves the row to its drafts. twin.
func (c *Client) Unpublish(typeName, id string) error {
	mutation := map[string]interface{}{
		"unpublish": map[string]interface{}{
			"id":   id,
			"type": typeName,
		},
	}
	return c.Mutate([]map[string]interface{}{mutation})
}

// DiscardDraft drops a document's draft, reverting to the published version,
// via the discardDraft mutation. id is the BARE published id (the server
// derives the drafts. twin itself, mirroring Content.discard_draft). The
// SERVER does not twin-guard — discarding the only draft deletes the document
// outright — so callers gate on a published twin existing (Studio's
// is_draft && has_published guard; the TUI probes Get(type, bareId)).
func (c *Client) DiscardDraft(typeName, id string) error {
	mutation := map[string]interface{}{
		"discardDraft": map[string]interface{}{
			"id":   id,
			"type": typeName,
		},
	}
	return c.Mutate([]map[string]interface{}{mutation})
}

// Create creates a NEW draft document with a server-assigned id: a create
// mutation carrying no _id makes Content.create_document generate
// "<type>-<n>" and prefix "drafts.". The assigned draft id is returned from
// the mutate results so the caller can select the new document.
func (c *Client) Create(typeName, title string) (string, error) {
	mutation := map[string]interface{}{
		"create": map[string]interface{}{
			"_type": typeName,
			"title": title,
		},
	}
	results, err := c.MutateResults([]map[string]interface{}{mutation})
	if err != nil {
		return "", err
	}
	if len(results) == 0 || results[0].ID == "" {
		return "", fmt.Errorf("create: server returned no document id")
	}
	return results[0].ID, nil
}

// Duplicate clones a document into a fresh draft with a server-assigned id,
// matching Studio's duplicate-doc action (Content.clone_document): the title
// gets a " (copy)" suffix and every content field is copied VERBATIM as raw
// JSON — not the editor's scalar projection — so nested objects and arrays
// survive the round-trip. The create mutation carries no _id, so the server
// generates "<type>-<n>" and the assigned "drafts.<id>" comes back like
// Create's. Papers are refused up front: a block tree cannot ride the generic
// mutate path (the paper schema has no blocks field — paper writes go through
// the paper-ingest API), and cloning one without its blocks would be silent
// data loss.
func (c *Client) Duplicate(typeName, id string) (string, error) {
	doc, ok := c.Get(typeName, id)
	if !ok {
		return "", fmt.Errorf("duplicate: source document %s not found", id)
	}
	create, err := DuplicateCreate(typeName, doc, DuplicateOptions{})
	if err != nil {
		return "", err
	}

	results, err := c.MutateResults([]map[string]interface{}{{"create": create}})
	if err != nil {
		return "", err
	}
	if len(results) == 0 || results[0].ID == "" {
		return "", fmt.Errorf("duplicate: server returned no document id")
	}
	return results[0].ID, nil
}

// hasPersistedBlocks reports whether a document's top-level `blocks` holds a
// STORED block tree, the one thing the generic mutate path cannot carry. The
// doc-show endpoint also SYNTHESIZES an in-memory list for any document whose
// schema has a body region (Barkpark.PortableDoc.Synthesis, ids
// `synth-<prefix>-<name>-<idx>`, nothing persisted); that list is a view of the
// content fields Duplicate copies, so it does not count. Treating it as stored
// refused every post as a paper (task-df4d07f6c88de78a). Fails closed: a list
// that does not parse, or any block without a synth- id, counts as stored.
func hasPersistedBlocks(raw json.RawMessage) bool {
	trimmed := bytes.TrimSpace(raw)
	if len(trimmed) == 0 || string(trimmed) == "null" {
		return false
	}
	var blocks []struct {
		ID string `json:"id"`
	}
	if err := json.Unmarshal(trimmed, &blocks); err != nil {
		return true
	}
	for _, b := range blocks {
		if !strings.HasPrefix(b.ID, "synth-") {
			return true
		}
	}
	return false
}

// Query fetches documents from the API by type, with optional filter.
//
// When Client.Perspective is non-empty it is appended as ?perspective=<p>,
// combined with any filter via the right ?/& separator. An empty Perspective
// sends no param, so the server applies its own default (published) — that is
// the CLI/manifest contract; the TUI sets Perspective="drafts" to surface
// unpublished work.
//
// Query DISCARDS the read outcome: a transport error, a 401, a 500 and a
// genuinely empty type all return the same nil slice. Callers that render the
// result to a human must use QueryResult instead — "the server refused" and
// "this type holds nothing" are different facts and a list surface must not
// spell them the same way.
func (c *Client) Query(typeName, filter string) []Doc {
	docs, _ := c.QueryResult(typeName, filter)
	return docs
}

// QueryResult is Query that additionally reports WHY the read succeeded or
// failed, using the same DocReadOutcome vocabulary GetPerspectiveResult
// established for single-document reads.
//
// Same URL, auth, {"result":{"documents":[…]}} envelope-peel and
// fail-closed-to-nil contract as Query — the only addition is the
// discriminator, so Query stays behaviour-identical. A non-200 is classified by
// classifyReadStatus (404 → DocReadNotFound, 401/403 → DocReadForbidden,
// 5xx → DocReadServerError, anything else → DocReadUnreachable); a transport
// error or an undecodable body → DocReadUnreachable. A decodable 200 →
// DocReadOK, even when the page carries zero documents — an honestly empty
// type IS an OK read, and that is precisely the case a failure must not be
// confused with.
func (c *Client) QueryResult(typeName, filter string) ([]Doc, DocReadOutcome) {
	endpoint := c.scopedURL("/v1/data/query/" + c.Dataset + "/" + url.PathEscape(typeName))
	params := url.Values{}
	if filter != "" {
		params.Set("filter", filter)
	}
	if c.Perspective != "" {
		params.Set("perspective", c.Perspective)
	}
	if qs := params.Encode(); qs != "" {
		endpoint += "?" + qs
	}

	resp, err := c.authGet(endpoint)
	if err != nil {
		return nil, DocReadUnreachable
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		_, _ = io.ReadAll(io.LimitReader(resp.Body, 64*1024))
		return nil, classifyReadStatus(resp.StatusCode)
	}

	// The query controller wraps the page in {"result":{"documents":[...]}};
	// some/older endpoints put "documents" at the top level. Accept both so the
	// TUI's lists populate regardless of the envelope shape.
	var result struct {
		Result struct {
			Documents []Doc `json:"documents"`
		} `json:"result"`
		Documents []Doc `json:"documents"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&result); err != nil {
		return nil, DocReadUnreachable
	}
	if len(result.Result.Documents) > 0 {
		return result.Result.Documents, DocReadOK
	}
	return result.Documents, DocReadOK
}

// QueryPage is QueryResult with an explicit page size and optional field
// projection, and it KEEPS the envelope's `hasMore`. QueryResult sends no
// `limit`, so every read through it got the route's default 100-row page and
// could not tell a complete list from a truncated one: the TUI's desk list
// stopped at 100 rows and its reference picker could not offer the 101st
// candidate (stranger walk, 2026-10-01). limit <= 0 leaves the server default;
// fields (e.g. {"title"}) trims each row for callers that only need ids and
// titles.
func (c *Client) QueryPage(typeName, filter string, limit int, fields []string) ([]Doc, bool, DocReadOutcome) {
	return c.QueryPageOrdered(typeName, filter, limit, fields, "")
}

// Search runs the scoped full-text search endpoint
//
//	GET /w/<ws>/p/<proj>/v1/data/search/<dataset>?q=…[&limit=…][&perspective=…]
//
// (SearchController.search). q is required server-side; limit > 0 caps the
// page (server default 50); the Client's Perspective rides along exactly as
// in Query. The engine param is deliberately NOT sent — the server default
// ("postgres") applies. The response carries the matching document envelopes
// at top-level "documents" ({"documents":[…],"count":…,"query":…,…}), which
// decode through the same envelope normalization Query's docs use.
// Revision is one row of a document's revision history
// (GET /v1/data/history/:dataset/:type/:doc_id — newest first).
type Revision struct {
	ID        string    `json:"id"`
	Action    string    `json:"action"`
	Title     string    `json:"title"`
	Status    string    `json:"status"`
	Timestamp time.Time `json:"timestamp"`

	// ATTRIBUTION, DECODED THREE-STATE (flight recorder P3,
	// task-b3045c0a79510f28). HistoryController.render_revision/1 has emitted
	// actor_kind / actor_id / actor_label / actor_user_id (and `rev`) since the
	// edit-on-the-link slice, and this struct DROPPED all five on the floor.
	//
	// The consequence was not "less detail": it was a manufactured measurement.
	// Any caller reading a Revision could only ever conclude "no actor", which
	// is indistinguishable from "the store recorded no actor" — an UNMEASURED
	// dressed up as a measured absence.
	//
	// They are POINTERS on purpose. The store distinguishes a column it never
	// wrote (JSON null -> nil here) from one it wrote empty ("" -> a non-nil
	// pointer to ""), and that distinction IS the finding: null means nobody
	// ever stamped this mutation, empty means something answered with nothing.
	// Decoding into plain string would collapse the two and reintroduce the
	// exact defect this field set exists to remove.
	Rev         *string `json:"rev"`
	ActorKind   *string `json:"actor_kind"`
	ActorID     *string `json:"actor_id"`
	ActorLabel  *string `json:"actor_label"`
	ActorUserID *string `json:"actor_user_id"`
}

// History lists a document's revisions, newest first. docID is the BARE
// published id — the server tracks the draft+published family under it.
func (c *Client) History(typeName, docID string, limit int) ([]Revision, error) {
	endpoint := c.scopedURL("/v1/data/history/" + c.Dataset + "/" + url.PathEscape(typeName) + "/" + url.PathEscape(docID))
	if limit > 0 {
		endpoint += "?limit=" + strconv.Itoa(limit)
	}

	resp, err := c.authGet(endpoint)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(io.LimitReader(resp.Body, 64*1024))
		return nil, fmt.Errorf("history error %d: %s", resp.StatusCode, string(body))
	}

	var out struct {
		Revisions []Revision `json:"revisions"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&out); err != nil {
		return nil, fmt.Errorf("parse history response: %w", err)
	}
	return out.Revisions, nil
}

// RevisionDoc fetches one revision (GET /v1/data/revision/:dataset/:id) and
// shapes it as a Doc — title/status typed, content scalars flattened into
// Values exactly like a live envelope — so revision content can ride every
// Doc consumer (e.g. the diff view) unchanged.
func (c *Client) RevisionDoc(id string) (Doc, error) {
	endpoint := c.scopedURL("/v1/data/revision/" + c.Dataset + "/" + url.PathEscape(id))

	resp, err := c.authGet(endpoint)
	if err != nil {
		return Doc{}, err
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(io.LimitReader(resp.Body, 64*1024))
		return Doc{}, fmt.Errorf("revision error %d: %s", resp.StatusCode, string(body))
	}

	var out struct {
		Revision struct {
			DocID   string                     `json:"doc_id"`
			Title   string                     `json:"title"`
			Status  string                     `json:"status"`
			Content map[string]json.RawMessage `json:"content"`
		} `json:"revision"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&out); err != nil {
		return Doc{}, fmt.Errorf("parse revision response: %w", err)
	}

	values := make(map[string]string)
	for k, raw := range out.Revision.Content {
		if v, ok := scalarString(raw); ok {
			values[k] = v
		}
	}
	return Doc{
		ID:     out.Revision.DocID,
		Title:  out.Revision.Title,
		Status: out.Revision.Status,
		Values: values,
	}, nil
}

func (c *Client) Search(query string, limit int) ([]Doc, error) {
	endpoint := c.scopedURL("/v1/data/search/" + c.Dataset)
	params := url.Values{}
	params.Set("q", query)
	if limit > 0 {
		params.Set("limit", strconv.Itoa(limit))
	}
	// On /v1/data/search `drafts` means DRAFT ROWS ONLY, unlike the query/doc
	// endpoints, where it means "the drafts. twin, else the published row" —
	// the meaning every TUI list uses. Forwarding it made the TUI search blind
	// to published content (task-14bded0bdeacb661). A drafts client therefore
	// asks for raw and overlays the twins below.
	overlayDrafts := c.Perspective == "drafts"
	switch {
	case overlayDrafts:
		params.Set("perspective", "raw")
	case c.Perspective != "":
		params.Set("perspective", c.Perspective)
	}
	endpoint += "?" + params.Encode()

	resp, err := c.authGet(endpoint)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(io.LimitReader(resp.Body, 64*1024))
		return nil, fmt.Errorf("search error %d: %s", resp.StatusCode, string(body))
	}

	var out struct {
		Documents []Doc `json:"documents"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&out); err != nil {
		return nil, fmt.Errorf("parse search response: %w", err)
	}
	if overlayDrafts {
		return overlayDraftTwins(out.Documents), nil
	}
	return out.Documents, nil
}

// overlayDraftTwins collapses raw search hits to the drafts perspective: one
// hit per document, the drafts. twin winning over its published row and taking
// the rank slot of whichever of the two ranked higher.
func overlayDraftTwins(hits []Doc) []Doc {
	slot := map[string]int{}
	out := make([]Doc, 0, len(hits))
	for _, d := range hits {
		key := strings.TrimPrefix(d.ID, "drafts.")
		if i, seen := slot[key]; seen {
			if strings.HasPrefix(d.ID, "drafts.") {
				out[i] = d
			}
			continue
		}
		slot[key] = len(out)
		out = append(out, d)
	}
	return out
}

// Get fetches a single document by type and ID.
//
// The doc-show endpoint wraps the document in the v1 response envelope —
// {"result":{…doc…},"schemaHash":…,"etag":…} (QueryController.show via
// respond_json; verified live) — so the doc must be decoded from "result".
// Decoding the WHOLE body as a Doc silently produced an empty document
// (Title "", Extra = the envelope's own keys) because the response is valid
// JSON either way: 200-with-wrong-data, no error anywhere. A body with no
// "result" object (legacy/flat shape) still decodes directly.
func (c *Client) Get(typeName, id string) (Doc, bool) {
	return c.GetPerspective(typeName, id, "")
}

// GetPerspective is Get with an explicit dataset view: a non-empty perspective
// ("drafts"/"raw") is appended as ?perspective=<p> so a caller can read
// unpublished edits; an empty perspective leaves the server default (published),
// which is exactly what Get delegates. The cmux hook's acceptance gate reads
// "drafts" so an agent's just-recorded `met=true` (which lands as a draft
// overlay on a published task) is visible before the auto-close decision. Same
// {"result":{…}} envelope peel + fail-closed (Doc,false)-on-any-error contract
// as Get.
func (c *Client) GetPerspective(typeName, id, perspective string) (Doc, bool) {
	doc, outcome := c.GetPerspectiveResult(typeName, id, perspective)
	return doc, outcome == DocReadOK
}

// DocReadOutcome classifies WHY a read succeeded or failed, so a caller (e.g.
// `bp cmux status`, the TUI's doc-list panes) can tell "no such document" (404)
// apart from "the server said no" (401/403), "the server broke" (5xx) and "we
// never reached it" (transport error / unreadable body) — GetPerspective's
// plain bool collapses all four into false.
//
// The constants are APPEND-ONLY: DocReadOK/NotFound/Unreachable keep their
// original iota values, so `outcome != DocReadOK` and `outcome ==
// DocReadNotFound` in existing callers are untouched. What changed is that
// DocReadUnreachable is no longer the catch-all — a 401/403 now lands on
// DocReadForbidden and a 5xx on DocReadServerError, because telling an operator
// a flat refusal "may simply be unreachable" sends them to debug the wrong
// thing. Any `switch` over this type therefore needs a default arm; Failed and
// Describe give every caller one for free.
type DocReadOutcome int

const (
	DocReadOK          DocReadOutcome = iota // 200 with a decodable document
	DocReadNotFound                          // 404 — the id names no document
	DocReadUnreachable                       // transport error, an unreadable/undecodable body, or a non-2xx with no more specific class
	DocReadForbidden                         // 401/403 — the server answered, and the answer was no
	DocReadServerError                       // 5xx — the server answered, and it broke
)

// Failed reports whether the read did not produce a document. It is the one
// predicate callers should branch "did this work?" on, so a later failure
// class can never silently read as a success.
func (o DocReadOutcome) Failed() bool { return o != DocReadOK }

// Describe returns a short lowercase clause naming what happened, for splicing
// into a one-line status message ("could not check published twin — " +
// Describe()). It never guesses: an unrecognised value describes itself as a
// read that did not land rather than inventing a cause.
func (o DocReadOutcome) Describe() string {
	switch o {
	case DocReadOK:
		return "the read succeeded"
	case DocReadNotFound:
		return "no such document"
	case DocReadForbidden:
		return "the server refused the read (not signed in, or no access)"
	case DocReadServerError:
		return "the server errored on the read"
	case DocReadUnreachable:
		return "the server is unreachable, or answered with something unreadable"
	default:
		return "the read did not land"
	}
}

// classifyReadStatus maps a non-2xx response status to the failure class it
// belongs to. Every read that reports a DocReadOutcome goes through it, so the
// surfaces can never disagree about what a 403 is.
func classifyReadStatus(status int) DocReadOutcome {
	switch {
	case status == http.StatusNotFound:
		return DocReadNotFound
	case status == http.StatusUnauthorized || status == http.StatusForbidden:
		return DocReadForbidden
	case status >= 500:
		return DocReadServerError
	default:
		return DocReadUnreachable
	}
}

// GetPerspectiveResult is GetPerspective that additionally reports the read
// outcome. Same URL, auth, {"result":{…}} envelope-peel and fail-closed
// contract; the only addition is the DocReadOutcome discriminator (every
// non-OK outcome still maps to GetPerspective's false, so existing callers are
// behaviour-identical). The status→class mapping is classifyReadStatus's:
// 404 → DocReadNotFound, 401/403 → DocReadForbidden, 5xx → DocReadServerError,
// any other non-200 → DocReadUnreachable; a transport error, an oversized body
// or an undecodable body → DocReadUnreachable.
func (c *Client) GetPerspectiveResult(typeName, id, perspective string) (Doc, DocReadOutcome) {
	endpoint := c.scopedURL("/v1/data/doc/" + c.Dataset + "/" + url.PathEscape(typeName) + "/" + url.PathEscape(id))
	if perspective != "" {
		params := url.Values{}
		params.Set("perspective", perspective)
		endpoint += "?" + params.Encode()
	}

	resp, err := c.authGet(endpoint)
	if err != nil {
		return Doc{}, DocReadUnreachable
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		_, _ = io.ReadAll(io.LimitReader(resp.Body, 64*1024))
		return Doc{}, classifyReadStatus(resp.StatusCode)
	}

	body, err := io.ReadAll(io.LimitReader(resp.Body, maxDocBytes+1))
	if err != nil || int64(len(body)) > maxDocBytes {
		return Doc{}, DocReadUnreachable
	}

	var wrapped struct {
		Result json.RawMessage `json:"result"`
	}
	if json.Unmarshal(body, &wrapped) == nil && len(bytes.TrimSpace(wrapped.Result)) > 0 &&
		bytes.HasPrefix(bytes.TrimSpace(wrapped.Result), []byte("{")) {
		body = wrapped.Result
	}

	var doc Doc
	if err := json.Unmarshal(body, &doc); err != nil {
		return Doc{}, DocReadUnreachable
	}
	return doc, DocReadOK
}

// PaperDoc fetches ONE paper document by slug and returns the raw JSON of the
// response envelope's "result" object — the paper itself (title, blocks,
// body_html, _rev, …), ready for the caller to decode.
//
// It reuses Get's scopedURL + authGet path and the same {"result":{…}} unwrap:
// the doc-show endpoint (QueryController.show) wraps every document in the v1
// envelope, so the bare document is peeled out of "result" here (a flat/legacy
// body with no "result" object is returned verbatim). A non-empty perspective
// is appended as ?perspective=<p> so a caller can read drafts/raw; an empty
// perspective leaves the server default (published). This is the charter-D13e
// direct read — never paper_cmd.go's fetch-all-then-match.
//
// GET /v1/data/doc/:dataset/paper/:slug
func (c *Client) PaperDoc(dataset, slug, perspective string) ([]byte, error) {
	endpoint := c.scopedURL("/v1/data/doc/" + url.PathEscape(dataset) + "/paper/" + url.PathEscape(slug))
	params := url.Values{}
	params.Set("resolve", "tasks")
	if perspective != "" {
		params.Set("perspective", perspective)
	}
	endpoint += "?" + params.Encode()

	resp, err := c.authGet(endpoint)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(io.LimitReader(resp.Body, 64*1024))
		return nil, fmt.Errorf("paper %s: status %d: %s", slug, resp.StatusCode, bodyPreview(body))
	}

	body, err := io.ReadAll(io.LimitReader(resp.Body, maxDocBytes+1))
	if err != nil {
		return nil, fmt.Errorf("paper %s: read body: %w", slug, err)
	}
	if int64(len(body)) > maxDocBytes {
		return nil, fmt.Errorf("paper %s: body exceeds %d bytes", slug, maxDocBytes)
	}

	var wrapped struct {
		Result json.RawMessage `json:"result"`
	}
	if json.Unmarshal(body, &wrapped) == nil {
		if r := bytes.TrimSpace(wrapped.Result); len(r) > 0 && bytes.HasPrefix(r, []byte("{")) {
			return wrapped.Result, nil
		}
	}
	// No "result" wrapper (a flat/legacy document body) — hand it back verbatim.
	return body, nil
}

// PaperSource is the fail-closed reader projection returned by the canonical
// Paper source endpoint. Exactly one source arm is populated: Blocks for
// kind=blocks or HTML for kind=html. Broad document fields and derived caches
// never cross this boundary.
type PaperSource struct {
	ID     string
	Title  string
	Rev    string
	Kind   string
	Blocks json.RawMessage
	HTML   string
}

// PaperSource fetches the canonical reader projection for one Paper. The
// dataset is part of the path so a staging reader cannot silently fall back to
// production. Authenticated/non-default callers use the membership-gated
// workspace/project route; a tokenless Default-scope caller uses the public
// flat route, preserving `bp paper view` for ordinary published Papers.
//
// GET /w/:workspace/p/:project/d/:dataset/papers/:slug/source
// GET /d/:dataset/papers/:slug/source (public Default scope)
func (c *Client) PaperSource(dataset, slug, perspective string) (PaperSource, error) {
	path := "/d/" + url.PathEscape(dataset) + "/papers/" + url.PathEscape(slug) + "/source"
	endpoint := c.scopedURL(path)
	if c.token == "" && c.Workspace == "default" && c.Project == "default" {
		endpoint = c.flatURL(path)
	}
	if perspective != "" {
		params := url.Values{}
		params.Set("perspective", perspective)
		endpoint += "?" + params.Encode()
	}

	resp, err := c.authGet(endpoint)
	if err != nil {
		return PaperSource{}, err
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(io.LimitReader(resp.Body, 64*1024))
		return PaperSource{}, fmt.Errorf("paper %s source: status %d: %s", slug, resp.StatusCode, bodyPreview(body))
	}

	body, err := io.ReadAll(io.LimitReader(resp.Body, maxDocBytes+1))
	if err != nil {
		return PaperSource{}, fmt.Errorf("paper %s source: read body: %w", slug, err)
	}
	if int64(len(body)) > maxDocBytes {
		return PaperSource{}, fmt.Errorf("paper %s source: body exceeds %d bytes", slug, maxDocBytes)
	}

	var payload struct {
		ID     string `json:"id"`
		Title  string `json:"title"`
		Rev    string `json:"_rev"`
		Source struct {
			Kind   string          `json:"kind"`
			Blocks json.RawMessage `json:"blocks"`
			HTML   string          `json:"html"`
		} `json:"source"`
	}
	if err := json.Unmarshal(body, &payload); err != nil {
		return PaperSource{}, fmt.Errorf("paper %s source: decode: %w", slug, err)
	}

	source := PaperSource{
		ID: payload.ID, Title: payload.Title, Rev: payload.Rev,
		Kind: payload.Source.Kind, Blocks: payload.Source.Blocks, HTML: payload.Source.HTML,
	}
	switch source.Kind {
	case "blocks":
		if len(bytes.TrimSpace(source.Blocks)) == 0 || !json.Valid(source.Blocks) {
			return PaperSource{}, fmt.Errorf("paper %s source: invalid blocks", slug)
		}
	case "html":
		// The server owns semantic-empty validation and sanitization. An empty
		// string in a nominal html arm is nevertheless an invalid wire shape.
		if strings.TrimSpace(source.HTML) == "" {
			return PaperSource{}, fmt.Errorf("paper %s source: empty html", slug)
		}
	default:
		return PaperSource{}, fmt.Errorf("paper %s source: unknown kind %q", slug, source.Kind)
	}
	return source, nil
}

// DocumentJSON adapts the narrow reader projection to the established minimal
// Paper document shape consumed by pdrender and `bp paper view -o json`.
func (s PaperSource) DocumentJSON(fallbackID string) ([]byte, error) {
	id := s.ID
	if id == "" {
		id = fallbackID
	}
	doc := map[string]any{
		"_id": id, "_type": "paper", "title": s.Title,
	}
	if s.Rev != "" {
		doc["_rev"] = s.Rev
	}
	switch s.Kind {
	case "blocks":
		var blocks any
		if err := json.Unmarshal(s.Blocks, &blocks); err != nil {
			return nil, err
		}
		doc["blocks"] = blocks
	case "html":
		doc["body_html"] = s.HTML
	default:
		return nil, fmt.Errorf("unknown Paper source kind %q", s.Kind)
	}
	return json.Marshal(doc)
}

// bodyPreview trims an error-body to a short single-line preview so a non-2xx
// status surfaces the server's reason without dumping a whole HTML error page.
func bodyPreview(body []byte) string {
	return textcut.Ellipsis(strings.TrimSpace(string(body)), 200)
}

// Upsert creates or updates a document via the API.
//
// The scoped /v1/data API has no per-type document POST — upsert is expressed
// as a createOrReplace mutation routed through POST /v1/data/mutate/<dataset>.
func (c *Client) Upsert(typeName string, doc Doc) error {
	create := map[string]interface{}{
		"_type": typeName,
	}
	if doc.ID != "" {
		create["_id"] = doc.ID
	}
	if doc.Title != "" {
		create["title"] = doc.Title
	}
	if doc.Status != "" {
		create["status"] = doc.Status
	}
	if doc.Category != "" {
		create["category"] = doc.Category
	}
	if doc.Author != "" {
		create["author"] = doc.Author
	}
	for k, v := range doc.Values {
		create[k] = v
	}

	mutation := map[string]interface{}{"createOrReplace": create}
	return c.Mutate([]map[string]interface{}{mutation})
}

// Delete removes a document via the API.
//
// The scoped /v1/data API has no DELETE verb — deletion is expressed as a
// delete mutation routed through POST /v1/data/mutate/<dataset>.
func (c *Client) Delete(typeName, id string) error {
	mutation := map[string]interface{}{
		"delete": map[string]interface{}{
			"id":   id,
			"type": typeName,
		},
	}
	return c.Mutate([]map[string]interface{}{mutation})
}

// ── Task quick-actions (flat /v1/tasks endpoints) ─────────────────────────────

// taskEnvelope is the {ok, reason, doc} shape every /v1/tasks endpoint returns
// — on success AND on failure. ok:false rides a 200 (no_ready), a 409
// (already_claimed / fenced_off), a 404 (not_found) or a 400; the reason
// string is the contract, not the HTTP status.
type taskEnvelope struct {
	OK      bool            `json:"ok"`
	Reason  string          `json:"reason"`
	Doc     json.RawMessage `json:"doc"`
	Notices []TaskNotice    `json:"notices"`
	// Help is the top-level {"help":[…]} array a claim/close (also stamp/pulse/
	// release) 2xx envelope carries — 1–3 concrete next-command templates the
	// server authors beside its mutation emitters (AXI R5, mutation_help/3) with
	// REAL ids/epochs. Advisory only, omitted when empty. Every typed helper below
	// surfaces it so the frontier/cmux/board/desk-TUI claim paths reach the same
	// next-step parity `runCommand` gives the manifest path (charter D18) — it was
	// silently dropped before, decoded nowhere.
	Help []string `json:"help"`
	// Conflicts rides a 409 resource_conflict envelope: the tasks/workers that
	// already hold one or more of the file resources this claim declared. The
	// server's check_resources_free fence populates it; a frontier claimer names
	// the holder on skip so a builder learns who owns the seam BEFORE merge (it
	// was silently dropped before df-next-frontier). Empty on every other reason.
	Conflicts []TaskConflict `json:"conflicts"`
	// RailRev is the top-level `rail_rev` a claim / claim_by_id / close 2xx
	// envelope carries when the subject task HAS a parent (omitted otherwise).
	// It is the POST-write ETag of the parent rail — the server's own words:
	// "the fresh baseline the worker carries into its next action". This is the
	// CLIENT-SIDE SOURCE for observed_rail_rev: the client never has to invent a
	// rail digest, it echoes back the one the previous claim/close handed it.
	// Decoded nowhere before wb-bl-go-railrev-claim-plumbing, which is why the
	// rail_changed advisory was dead for automated fleet claims.
	RailRev string `json:"rail_rev"`
}

// TaskConflict is one holder in a resource_conflict envelope: the task + worker
// currently holding some of the file resources a resources-declaring claim
// requested, and which of them overlap. Surfaced verbatim on skip.
//
// THE WIRE KEY IS `doc_id`, NOT `task`. Measured against guerrilla:
//
//	{"ok":false,"reason":"resource_conflict",
//	 "conflicts":[{"worker":"build-lane-j","doc_id":"task-4b338…","resources":["internal/cli/run.go"]}]}
//
// api/lib/barkpark/tasks/claim.ex builds each conflict as
// `%{doc_id: did, worker: …, resources: …}` and has never sent `task`. This
// struct declared ONLY `json:"task"`, so Task was empty on every real response
// and holderText rendered a leading blank where the holder's row id belongs —
// the one token a builder needs to go ask the holder. The repo's own fixtures
// spelled it `"task"`, so the suite was green against a body the server does
// not send.
//
// Both keys are declared: DocID is what the server sends, Task is kept so a
// hand-written fixture or an older/other emitter using that spelling still
// decodes. Read them through HolderID, never directly.
type TaskConflict struct {
	DocID     string   `json:"doc_id"`
	Task      string   `json:"task"`
	Worker    string   `json:"worker"`
	Resources []string `json:"resources"`
}

// HolderID is the conflicting row's id, preferring the wire spelling the server
// actually sends (`doc_id`) and falling back to the legacy `task` key. Every
// renderer must go through this — reading .Task directly is what produced the
// blank holder.
func (c TaskConflict) HolderID() string {
	if c.DocID != "" {
		return c.DocID
	}
	return c.Task
}

// TaskNotice is one advisory rail-awareness notice a claim/close 2xx envelope
// may carry (top-level "notices":[…], omitted when empty). Two shapes ride the
// one struct — blocked_while_claimed ({type, task_id, blockers}) fires when a
// blocker lands on a task you hold; rail_changed ({type, parent_id, rail_rev})
// fires when the parent rail you observed moved. Advisory only: they never fail
// the request, and a consumer that ignores them loses nothing but the heads-up.
type TaskNotice struct {
	// omitempty matters on the MARSHAL side: the frontier claim's machine JSON
	// re-serializes notices (axi-b1), and a rail_changed notice must not ship
	// `"task_id":"","blockers":null` noise — the AXI nil-key-omission law.
	// Decoding is unaffected.
	Type     string   `json:"type"`
	TaskID   string   `json:"task_id,omitempty"`
	Blockers []string `json:"blockers,omitempty"`
	ParentID string   `json:"parent_id,omitempty"`
	RailRev  string   `json:"rail_rev,omitempty"`
}

// taskPost POSTs a JSON payload to a FLAT /v1/tasks path. The task routes are
// plugin-mounted at the host's TOP-LEVEL /v1 scope (auth: :token_root in
// plugins/tasks.ex) — NOT under the /w/:workspace/p/:project prefix scopedURL
// builds; tenancy comes from the bearer token. An ok:false envelope surfaces
// the server's reason string VERBATIM as the error.
func (c *Client) taskPost(path string, payload map[string]interface{}) (*taskEnvelope, error) {
	return c.taskPostWith(path, payload, nil)
}

// taskPostWith is taskPost plus extra request headers (nil = none). Only the
// close door (closeHeaders) and the claim / pulse doors (leaseHeaders) pass
// any; every other /v1/tasks write is byte-identical to before.
func (c *Client) taskPostWith(path string, payload map[string]interface{}, headers map[string]string) (*taskEnvelope, error) {
	env, status, err := c.taskPostRawWith(path, payload, headers)
	if err != nil {
		return nil, err
	}
	if !env.OK {
		reason := env.Reason
		if reason == "" {
			reason = fmt.Sprintf("task endpoint error %d", status)
		}
		return nil, fmt.Errorf("%s", reason)
	}
	return env, nil
}

// taskPostRaw is taskPost's transport core: it POSTs the payload and decodes the
// envelope REGARDLESS of ok, returning the HTTP status alongside so a caller that
// needs the ok:false detail (reason + conflicts on a 409) can inspect it instead
// of collapsing it into an opaque error string. A non-nil error signals a
// transport/decode failure ONLY — a business rejection (ok:false) rides the
// returned envelope, never the error. taskPost wraps this for the common
// reason-as-error contract every other /v1/tasks caller relies on.
func (c *Client) taskPostRaw(path string, payload map[string]interface{}) (*taskEnvelope, int, error) {
	return c.taskPostRawWith(path, payload, nil)
}

func (c *Client) taskPostRawWith(path string, payload map[string]interface{}, headers map[string]string) (*taskEnvelope, int, error) {
	body, err := json.Marshal(payload)
	if err != nil {
		return nil, 0, err
	}

	req, err := http.NewRequest("POST", c.flatURL(path), bytes.NewReader(body))
	if err != nil {
		return nil, 0, err
	}
	req.Header.Set("Content-Type", "application/json")
	if c.token != "" {
		req.Header.Set("Authorization", "Bearer "+c.token)
	}
	for k, v := range headers {
		req.Header.Set(k, v)
	}

	resp, err := c.client.Do(req)
	if err != nil {
		return nil, 0, err
	}
	defer resp.Body.Close()

	var env taskEnvelope
	if err := json.NewDecoder(resp.Body).Decode(&env); err != nil {
		// Not the envelope (proxy error page, empty body) — fall back to the
		// HTTP status so the caller still sees something actionable.
		return nil, resp.StatusCode, fmt.Errorf("task endpoint error %d", resp.StatusCode)
	}
	return &env, resp.StatusCode, nil
}

// TaskClaim claims a task by doc id for workerID via the targeted
// POST /v1/tasks/:doc_id/claim ({"worker_id": …}). On success it returns the
// claim's fencing epoch (content.claim.epoch on the returned doc) — the token
// TaskClose must echo back as observed_epoch.
func (c *Client) TaskClaim(docID, workerID string) (int, error) {
	epoch, _, _, err := c.TaskClaimN(docID, workerID)
	return epoch, err
}

// TaskClaimN is TaskClaim plus the envelope's advisory rail-awareness notices
// (blocked_while_claimed / rail_changed, nil when the server sent none) AND the
// server's help[] next-command templates (charter D18, nil when the server sent
// none). Callers that want to surface the heads-up (the task board's status
// strip, the desk TUI, the cmux hook) use this; TaskClaim stays the epoch-only
// convenience for callers that don't.
func (c *Client) TaskClaimN(docID, workerID string) (int, []TaskNotice, []string, error) {
	epoch, notices, help, _, err := c.TaskClaimObservedN(docID, workerID, "")
	return epoch, notices, help, err
}

// claimPayload is the ONE builder for a claim request body, so the omission rule
// lives in one place: observed_rail_rev and resources are sent ONLY when
// non-empty. An empty value keeps the marshalled body BYTE-IDENTICAL to the bare
// {"worker_id":…} claim every caller sent before — the advisory is opt-in, and a
// client with no rail baseline yet must not start sending "" (the server's
// add_rail_changed_notice guard requires `observed != ""`, but a client that
// ships an empty key has changed the wire for every unrelated consumer).
func claimPayload(workerID string, resources []string, observedRailRev string) map[string]interface{} {
	payload := map[string]interface{}{"worker_id": workerID}
	if len(resources) > 0 {
		payload["resources"] = resources
	}
	if observedRailRev != "" {
		payload["observed_rail_rev"] = observedRailRev
	}
	return payload
}

// TaskClaimObservedN is TaskClaimN plus the rail-awareness ROUND TRIP: it sends
// observedRailRev (the rail_rev this client last saw for the task's parent rail,
// "" when it has none) and returns the envelope's fresh `rail_rev` as the fifth
// value, so the caller can carry it into its NEXT claim in the same rail.
//
// That round trip is the whole fix: the server fires the rail_changed advisory
// only when a claim SUPPLIES observed_rail_rev
// (tasks_controller.ex add_rail_changed_notice/5), and no Go caller ever did.
// Measured against guerrilla 2026-09-18 — with the key the envelope carries
// notices:[{"type":"rail_changed","parent_id":…,"rail_rev":…}]; without it,
// notices is null.
func (c *Client) TaskClaimObservedN(docID, workerID, observedRailRev string) (int, []TaskNotice, []string, string, error) {
	env, err := c.taskPostWith("/v1/tasks/"+url.PathEscape(docID)+"/claim",
		claimPayload(workerID, nil, observedRailRev), c.leaseHeaders())
	if err != nil {
		return 0, nil, nil, "", err
	}
	var doc struct {
		Claim struct {
			Epoch int `json:"epoch"`
		} `json:"claim"`
	}
	if err := json.Unmarshal(env.Doc, &doc); err != nil || doc.Claim.Epoch <= 0 {
		return 0, nil, nil, "", fmt.Errorf("claim %s: server returned no fencing epoch", docID)
	}
	return doc.Claim.Epoch, env.Notices, env.Help, env.RailRev, nil
}

// TaskClaimOutcome is the full result of a resources-declaring claim: on a
// WON claim OK is true and Epoch carries the fencing token; on a LOST race or a
// file fence OK is false and Reason names why ("not_ready" / "already_claimed" /
// "resource_conflict"), with Conflicts naming the holder(s) on a resource
// conflict. It lets the frontier loop branch on the reason and skip-and-retry
// instead of aborting on the first opaque error.
type TaskClaimOutcome struct {
	OK        bool
	Reason    string
	Epoch     int
	Notices   []TaskNotice
	Help      []string
	Conflicts []TaskConflict
	// RailRev is the envelope's fresh parent-rail ETag (empty when the task is
	// parentless or the claim was rejected). Feed it back as the next claim's
	// observedRailRev to arm the rail_changed advisory for the rail.
	RailRev string
}

// TaskClaimResources claims docID for workerID and DECLARES the file resources
// the task will touch, so the server's check_resources_free fence can reject a
// claim whose files are already held by another worker (409 resource_conflict +
// holders). resources is the task's sorted file-scope key set. Unlike TaskClaim/
// TaskClaimN it does NOT collapse a business rejection into an error: a lost race
// or a file fence rides the returned outcome (OK=false + Reason + Conflicts) so
// the frontier claim loop can skip to the next non-colliding pick. A non-nil
// error means a transport/decode failure OR — matching TaskClaimN's fencing
// discipline — a WON claim (ok:true) that carried no positive epoch, which stays
// a HARD failure because proceeding with epoch 0 defeats the CAS fencing. An
// empty resources slice sends no resources key (byte-identical to a bare claim),
// so the server fence is a no-op — the caller opts into the fence by declaring.
func (c *Client) TaskClaimResources(docID, workerID string, resources []string) (TaskClaimOutcome, error) {
	return c.TaskClaimResourcesObserved(docID, workerID, resources, "")
}

// TaskClaimResourcesObserved is TaskClaimResources plus the rail-awareness round
// trip (see TaskClaimObservedN): it sends observedRailRev when non-empty and
// reports the envelope's fresh rail_rev on the outcome. An empty observedRailRev
// leaves the request byte-identical to TaskClaimResources.
func (c *Client) TaskClaimResourcesObserved(docID, workerID string, resources []string, observedRailRev string) (TaskClaimOutcome, error) {
	payload := claimPayload(workerID, resources, observedRailRev)
	env, _, err := c.taskPostRawWith("/v1/tasks/"+url.PathEscape(docID)+"/claim", payload, c.leaseHeaders())
	if err != nil {
		return TaskClaimOutcome{}, err
	}
	if !env.OK {
		reason := env.Reason
		if reason == "" {
			reason = "claim_rejected"
		}
		return TaskClaimOutcome{OK: false, Reason: reason, Conflicts: env.Conflicts, Notices: env.Notices, Help: env.Help}, nil
	}
	var doc struct {
		Claim struct {
			Epoch int `json:"epoch"`
		} `json:"claim"`
	}
	if err := json.Unmarshal(env.Doc, &doc); err != nil || doc.Claim.Epoch <= 0 {
		return TaskClaimOutcome{}, fmt.Errorf("claim %s: server returned no fencing epoch", docID)
	}
	return TaskClaimOutcome{OK: true, Epoch: doc.Claim.Epoch, Notices: env.Notices, Help: env.Help, RailRev: env.RailRev}, nil
}

// TaskClose closes a claimed task via POST /v1/tasks/:doc_id/close. The server
// fences on observed_epoch (the epoch the worker saw at claim time — a
// mismatch returns reason "fenced_off"); lifecycle lands on "done" (the server
// default, sent explicitly).
func (c *Client) TaskClose(docID, workerID string, observedEpoch int) error {
	_, _, err := c.TaskCloseN(docID, workerID, observedEpoch)
	return err
}

// TaskCloseN is TaskClose plus the envelope's advisory rail-awareness notices
// AND the server's help[] next-command templates (both nil when the server sent
// none) — the advisory-aware twin the board/desk-TUI use so a clean close can
// still flag a blocker that landed on a sibling and point at the next task. On a
// fenced 409 the reason rides the error (fenced_off / doc_changed_since_claim);
// notices and help only accompany a 2xx.
// TaskCloseRevN is TaskCloseN plus an observed_rev strict-CAS guard. When a
// task's brief legitimately changed since claim — e.g. the worker marked its
// own acceptance criteria met — the server's work-digest fence
// (doc_changed_since_claim) rejects a plain close; passing the freshly-observed
// rev is the sanctioned bypass (Tasks.close/3 :observed_rev). The worker match
// still prevents theft.
func (c *Client) TaskCloseRevN(docID, workerID string, observedEpoch int, observedRev string) ([]TaskNotice, []string, error) {
	env, err := c.taskPostWith("/v1/tasks/"+url.PathEscape(docID)+"/close",
		map[string]interface{}{
			"worker_id":        workerID,
			"observed_epoch":   observedEpoch,
			"observed_rev":     observedRev,
			"lifecycle_status": "done",
		}, c.closeHeaders())
	if err != nil {
		return nil, nil, err
	}
	return env.Notices, env.Help, nil
}

func (c *Client) TaskCloseN(docID, workerID string, observedEpoch int) ([]TaskNotice, []string, error) {
	env, err := c.taskPostWith("/v1/tasks/"+url.PathEscape(docID)+"/close",
		map[string]interface{}{
			"worker_id":        workerID,
			"observed_epoch":   observedEpoch,
			"lifecycle_status": "done",
		}, c.closeHeaders())
	if err != nil {
		return nil, nil, err
	}
	return env.Notices, env.Help, nil
}

// Session header names on the close door — the SAME names bp's manifest path
// sends (internal/cli: sessionHeader, sessionDocHeader). Server readers:
// TasksController.session_id/2 and BarkparkWeb.SessionAutolog.
const (
	SessionKeyHeader = "X-Barkpark-Session"
	SessionDocHeader = "X-Barkpark-Session-Doc"
)

// closeHeaders is what a close sends beyond auth (task-e4cbf4cd9f672c33):
// the secret session key, so the server stamps claim.closed_session and the
// task.close event's session like it does for `bp task close`; and the
// session-doc slug, so SessionAutolog appends `task-closed` to the bound
// session. Either is omitted when empty; nil when both are.
func (c *Client) closeHeaders() map[string]string {
	if c.sessionKey == "" && c.sessionDoc == "" {
		return nil
	}
	h := map[string]string{}
	if c.sessionKey != "" {
		h[SessionKeyHeader] = c.sessionKey
	}
	if c.sessionDoc != "" {
		h[SessionDocHeader] = c.sessionDoc
	}
	return h
}

// leaseHeaders is what a claim or a pulse sends beyond auth
// (task-9af836a40731b63a): the secret session key ONLY. The server derives
// claim.session (+ session_origin on a fresh claim) and the event's session
// from it — attribution, never a fence (Barkpark.Tasks.SessionId). The
// session-DOC header stays off: the server auto-logs only close and publish
// (BarkparkWeb.SessionAutolog), so on these doors it would be inert. nil when
// no key is configured, keeping a keyless claim / pulse byte-identical.
func (c *Client) leaseHeaders() map[string]string {
	if c.sessionKey == "" {
		return nil
	}
	return map[string]string{SessionKeyHeader: c.sessionKey}
}

// TaskPulse writes the claim's now-line AND renews the lease in one atomic
// server write via POST /v1/tasks/:doc_id/pulse ({"worker_id","now"}).
//
// It is NOT a claim. Three differences matter to every caller:
//
//   - It is HOLDER-ONLY. There is no epoch argument and no fence — pulse IS the
//     renewal — but a lost lease (reaped, released, closed, or held by someone
//     else) comes back as a 409 whose reason taskPost surfaces VERBATIM
//     ("not_holder"), never as a silent re-claim. A claim in that same
//     situation would take the row BACK; a pulse refuses.
//   - It keeps `work_digest` untouched, so the close-side work-digest fence
//     still catches a brief edited under the claim.
//   - It emits a `task.pulse` mutation_event, so the heartbeat is VISIBLE on
//     boards and the events feed — a bare re-claim is not.
//
// Like TaskClaimN it returns the claim epoch the server wrote. Pulse BUMPS the
// epoch (Tasks.Pulse.apply_pulse: current_epoch + 1), exactly like a renew, so
// the returned value — not the one the caller last held — is the token a later
// close must echo as observed_epoch. A 2xx that carries no positive epoch is a
// HARD failure for the same reason it is on a claim: proceeding with epoch 0
// defeats the CAS fencing.
//
// now is the required now-line (the server caps it at 500 bytes; a longer one
// is a 400, not a truncation, so callers bound it themselves).
func (c *Client) TaskPulse(docID, workerID, now string) (int, []string, error) {
	env, err := c.taskPostWith("/v1/tasks/"+url.PathEscape(docID)+"/pulse",
		map[string]interface{}{"worker_id": workerID, "now": now}, c.leaseHeaders())
	if err != nil {
		return 0, nil, err
	}
	var doc struct {
		Claim struct {
			Epoch int `json:"epoch"`
		} `json:"claim"`
	}
	if err := json.Unmarshal(env.Doc, &doc); err != nil || doc.Claim.Epoch <= 0 {
		return 0, nil, fmt.Errorf("pulse %s: server returned no fencing epoch", docID)
	}
	return doc.Claim.Epoch, env.Help, nil
}

// TaskRelabel adds and/or removes content.labels on a task via
// POST /v1/tasks/:doc_id/labels ({"add": […], "remove": […]}). The server
// (tasks_controller.relabel → Tasks.relabel_by_id) is advisory-locked +
// CAS-on-rev; a lost race comes back as an ok:false envelope whose reason
// string taskPost surfaces VERBATIM as the error (409 conflict). Either list
// may be empty/nil — a nil marshals to null, which the server's
// Params.string_list normalises to []. Used by the board's `t` verb to apply
// a derived tag suggestion.
func (c *Client) TaskRelabel(docID string, add, remove []string) error {
	_, err := c.taskPost("/v1/tasks/"+url.PathEscape(docID)+"/labels",
		map[string]interface{}{
			"add":    add,
			"remove": remove,
		})
	return err
}

// TaskReadback is what the store handed back on a second read: the task's
// content, plus the two fields that say WHICH ROW answered.
//
// Status and DocID are not decoration. GET /v1/tasks/:doc_id falls back to the
// `drafts.` twin when no published row exists for the id
// (tasks_controller.ex find_task_by_doc_id), so an id the caller believes names
// a board row can be answered by a draft the board never shows. The server has
// always sent both fields (Params.render_doc emits `doc_id` and `status`); the
// CLI simply threw them away, which made the read-back unable to name the row
// it read.
type TaskReadback struct {
	// Content is `doc.content` VERBATIM. It is returned raw rather than decoded
	// here because the criteria decode (with the server's exact tolerance
	// contract) belongs to internal/taskboard, which owns that shape.
	Content json.RawMessage
	// Status is the document's publish state — "published" for a board row.
	Status string
	// DocID is the id the SERVER matched, which is NOT necessarily the id that
	// was asked for: a draft-only row answers as "drafts.<id>".
	DocID string
	// LifecycleStatus is `doc.lifecycle_status` — the SEAL. `bp task close`
	// writes it, so a close receipt that does not read it is asserting the seal
	// it asked for rather than the one the store took.
	LifecycleStatus string
	// Claim is `doc.claim` VERBATIM. It is a SEPARATE field rather than part of
	// Content because the server moves it out: render_doc emits
	// `content: Map.delete(content, "claim")` and surfaces the claim at the top
	// level, so anything reading content for a claim (a pulse's now-line, for
	// one) finds nothing there. Raw, because the claim/pulse decode with its
	// tolerance contract belongs to internal/taskboard.
	Claim json.RawMessage
}

// IsDraft reports whether the row that answered is a draft rather than a
// published board row. Both signals are honoured because either one alone is
// enough to mean "the board will not show this": the `drafts.` doc_id prefix
// and a status that is not "published". An EMPTY status is not treated as a
// draft — an absent field is unknown, not a verdict.
func (r TaskReadback) IsDraft() bool {
	if strings.HasPrefix(r.DocID, "drafts.") {
		return true
	}
	return r.Status != "" && r.Status != "published"
}

// TaskGetContent RE-READS one task via GET /v1/tasks/:doc_id and returns its
// `doc.content` object plus the identity of the row that answered (the flat,
// token-scoped task route — tenancy rides the bearer token, exactly like the
// claim/close/stamp POSTs above).
//
// It exists for the PDS success-claim law (charter PDS-D359/PDS-D361): a ledger
// writer may not report a write it never read back. `bp task stamp` POSTs and
// then calls this to ask the STORE what it now holds, so a write dropped by a
// transport ceiling, a second door, or a bad minute on the box cannot be
// reported as a success.
//
// An ok:false envelope surfaces the server's reason string VERBATIM as the
// error; a non-200 carries the status. Both are honest read failures — the
// caller must NOT read them as "the write landed".
func (c *Client) TaskGetContent(docID string) (TaskReadback, error) {
	raw, status, err := c.taskGetRaw(docID, "")
	if err != nil {
		return TaskReadback{}, err
	}
	// A doc_id that exists in more than one dataset makes the BARE route
	// refuse 409 ambiguous_dataset. The write that this read is checking was
	// already addressed by dataset (`bp task stamp/close/pulse -d <ds>` sends
	// ?dataset=), so the read-back must name the same one or it reports a
	// landed write as NOT STORED — and tells the operator to write again.
	// Retry ONLY on the 409, and only with the dataset the caller resolved, so
	// every non-ambiguous row keeps today's bare-route behaviour byte for byte
	// (including the server-side `drafts.` fallback that route performs).
	if status == http.StatusConflict && c.Dataset != "" {
		if raw2, status2, err2 := c.taskGetRaw(docID, c.Dataset); err2 == nil && status2 == http.StatusOK {
			raw, status = raw2, status2
		}
	}
	if status != http.StatusOK {
		return TaskReadback{}, fmt.Errorf("task read-back %s: status %d", docID, status)
	}
	var env struct {
		OK     bool   `json:"ok"`
		Reason string `json:"reason"`
		Doc    struct {
			Content         json.RawMessage `json:"content"`
			Status          string          `json:"status"`
			DocID           string          `json:"doc_id"`
			LifecycleStatus string          `json:"lifecycle_status"`
			Claim           json.RawMessage `json:"claim"`
		} `json:"doc"`
	}
	if err := json.Unmarshal(raw, &env); err != nil {
		return TaskReadback{}, fmt.Errorf("task read-back %s: %w", docID, err)
	}
	if !env.OK {
		reason := env.Reason
		if reason == "" {
			reason = "task read-back returned ok:false with no reason"
		}
		return TaskReadback{}, fmt.Errorf("%s", reason)
	}
	if len(bytes.TrimSpace(env.Doc.Content)) == 0 {
		return TaskReadback{}, fmt.Errorf("task read-back %s: envelope carried no doc.content", docID)
	}
	return TaskReadback{
		Content:         env.Doc.Content,
		Status:          env.Doc.Status,
		DocID:           env.Doc.DocID,
		LifecycleStatus: env.Doc.LifecycleStatus,
		Claim:           env.Doc.Claim,
	}, nil
}

// taskGetRaw performs one GET /v1/tasks/:doc_id, optionally naming a dataset,
// and hands back the body with its status. An empty dataset sends the BARE
// route, byte-identical to the request this read-back has always made.
func (c *Client) taskGetRaw(docID, dataset string) ([]byte, int, error) {
	endpoint := c.flatURL("/v1/tasks/" + url.PathEscape(docID))
	if dataset != "" {
		endpoint += "?dataset=" + url.QueryEscape(dataset)
	}
	resp, err := c.authGet(endpoint)
	if err != nil {
		return nil, 0, err
	}
	defer resp.Body.Close()
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 32<<20))
	if err != nil {
		return nil, resp.StatusCode, fmt.Errorf("task read-back %s: %w", docID, err)
	}
	return raw, resp.StatusCode, nil
}

// GraphNode is one node of a GET /v1/graph/:id response — the id ↔ doc_id join
// the edge endpoints need. In the published path `id` is a UUID and `doc_id`
// the slug; in the drafts path both are the slug. Only the two fields the
// frontier fold reads are decoded.
type GraphNode struct {
	ID    string `json:"id"`
	DocID string `json:"doc_id"`
}

// GraphEdgeWire is one edge of a GET /v1/graph/:id response. `from_id`/`to_id`
// are in the node id-space (UUIDs on the published path, slugs on drafts); the
// caller resolves them to doc_ids via the node list.
type GraphEdgeWire struct {
	FromID string `json:"from_id"`
	ToID   string `json:"to_id"`
	Kind   string `json:"kind"`
}

// GraphResult is the decoded subset of a GET /v1/graph/:id envelope.
type GraphResult struct {
	OK    bool            `json:"ok"`
	Root  string          `json:"root"`
	Nodes []GraphNode     `json:"nodes"`
	Edges []GraphEdgeWire `json:"edges"`
}

// GraphShow fetches the content graph rooted at id via GET /v1/graph/:id — a
// token-gated, NOT path-scoped endpoint (it lives under /v1 directly, its scope
// derived from the token + the dataset query param, like ListWorkspaces). It
// requests the `drafts` perspective (tasks live as drafts, the same view the
// board reads), `direction=both`, and `kinds=blocks` so only dependency edges
// come back. Used by `bp task frontier` to enrich the dispatch frontier with
// REAL cross-root block edges (df-graph-crossdep) — the fetch happens here,
// OUTSIDE the pure taskboard.Frontier model.
func (c *Client) GraphShow(id string) (*GraphResult, error) {
	path := "/v1/graph/" + url.PathEscape(id) +
		"?drafts=true&direction=both&kinds=blocks"
	if c.Dataset != "" {
		path += "&dataset=" + url.QueryEscape(c.Dataset)
	}
	u := c.flatURL(path)
	resp, err := c.authGet(u)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		raw, _ := io.ReadAll(io.LimitReader(resp.Body, 64*1024))
		return nil, fmt.Errorf("graph.show %s error %d: %s", id, resp.StatusCode, string(raw))
	}
	var out GraphResult
	if err := json.NewDecoder(resp.Body).Decode(&out); err != nil {
		return nil, err
	}
	return &out, nil
}

// ListWorkspaces fetches the workspaces the bearer token is a member of via
// GET /api/workspaces. This is a token-gated, NOT path-scoped, endpoint — it
// lives under /api directly, not under /w/:ws/p/:project.
// tenancyPost POSTs {"name": …} to a flat /api tenancy path and decodes the
// 201 body into out. The server derives the slug from the name and seeds the
// child defaults itself (workspace → Default project + production dataset;
// project → production dataset). Non-201 surfaces the body verbatim — the
// 422 changeset reason (duplicate/invalid slug) is the useful part.
func (c *Client) tenancyPost(path, name string, out interface{}) error {
	body, err := json.Marshal(map[string]string{"name": name})
	if err != nil {
		return err
	}

	req, err := http.NewRequest("POST", c.flatURL(path), bytes.NewReader(body))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/json")
	if c.token != "" {
		req.Header.Set("Authorization", "Bearer "+c.token)
	}

	resp, err := c.client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusCreated {
		raw, _ := io.ReadAll(io.LimitReader(resp.Body, 64*1024))
		return fmt.Errorf("create error %d: %s", resp.StatusCode, string(raw))
	}
	return json.NewDecoder(resp.Body).Decode(out)
}

// CreateWorkspace creates a workspace from a display name
// (POST /api/workspaces). The caller's token becomes its owner-member.
func (c *Client) CreateWorkspace(name string) (WorkspaceInfo, error) {
	var out struct {
		Workspace WorkspaceInfo `json:"workspace"`
	}
	err := c.tenancyPost("/api/workspaces", name, &out)
	return out.Workspace, err
}

// CreateProject creates a project under a workspace the caller is a member of
// (POST /api/workspaces/:slug/projects).
func (c *Client) CreateProject(workspaceSlug, name string) (ProjectInfo, error) {
	var out struct {
		Project ProjectInfo `json:"project"`
	}
	err := c.tenancyPost("/api/workspaces/"+url.PathEscape(workspaceSlug)+"/projects", name, &out)
	return out.Project, err
}

func (c *Client) ListWorkspaces() ([]WorkspaceInfo, error) {
	resp, err := c.authGet(c.flatURL("/api/workspaces"))
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()

	body, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, fmt.Errorf("list workspaces: %w", err)
	}
	if resp.StatusCode != http.StatusOK {
		return nil, humanAPIError(resp.StatusCode, body)
	}

	var result struct {
		Workspaces []WorkspaceInfo `json:"workspaces"`
	}
	if err := json.Unmarshal(body, &result); err != nil {
		return nil, fmt.Errorf("parse workspaces: %w", err)
	}
	return result.Workspaces, nil
}

// ListProjects fetches the projects under a workspace via
// GET /api/workspaces/:workspace_slug/projects. A non-member (or unknown slug)
// returns 404, which surfaces here as an error.
func (c *Client) ListProjects(workspaceSlug string) ([]ProjectInfo, error) {
	resp, err := c.authGet(c.flatURL("/api/workspaces/" + url.PathEscape(workspaceSlug) + "/projects"))
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()

	body, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, fmt.Errorf("list projects: %w", err)
	}
	if resp.StatusCode != http.StatusOK {
		return nil, humanAPIError(resp.StatusCode, body)
	}

	var result struct {
		Workspace WorkspaceInfo `json:"workspace"`
		Projects  []ProjectInfo `json:"projects"`
	}
	if err := json.Unmarshal(body, &result); err != nil {
		return nil, fmt.Errorf("parse projects: %w", err)
	}
	return result.Projects, nil
}
