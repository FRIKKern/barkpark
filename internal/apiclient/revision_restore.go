package apiclient

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"net/url"
)

// RestoreRevision writes one revision's title and content back onto its
// document (POST /v1/data/revision/:dataset/:id/restore). The server lands
// it as the document's DRAFT, so the published copy is untouched until a
// publish. typeName is required: the server refuses a revision whose type
// differs (404, "revision not found"). It sends no ifRevisionID fence, so it
// overwrites whatever the draft holds now, as the desk's History pane does.
func (c *Client) RestoreRevision(typeName, revisionID string) error {
	endpoint := c.scopedURL("/v1/data/revision/" + c.Dataset + "/" + url.PathEscape(revisionID) + "/restore")
	body, err := json.Marshal(map[string]string{"type": typeName})
	if err != nil {
		return err
	}

	req, err := http.NewRequest("POST", endpoint, bytes.NewReader(body))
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

	if resp.StatusCode != http.StatusOK {
		respBody, _ := io.ReadAll(io.LimitReader(resp.Body, 64*1024))
		return humanAPIError(resp.StatusCode, respBody)
	}
	return nil
}
