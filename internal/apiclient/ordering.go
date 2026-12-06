package apiclient

import (
	"encoding/json"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"strconv"
	"strings"
)

// Ordering is one sort key of a desk list: a desk node's `orderings` or a
// schema's `desk.orderings` entry, {"field": f, "direction": "asc"|"desc"}.
// Studio sorts a type list by these (PaneBuilder.desk_order/3); the terminal
// desk sends the same keys as the query route's ?order=.
type Ordering struct {
	Field     string
	Direction string
}

// orderField is the field grammar the query route's ?order= accepts, plus its
// named system keys. A field outside it would turn the whole read into a 422,
// so it is skipped instead, as Studio skips an entry it cannot use.
var orderField = regexp.MustCompile(`^([a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z0-9_]+)*|_id|_updatedAt|_createdAt)$`)

// ParseOrderings reads a raw orderings list. Not a list (absent, null, another
// shape) → nil, meaning "none declared". A list → a non-nil slice of its usable
// entries (direction defaults to asc; an unknown direction or a missing field
// skips the entry), so a declared-but-empty list stays distinct from absent,
// as in Studio, where the node's list wins over the schema's even when empty.
func ParseOrderings(raw json.RawMessage) []Ordering {
	var entries []map[string]any
	if len(raw) == 0 || json.Unmarshal(raw, &entries) != nil || entries == nil {
		return nil
	}
	out := []Ordering{}
	for _, e := range entries {
		field, _ := e["field"].(string)
		dir := "asc"
		if d, ok := e["direction"]; ok && d != nil {
			dir, _ = d.(string)
		}
		if orderField.MatchString(field) && (dir == "asc" || dir == "desc") {
			out = append(out, Ordering{Field: field, Direction: dir})
		}
	}
	return out
}

// OrderParam renders orderings as the query route's ?order= value
// ("title:asc,price:desc"); no orderings → "".
func OrderParam(orderings []Ordering) string {
	specs := make([]string, 0, len(orderings))
	for _, o := range orderings {
		specs = append(specs, o.Field+":"+o.Direction)
	}
	return strings.Join(specs, ",")
}

// QueryPageOrdered is QueryPage with an explicit ?order= (OrderParam's form).
// An empty order sends no param, so the server keeps its newest-edited default.
func (c *Client) QueryPageOrdered(typeName, filter string, limit int, fields []string, order string) ([]Doc, bool, DocReadOutcome) {
	endpoint := c.scopedURL("/v1/data/query/" + c.Dataset + "/" + url.PathEscape(typeName))
	params := url.Values{}
	if filter != "" {
		params.Set("filter", filter)
	}
	if c.Perspective != "" {
		params.Set("perspective", c.Perspective)
	}
	if limit > 0 {
		params.Set("limit", strconv.Itoa(limit))
	}
	if len(fields) > 0 {
		params.Set("fields", strings.Join(fields, ","))
	}
	if order != "" {
		params.Set("order", order)
	}
	endpoint += "?" + params.Encode()

	resp, err := c.authGet(endpoint)
	if err != nil {
		return nil, false, DocReadUnreachable
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		_, _ = io.ReadAll(io.LimitReader(resp.Body, 64*1024))
		return nil, false, classifyReadStatus(resp.StatusCode)
	}

	var result struct {
		Result struct {
			Documents []Doc `json:"documents"`
			HasMore   bool  `json:"hasMore"`
		} `json:"result"`
		Documents []Doc `json:"documents"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&result); err != nil {
		return nil, false, DocReadUnreachable
	}
	if len(result.Result.Documents) > 0 {
		return result.Result.Documents, result.Result.HasMore, DocReadOK
	}
	return result.Documents, result.Result.HasMore, DocReadOK
}
