package apiclient

import (
	"encoding/json"
	"fmt"
	"io"
	"maps"
	"net/http"
	"net/url"
)

// FieldType enumerates the supported form field types.
type FieldType int

const (
	FieldString FieldType = iota
	FieldSlug
	FieldText
	FieldRichText
	FieldImage
	FieldSelect
	FieldBoolean
	FieldDatetime
	FieldColor
	FieldReference
	FieldArray
	// FieldNumber is a numeric scalar — edited as text in the TUI but
	// validated on commit and saved as a real JSON number (several schema
	// validators, e.g. task.priority's integer 0..4, hard-reject strings).
	FieldNumber
	// FieldRaw marks non-scalar / v2 plugin field types (object, composite,
	// arrayOf, codelist, localizedText): READ-ONLY in the TUI (D12). Before
	// this, parseFieldType's default mapped them to FieldString — an EDITABLE
	// text box over structured data, where one careless enter+save would
	// overwrite a task's claim object with a typed scalar.
	FieldRaw
)

// Field defines a single form field inside a document schema.
type Field struct {
	Name    string
	Title   string
	Type    FieldType
	Options []string
	RefType string
	Rows    int
	// Required mirrors the schema's validation.required — the editor
	// renders Sanity's asterisk marker and a "(required)" hint when empty.
	// Enforcement stays server-side (drafts save with warnings; publish
	// blocks); the marker is the affordance.
	Required bool
	// Pattern mirrors validation.pattern (a regex source) — the editor
	// validates on commit so a violating value never even reaches the
	// server's warning pass.
	Pattern string
	// Group mirrors the schema's field "group" — the editor renders a dim
	// section header when consecutive fields cross a group boundary
	// (Studio renders the same groups as tab bars).
	Group string
	// Kind is the schema's declared type name as sent ("integer", "date", …).
	// Type folds several kinds into one editor widget; Kind keeps the checks
	// that differ between them (integer refuses 2.5, date wants YYYY-MM-DD).
	Kind string
	// SlugSource is the content field a slug is generated from: options.source
	// (or a flat source), "title" when neither names one, as the desk reads it.
	SlugSource string
}

// PreviewSpec names one content field a document-list row surfaces, with an
// optional literal prefix (e.g. {Field: "priority", Prefix: "P"} renders "P1").
type PreviewSpec struct {
	Field  string
	Prefix string
}

// ListPreview is a schema's optional list-row preview declaration — which
// content field renders as the row badge and which as the dimmed meta suffix.
// The zero value (both nil) means no declaration: rows render exactly as
// before. Mirrors the Studio's `list_preview` schema column; the SDK schema
// envelope carries it as `listPreview`.
type ListPreview struct {
	Badge *PreviewSpec
	Meta  *PreviewSpec
}

// Schema defines a document type.
type Schema struct {
	Name       string
	Title      string
	Icon       string
	Visibility string // "public" or "private"
	// Singleton marks a type with exactly one document (Settings, and the
	// structure endpoint's placement rule keys on THIS and never on
	// Visibility). The server has emitted it since task-567f0fb2429086df; it
	// was absent from the decode struct below, and encoding/json drops unknown
	// fields SILENTLY, so it never reached a caller.
	Singleton bool
	// NotAuthorCreatable is desk.authorCreatable: false. Studio shows no "+"
	// and no Duplicate for such a type; a missing key means creatable, so
	// the zero value stays the common case.
	NotAuthorCreatable bool
	Fields             []Field
	ListPreview        ListPreview
	// Orderings is the schema's desk.orderings, the sort of its desk list when
	// the desk node declares none (nil = none declared).
	Orderings []Ordering
}

// LoadSchemas fetches schema definitions for the Client's current scope. It
// returns the parsed schemas; the caller owns the resulting slice (no
// package-global state).
//
// The HTTP timeout follows the Client's configured timeout — callers that need a
// longer budget set Config.Timeout before New.
func (c *Client) LoadSchemas() ([]Schema, error) {
	return c.LoadSchemasFor(c.Workspace, c.Project, c.Dataset)
}

