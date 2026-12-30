package cli

// publish_review_mcp.go is the publish review (publish_review.go) for MCP tools.

import (
	"bytes"
	"errors"
	"fmt"

	"github.com/FRIKKern/barkpark/internal/manifest"
	"github.com/modelcontextprotocol/go-sdk/mcp"
)

// ── MCP ──────────────────────────────────────────────────────────────────────

// addPublishReviewProperties gives the publish tools the same two steps. The
// signed review is an argument here: a tool call has no shell history.
func addPublishReviewProperties(cmd manifest.Command, schema map[string]any) {
	props, ok := schema["properties"].(map[string]any)
	if !ok || !needsPublishReview(cmd) {
		return
	}
	props["review"] = map[string]any{"type": "boolean",
		"description": "Step 1. Return the full change (before and result) and a signed review. Nothing is published."}
	props["confirm_review"] = map[string]any{"type": "string",
		"description": "Step 2. The `review` string from step 1, once the change has been shown to the publisher and they said yes. It lasts 30 minutes."}
	props["over_published"] = map[string]any{"type": "string",
		"description": "With review. The published version is newer than the draft (`draft_behind_published`), and the publisher wants the draft anyway: the `publishedRevision` of the refusal. Show the publisher the newer text in `before`."}
}

// mcpPublish runs a publish or schedule tool call.
func mcpPublish(g globals, ctx manifest.Context, m *manifest.Manifest, cmd manifest.Command, tail []string, args map[string]any) *mcp.CallToolResult {
	show := isTruthy(args["review"])
	confirm, isText := args["confirm_review"].(string)
	if args["confirm_review"] != nil && !isText {
		return mcpArgError(errors.New("confirm_review must be the `review` text from step 1"))
	}
	if show && confirm != "" {
		return mcpArgError(errors.New("pass review to read the change, then confirm_review to publish it, not both"))
	}
	req, derr := buildManifestRequest(agentViewGlobals(g, cmd), ctx, m, cmd, tail, false)
	if derr != nil {
		return mcpRunFor(0, nil, derr, true)
	}
	t, ok := publishTargetOf(g, cmd, tail)
	if !ok {
		return mcpArgError(errors.New("type and id are required"))
	}
	over, isText := args["over_published"].(string)
	if args["over_published"] != nil && (!isText || !show) {
		return mcpArgError(errors.New("over_published is the publishedRevision of a refusal, and goes with review: true"))
	}
	t = t.replacing(over)
	if show {
		raw, supported, status, err := fetchPublishReview(req, t)
		if err == nil && !supported {
			return mcpTextError(fmt.Sprintf("no review: %s %s has no draft, or this server is from before reviews (then call this tool without review)", t.typ, t.id))
		}
		if err != nil || status < 200 || status >= 300 {
			return mcpRunFor(status, raw, err, false)
		}
		if _, err := readFetchedReview(raw, t); err != nil {
			return mcpTextError("the server's review could not be read, so there is nothing to confirm: " + err.Error())
		}
		// Every other tool result is cut at this size. Half a change must never
		// be what somebody says yes to.
		if len(raw) > mcpToolResultMaxBytes {
			return mcpTextError(fmt.Sprintf("the change is too large to show here (%d bytes, the limit is %d), and a review is never cut. The publisher can read all of it and publish at a terminal with: %s",
				len(raw), mcpToolResultMaxBytes, t.command("")))
		}
		return &mcp.CallToolResult{Content: []mcp.Content{&mcp.TextContent{Text: string(raw)}}}
	}
	if confirm != "" {
		if err := attachPublishApproval(req, t, confirm); err != nil {
			return mcpTextError("nothing was " + t.done() + ": " + err.Error())
		}
	}
	status, body, _, err := sendManifestRequest(req)
	if err == nil {
		switch classifyError(status, body).code {
		case "publish_approval_required":
			return mcpTextError(fmt.Sprintf("%s\nNothing was %s. Call this tool with review: true, show the change to the publisher, and on a yes call it again with confirm_review.", bytes.TrimSpace(body), t.done()))
		case "publish_review_stale":
			return mcpTextError(fmt.Sprintf("%s\nNothing was %s. The document changed after the review was made, or the review is more than 30 minutes old. Get a new review and ask the publisher again; do not confirm it for them.", bytes.TrimSpace(body), t.done()))
		}
	}
	return mcpRunFor(status, body, err, true)
}