// LoadSchemasFor fetches schema definitions for an explicit workspace/project/
// dataset scope without mutating the Client's own scope. The scope selector uses
// this to probe a prospective scope before committing to it — exactly the
// behaviour the legacy free function loadSchemas(baseURL, token, ws, pr, ds)
// provided.
func (c *Client) LoadSchemasFor(workspace, project, dataset string) ([]Schema, error) {
	// Route through the canonical ScopedURL (client.go) so the scoped-path scheme
	// has one owner and a trailing-slash base is normalized (no doubled "//w/").
	// The explicit workspace/project args are honored instead of c.scopedURL's
	// own scope — this probes a prospective scope without mutating the Client.
	schemasURL := ScopedURL(c.baseURL, workspace, project, "/v1/schemas/"+url.PathEscape(dataset))
	req, err := http.NewRequest("GET", schemasURL, nil)
	if err != nil {
		return nil, fmt.Errorf("fetch schemas: %w", err)
	}
	if c.token != "" {
		req.Header.Set("Authorization", "Bearer "+c.token)
	}

	resp, err := c.client.Do(req)
	if err != nil {
		return nil, fmt.Errorf("fetch schemas: %w", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(io.LimitReader(resp.Body, 64*1024))
		return nil, fmt.Errorf("fetch schemas: %w", humanAPIError(resp.StatusCode, body))
	}

	var result struct {
		Schemas []struct {
			Name       string `json:"name"`
			Title      string `json:"title"`
			Icon       string `json:"icon"`
			Visibility string `json:"visibility"`
			Singleton  bool   `json:"singleton"`
			// listPreview values are either a field-name string or
			// {"field": f, "prefix": p} — kept raw here, shaped by
			// parseListPreview below.
			ListPreview map[string]json.RawMessage `json:"listPreview"`
			// desk.orderings, kept raw and read tolerantly by ParseOrderings.
			Desk struct {
				Orderings       json.RawMessage `json:"orderings"`
				AuthorCreatable *bool           `json:"authorCreatable"`
			} `json:"desk"`
			Fields []struct {
				Name  string `json:"name"`
				Title string `json:"title"`
				Type  string `json:"type"`
				// Options ships two live shapes — a flat ["a","b"] list and
				// the tickets plugin's {"list":["a","b"]} object. Kept raw
				// here; parseOptions accepts either (or degrades to nil) so a
				// single misdeclared field can never fail the whole fetch
				// (same philosophy as Validation below).
				Options json.RawMessage `json:"options,omitempty"`
				Source  json.RawMessage `json:"source,omitempty"`
				RefType string          `json:"refType,omitempty"`
				Rows    int             `json:"rows,omitempty"`
				Group   string          `json:"group,omitempty"`
				// Decode validation per field so one bad shape cannot fail the whole fetch.
				Validation json.RawMessage `json:"validation,omitempty"`
			} `json:"fields"`
		} `json:"schemas"`
	}

	if err := json.NewDecoder(resp.Body).Decode(&result); err != nil {
		return nil, fmt.Errorf("parse schemas: %w", err)
	}

	schemas := make([]Schema, 0, len(result.Schemas))
	for _, as := range result.Schemas {
		s := Schema{
			Name:        as.Name,
			Title:       as.Title,
			Icon:        as.Icon,
			Visibility:  as.Visibility,
			Singleton:   as.Singleton,
			ListPreview: parseListPreview(as.ListPreview),
			Orderings:   ParseOrderings(as.Desk.Orderings),
			NotAuthorCreatable: as.Desk.AuthorCreatable != nil &&
				!*as.Desk.AuthorCreatable,
		}
		for _, af := range as.Fields {
			required, pattern := parseValidation(af.Validation)
			s.Fields = append(s.Fields, Field{
				Name:       af.Name,
				Title:      af.Title,
				Type:       parseFieldType(af.Type),
				Options:    parseOptions(af.Options),
				RefType:    af.RefType,
				Required:   required,
				Pattern:    pattern,
				Group:      af.Group,
				Rows:       af.Rows,
				Kind:       af.Type,
				SlugSource: parseSlugSource(af.Options, af.Source),
			})
		}
		schemas = append(schemas, s)
	}

	return schemas, nil
}

// parseListPreview shapes a schema's raw listPreview map into ListPreview.
// A nil/empty map (no declaration) yields the zero value.
// DeskNode is one node of the server's canonical desk structure
// (GET /v1/structure/:dataset — what Studio renders, host groups + plugin
// desk items). The TUI converts this into its own pane tree; clients on old
// servers fall back to building a desk from raw schemas.
type DeskNode struct {
	ID       string `json:"id,omitempty"`
	Title    string `json:"title,omitempty"`
	Icon     string `json:"icon,omitempty"`
	Type     string `json:"type"`
	TypeName string `json:"typeName,omitempty"`
	// DocID is the document a singleton ("document" node) opens: the desk's
	// declared documentId, or the type name when none was declared.
	DocID string `json:"docId,omitempty"`
	// Filter arrives as EITHER a "field=value" string or a filter-map
	// object ({"status":"draft"}) — the server's tree carries both shapes.
	// FilterString() normalizes; raw keeps the decode tolerant.
	Filter json.RawMessage `json:"filter,omitempty"`
	// Orderings is the list's declared sort ([{"field","direction"}]); raw so
	// a misdeclared entry never fails the tree decode (ParseOrderings reads it).
	Orderings json.RawMessage `json:"orderings,omitempty"`
	Items     []DeskNode      `json:"items,omitempty"`
	Child     *DeskNode       `json:"child,omitempty"`
}

// FilterString renders the node's filter as the TUI's "field=value" form.
// A single-pair map normalizes to "key=value"; a multi-pair map (or any
// shape the simple filter language can't express) returns "" — an
// UNfiltered list is honest, a wrongly-filtered one is not.
func (n DeskNode) FilterString() string {
	if len(n.Filter) == 0 {
		return ""
	}
	var s string
	if json.Unmarshal(n.Filter, &s) == nil {
		return s
	}
	var m map[string]any
	if json.Unmarshal(n.Filter, &m) == nil && len(m) == 1 {
		for k, v := range m {
			if val, ok := scalarString(jsonRaw(v)); ok {
				return k + "=" + val
			}
		}
	}
	return ""
}

// jsonRaw re-encodes a decoded scalar so scalarString can normalize it.
func jsonRaw(v any) json.RawMessage {
	b, _ := json.Marshal(v)
	return b
}

// LoadStructure fetches the canonical desk tree for the client's scope.
// A non-200 (old server without the endpoint) returns an error — callers
// fall back to client-side desk building.
func (c *Client) LoadStructure() (*DeskNode, error) {
	url := c.scopedURL("/v1/structure/" + c.Dataset)
	req, err := http.NewRequest("GET", url, nil)
	if err != nil {
		return nil, err
	}
	if c.token != "" {
		req.Header.Set("Authorization", "Bearer "+c.token)
	}

	resp, err := c.client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(io.LimitReader(resp.Body, 64*1024))
		return nil, fmt.Errorf("structure endpoint: %w", humanAPIError(resp.StatusCode, body))
	}

	var out struct {
		Structure DeskNode `json:"structure"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&out); err != nil {
		return nil, fmt.Errorf("parse structure: %w", err)
	}
	return &out.Structure, nil
}

func parseListPreview(raw map[string]json.RawMessage) ListPreview {
	return ListPreview{
		Badge: parsePreviewSpec(raw["badge"]),
		Meta:  parsePreviewSpec(raw["meta"]),
	}
}

// parsePreviewSpec accepts the two declared spec shapes — a bare field-name
// string or {"field": f, "prefix": p} — and returns nil for anything else
// (absent, empty, or misdeclared specs degrade to "no preview", never an error;
// mirrors the Studio PaneBuilder's permissive read).
func parsePreviewSpec(raw json.RawMessage) *PreviewSpec {
	if len(raw) == 0 {
		return nil
	}
	var field string
	if err := json.Unmarshal(raw, &field); err == nil {
		if field == "" {
			return nil
		}
		return &PreviewSpec{Field: field}
	}
	var spec struct {
		Field  string `json:"field"`
		Prefix string `json:"prefix"`
	}
	if err := json.Unmarshal(raw, &spec); err == nil && spec.Field != "" {
		return &PreviewSpec{Field: spec.Field, Prefix: spec.Prefix}
	}
	return nil
}

// parseOptions decodes a select field's option list from either live shape —
// a flat ["a","b"] array or the tickets plugin's {"list":["a","b"]} object —
// and returns nil for anything else (absent, null, or an unrecognized shape).
// A single misdeclared options value degrades to "no options", never an error
// that fails the whole LoadSchemas fetch: before this, one object-shaped
// options field aborted the entire schema decode, taking down TUI boot, the
// scope switcher, and paper resolution. Mirrors parsePreviewSpec / rawBool
// tolerance.
func parseOptions(raw json.RawMessage) []string {
	if len(raw) == 0 {
		return nil
	}
	var list []string
	if json.Unmarshal(raw, &list) == nil {
		return list
	}
	var obj struct {
		List []string `json:"list"`
	}
	if json.Unmarshal(raw, &obj) == nil && obj.List != nil {
		return obj.List
	}
	return nil
}

// parseSlugSource names the field a slug is generated from, as the desk's
// slug_source_of does: options.source when set, else a flat source; only a
// non-empty string counts, anything else is "title".
func parseSlugSource(options, flat json.RawMessage) string {
	var obj struct {
		Source json.RawMessage `json:"source"`
	}
	src := flat
	if len(options) > 0 && json.Unmarshal(options, &obj) == nil &&
		len(obj.Source) > 0 && string(obj.Source) != "null" {
		src = obj.Source
	}
	if s := rawString(src); s != "" {
		return s
	}
	return "title"
}

// parseValidation preserves the original object form. For lists, mirror
// Content.Validation.rules_at(:error): merge error rules in order, last key wins.
func parseValidation(raw json.RawMessage) (bool, string) {
	if len(raw) == 0 {
		return false, ""
	}
	type rules map[string]json.RawMessage
	var one rules
	if json.Unmarshal(raw, &one) == nil {
		return rawBool(one["required"]), rawString(one["pattern"])
	}
	var list []json.RawMessage
	if json.Unmarshal(raw, &list) != nil {
		return false, ""
	}
	merged := rules{}
	for _, entry := range list {
		var rule rules
		if json.Unmarshal(entry, &rule) != nil {
			continue
		}
		switch rawString(rule["level"]) {
		case "warning", "warn", "info":
			continue
		}
		maps.Copy(merged, rule)
	}
	required := rawBool(merged["required"])
	// The editor only supports positive matches. Leave inverted checks to the server.
	var options rules
	_ = json.Unmarshal(merged["options"], &options)
	if rawBool(merged["invert"]) || rawBool(options["invert"]) {
		return required, ""
	}
	return required, rawString(merged["pattern"])
}

// rawBool / rawString decode a tolerant scalar from a raw validation value —
// absent, null, or mistyped values yield the zero value, never an error.
func rawBool(raw json.RawMessage) bool {
	var b bool
	_ = json.Unmarshal(raw, &b)
	return b
}

func rawString(raw json.RawMessage) string {
	var s string
	_ = json.Unmarshal(raw, &s)
	return s
}

func parseFieldType(s string) FieldType {
	switch s {
	case "string":
		return FieldString
	case "slug":
		return FieldSlug
	case "text":
		return FieldText
	case "richText":
		return FieldRichText
	case "image":
		return FieldImage
	case "select":
		return FieldSelect
	case "boolean":
		return FieldBoolean
	case "datetime":
		return FieldDatetime
	case "color":
		return FieldColor
	case "reference":
		return FieldReference
	case "array":
		return FieldArray
	case "number", "integer", "float":
		return FieldNumber
	case "object", "composite", "arrayOf", "codelist", "localizedText":
		// The v2 / non-scalar types: read-only render, never an editable box.
		return FieldRaw
	default:
		// Unknown-but-scalar types (e.g. a future "number" alias) keep the
		// permissive string-box fallback.
		return FieldString
	}
}
