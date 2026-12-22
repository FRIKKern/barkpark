package cli

// publish_review.go lets a person or a script publish a stored draft.
//
// The server publishes a stored draft only when the request carries a signed
// review of exactly that draft and exactly that published version
// (docs/contracts/publish-approval.md). Without one it answers 428. So
// `bp doc publish` and `bp doc schedule` do this:
//
//   - At a terminal: fetch the review, print every difference, ask, and send
//     the review back on a yes. On a no, no publish request is sent.
//   - In a script: nothing is approved on the caller's behalf. `--review`
//     prints the review, and `--confirm-review <file|->` sends it back. The
//     signed review travels in a file or on stdin, never as an argument.
//
// --yes does not approve a publication. It answers the production question and
// nothing else. A review that no longer matches (409) is never replaced by a
// new one here: the reader has not seen what the new one says.
//
// A server from before the review has no such endpoint. A 404 there sends the
// publish on as before. That cannot weaken the rule, because a server that has
// the rule answers a publish without a review with 428.

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"regexp"
	"strings"

	"github.com/FRIKKern/barkpark/internal/docdiff"
	"github.com/FRIKKern/barkpark/internal/manifest"
	"github.com/modelcontextprotocol/go-sdk/mcp"
)

const docScheduleCommandID = "doc.schedule"

// maxReviewBytes bounds the review file: it holds two whole documents.
const maxReviewBytes = 64 << 20

// needsPublishReview reports whether cmd publishes a stored draft, now or
// later. A server that one day declares these flags itself takes them over.
func needsPublishReview(cmd manifest.Command) bool {
	return (cmd.ID == docPublishCommandID || cmd.ID == docScheduleCommandID) &&
		!commandDeclaresFlag(cmd, "review") && !commandDeclaresFlag(cmd, "confirm-review")
}

// publishReviewOpts are the two flags. confirm is a path, or "-" for stdin.
type publishReviewOpts struct {
	show    bool
	confirm string
}

// extractPublishReviewFlags takes --review and --confirm-review out of tail,
// because the server's command table does not declare them.
func extractPublishReviewFlags(tail []string) (publishReviewOpts, []string, error) {
	var o publishReviewOpts
	kept := make([]string, 0, len(tail))
	for i := 0; i < len(tail); {
		key, inline, hasInline := splitFlagToken(tail[i])
		switch {
		case key == "--review" && !hasInline:
			o.show = true
			i++
		case key == "--confirm-review":
			v, next, err := flagValue(tail, i, inline, hasInline, key)
			if err != nil || v == "" {
				return o, nil, errors.New("--confirm-review needs the file that --review wrote, or - for stdin")
			}
			o.confirm, i = v, next
		default:
			kept = append(kept, tail[i])
			i++
		}
	}
	if o.show && o.confirm != "" {
		return o, nil, errors.New("use --review to read the change, then --confirm-review to publish it, not both in one call")
	}
	return o, kept, nil
}

// publishReview is the server's review of one publication.
type publishReview struct {
	ID     string `json:"id"`
	Type   string `json:"type"`
	Review string `json:"review"`

	before, result map[string]any
	first          bool // never published before
}

func parsePublishReview(raw []byte) (*publishReview, error) {
	var r publishReview
	if err := json.Unmarshal(raw, &r); err != nil {
		return nil, errors.New("it is not JSON")
	}
	doc, err := docdiff.Decode(raw)
	if err != nil {
		return nil, errors.New("it is not a JSON object")
	}
	before, hasBefore := doc["before"]
	r.before, _ = before.(map[string]any)
	r.result, _ = doc["result"].(map[string]any)
	r.first = hasBefore && before == nil
	if r.Review == "" || r.ID == "" || r.Type == "" || r.result == nil || !(r.first || r.before != nil) {
		return nil, errors.New("it is not a publish review: it must have id, type, review, before and result")
	}
	return &r, nil
}

// publishTarget is what one publish or schedule command names.
type publishTarget struct {
	cmd     manifest.Command
	typ, id string
	words   []string // the caller's command, with the scope they named
}

func publishTargetOf(g globals, cmd manifest.Command, tail []string) (publishTarget, bool) {
	pos, _, err := splitArgs(cmd, tail)
	if err != nil {
		return publishTarget{}, false
	}
	args, err := bindArgs(cmd, pos)
	if err != nil {
		return publishTarget{}, false
	}
	t := publishTarget{cmd: cmd, typ: args["type"], id: strings.TrimPrefix(args["id"], draftIDPrefix)}
	t.words = append([]string{cmd.Noun, cmd.Verb}, tail...)
	// A pasted command must reach the same document, so the scope goes with it.
	// The token never does.
	for _, f := range []struct{ flag, value string }{
		{"--server", g.server}, {"--workspace", g.workspace}, {"--project", g.project}, {"--dataset", g.dataset},
	} {
		if f.value != "" {
			t.words = append(t.words, f.flag, f.value)
		}
	}
	if g.yes {
		t.words = append(t.words, "--yes")
	}
	return t, t.typ != "" && t.id != ""
}

// done is what did not happen when the server refused.
func (t publishTarget) done() string {
	if t.cmd.ID == docScheduleCommandID {
		return "scheduled"
	}
	return "published"
}

var plainWord = regexp.MustCompile(`^[A-Za-z0-9_./:@%+-]+$`)

// command is the caller's own command, ready to paste, with extra added.
func (t publishTarget) command(extra string) string {
	words := []string{"bp"}
	for _, w := range t.words {
		if !plainWord.MatchString(w) {
			w = shQuote(w)
		}
		words = append(words, w)
	}
	if extra != "" {
		words = append(words, extra)
	}
	return strings.Join(words, " ")
}

// refusalHint says what to do about the two refusals the review can meet. The
// server's own hints are written for somebody building a publish dialog.
func (t publishTarget) refusalHint(code string) string {
	switch code {
	case "publish_approval_required":
		return fmt.Sprintf("Nothing was %s. Somebody must read the change and confirm it first, and --yes does not do that. At a terminal, run `%s`. In a script, use two steps: `%s`, read the file, then `%s`.",
			t.done(), t.command(""), t.command("--review -o json > review.json"), t.command("--confirm-review review.json"))
	case "publish_review_stale":
		return fmt.Sprintf("Nothing was %s. The document changed after the review was made, or the review is more than 30 minutes old. Read a new review and decide again: `%s`. bp never does that for you.",
			t.done(), t.command("--review"))
	}
	return ""
}

// publishRefusalHint is the same advice for a command that has no review of its
// own, such as `bp doc mutate` or `bp seed --publish`.
func publishRefusalHint(code string) string {
	switch code {
	case "publish_approval_required":
		return "The server publishes a stored draft only after somebody has read the change and confirmed it; --yes does not do that. Publish each document with `bp doc publish <type> <id>`, which shows the change and asks, or in a script with `bp doc publish <type> <id> --review -o json > review.json` and then `--confirm-review review.json`."
	case "publish_review_stale":
		return "The document changed after the review was made, or the review is more than 30 minutes old. Read a new review and decide again: `bp doc publish <type> <id> --review`."
	}
	return ""
}

// publishReviewRequest is the review request for the same document in the same
// scope: the publish request's own URL and credentials on the review route.
func publishReviewRequest(req *manifestRequest, t publishTarget) (string, map[string]string, []byte, error) {
	from := "/v1/data/mutate/"
	if t.cmd.ID == docScheduleCommandID {
		from = "/v1/data/schedules/"
	}
	if strings.Count(req.url, from) != 1 {
		return "", nil, nil, fmt.Errorf("cannot tell the review address from %s", req.url)
	}
	headers := map[string]string{"Content-Type": "application/json"}
	for k, v := range req.headers {
		// The key belongs to the publish. A review is a read.
		if !strings.EqualFold(k, "Idempotency-Key") {
			headers[k] = v
		}
	}
	body, err := json.Marshal(map[string]string{"id": t.id, "type": t.typ})
	return strings.Replace(req.url, from, "/v1/data/publish-review/", 1), headers, body, err
}

// fetchPublishReview asks for the review. supported is false when the server
// has no review for this: an older server, or a document with no draft. The
// server answers both with the same plain 404. A 404 that names something else,
// such as a workspace that does not exist, is an answer to show.
func fetchPublishReview(req *manifestRequest, t publishTarget) (raw []byte, supported bool, status int, err error) {
	u, headers, body, err := publishReviewRequest(req, t)
	if err != nil {
		return nil, false, 0, err
	}
	status, raw, err = doRequest("POST", u, headers, body)
	if err != nil {
		return nil, false, 0, err
	}
	return raw, !noReviewHere(status, raw), status, nil
}

func noReviewHere(status int, raw []byte) bool {
	if status != 404 {
		return status == 405
	}
	var env struct {
		Error struct {
			Message string `json:"message"`
		} `json:"error"`
	}
	return json.Unmarshal(raw, &env) != nil || env.Error.Message == "" || env.Error.Message == "document not found"
}

// readFetchedReview reads the server's review and checks it is for t.
func readFetchedReview(raw []byte, t publishTarget) (*publishReview, error) {
	r, err := parsePublishReview(raw)
	if err != nil {
		return nil, err
	}
	if r.Type != t.typ || strings.TrimPrefix(r.ID, draftIDPrefix) != t.id {
		return nil, fmt.Errorf("it is for %s %s", docdiff.Visible(r.Type), docdiff.Visible(r.ID))
	}
	return r, nil
}

// attachPublishApproval puts the confirmed review on the publish request.
func attachPublishApproval(req *manifestRequest, t publishTarget, review string) error {
	body, err := docdiff.Decode(req.body)
	if err != nil {
		return err
	}
	op := body
	if t.cmd.ID == docPublishCommandID {
		muts, _ := body["mutations"].([]any)
		if len(muts) == 1 {
			m, _ := muts[0].(map[string]any)
			op, _ = m["publish"].(map[string]any)
		} else {
			op = nil
		}
	}
	if op == nil {
		return errors.New("the publish request does not have the expected form")
	}
	op["publishApproval"] = map[string]any{"review": review, "confirm": true}
	req.body, err = json.Marshal(body)
	return err
}

// publishReviewStdin is the stdin --confirm-review reads (a test seam).
var publishReviewStdin io.Reader = os.Stdin

// readConfirmedReview reads the file --review wrote and checks it is for this
// document, so a mixed-up file is named before anything is sent.
func readConfirmedReview(path string, t publishTarget) (*publishReview, error) {
	var in io.Reader = publishReviewStdin
	name := "the review on stdin"
	if path != "-" {
		f, err := os.Open(path)
		if err != nil {
			return nil, fmt.Errorf("cannot read the review: %v", err)
		}
		defer f.Close()
		in, name = f, path
	}
	raw, err := io.ReadAll(io.LimitReader(in, maxReviewBytes+1))
	if err != nil {
		return nil, fmt.Errorf("cannot read %s: %v", name, err)
	}
	if len(raw) > maxReviewBytes {
		return nil, fmt.Errorf("%s is too large to be a review", name)
	}
	r, err := parsePublishReview(raw)
	if err != nil {
		return nil, fmt.Errorf("cannot use %s: %v. Write one with `%s`", name, err, t.command("--review -o json > review.json"))
	}
	if r.Type != t.typ || strings.TrimPrefix(r.ID, draftIDPrefix) != t.id {
		return nil, fmt.Errorf("%s is for %s %s, not for %s %s", name, docdiff.Visible(r.Type), docdiff.Visible(r.ID), t.typ, t.id)
	}
	return r, nil
}

// changes is every difference between the published version and the result.
// The fields print by their own names. A `title` inside the content keeps its
// prefix, because the document's title is a field of its own.
func (r *publishReview) changes() []docdiff.Change {
	changes := docdiff.DiffExact(r.before, r.result)
	out := make([]docdiff.Change, 0, len(changes))
	for _, c := range changes {
		if c.Path == "content" && (c.Kind == docdiff.Added || c.Kind == docdiff.Removed) {
			// A whole content on one side only: name each field in it.
			b, _ := c.Before.(map[string]any)
			a, _ := c.After.(map[string]any)
			if fields := docdiff.DiffExact(b, a); len(fields) > 0 {
				for _, f := range fields {
					f.Path = shortContentPath("content." + f.Path)
					out = append(out, f)
				}
				continue
			}
		}
		c.Path = shortContentPath(c.Path)
		out = append(out, c)
	}
	return out
}

// shortContentPath drops the "content." in front of a field, except where the
// short name would be taken for one of the document's own two: title, content.
func shortContentPath(path string) string {
	rest, ok := strings.CutPrefix(path, "content.")
	if !ok {
		return path
	}
	if name := rest[:len(rest)-len(strings.TrimLeft(rest, "abcdefghijklmnopqrstuvwxyz"))]; name == "title" || name == "content" {
		if after := rest[len(name):]; after == "" || after[0] == '.' || after[0] == '[' {
			return path
		}
	}
	return rest
}

// lines is the review as a person reads it.
func (r *publishReview) lines(t publishTarget, color bool) []string {
	lines := []string{fmt.Sprintf("%s %s: what changes for readers", docdiff.Visible(t.typ), docdiff.Visible(t.id))}
	if r.first {
		lines = append(lines, "never published before: every field is new")
	}
	changes := r.changes()
	for _, row := range docdiff.RenderExact(changes) {
		line := row.Format()
		if c := docDiffColors[row.Sign]; c != "" && color {
			line = c + line + "\x1b[0m"
		}
		lines = append(lines, line)
	}
	if len(changes) == 0 {
		return append(lines, "nothing: the draft and the published version are the same")
	}
	return append(lines, docdiff.Summary(changes),
		"This is the whole draft, including changes other people made in it.")
}

// showPublishReview is `--review`: it prints the review and publishes nothing.
func showPublishReview(out *writer, req *manifestRequest, t publishTarget) int {
	raw, supported, status, err := fetchPublishReview(req, t)
	if err != nil {
		return useError(out, "request_failed", "the review could not be fetched: "+err.Error(), exitGeneric)
	}
	if !supported {
		return useError(out, "not_found", fmt.Sprintf("there is no review to show: %s %s has no draft, or this server is from before reviews. `bp doc diff %s %s` compares the draft with the published version.",
			t.typ, t.id, t.typ, t.id), exitNotFound)
	}
	if status < 200 || status >= 300 {
		ae := classifyError(status, raw)
		renderError(out, ae)
		return ae.exit
	}
	r, err := readFetchedReview(raw, t)
	if err != nil {
		return useError(out, "failed", "the server's review could not be read: "+err.Error(), exitServer)
	}
	// The two commands have different default outputs. Here the reader decides:
	// text for a terminal, the review itself for a pipe or a file.
	as := out.output
	if !out.outputExplicit {
		if as = "table"; !out.isTTY {
			as = "json"
		}
	}
	switch as {
	case "json":
		out.renderRaw(raw)
	case "yaml":
		v, err := docdiff.Decode(raw)
		if err != nil {
			return useError(out, "failed", "the server's review could not be read: "+err.Error(), exitServer)
		}
		out.renderYAML(v)
	default:
		for _, l := range r.lines(t, out.color) {
			out.outf("%s", l)
		}
		out.outf("")
		out.outf("Nothing was %s. To go on, run `%s`.", t.done(), t.command(""))
	}
	return exitOK
}

// canAskAboutPublish reports whether a person is there to read the change and
// answer. Asking for json or yaml means a program reads the answer. A command
// that is json by default (doc schedule) still asks a person.
func canAskAboutPublish(out *writer) bool {
	return !(out.outputExplicit && out.machineOut()) && destroyStdinIsTTY(destroyStdin)
}

// confirmPublishReview is the terminal path. handled means the caller returns
// code without sending. When it is false and confirmed is true, req carries the
// review the person said yes to. Both false: this server has no review.
func confirmPublishReview(out *writer, req *manifestRequest, t publishTarget, server string) (confirmed bool, code int, handled bool) {
	raw, supported, status, err := fetchPublishReview(req, t)
	if err != nil {
		return false, useError(out, "request_failed", "the review could not be fetched, so nothing was "+t.done()+": "+err.Error(), exitGeneric), true
	}
	if !supported {
		return false, exitOK, false
	}
	if status < 200 || status >= 300 {
		ae := classifyError(status, raw)
		renderError(out, ae)
		return false, ae.exit, true
	}
	r, err := readFetchedReview(raw, t)
	if err != nil {
		return false, useError(out, "failed", "the server's review could not be read, so nothing was "+t.done()+": "+err.Error(), exitServer), true
	}
	for _, l := range r.lines(t, out.color) {
		out.errf("%s", l)
	}
	server = docdiff.Visible(server)
	question := "Publish exactly this to " + server + "?"
	if t.cmd.ID == docScheduleCommandID {
		question = "Schedule exactly this on " + server + "?"
	}
	fmt.Fprintf(out.stderr, "\n%s [y/N] ", question)
	line, _ := bufio.NewReader(destroyStdin).ReadString('\n')
	if a := strings.ToLower(strings.TrimSpace(line)); a != "y" && a != "yes" {
		out.errf("not %s: nothing was sent.", t.done())
		return false, exitUsage, true
	}
	if err := attachPublishApproval(req, t, r.Review); err != nil {
		return false, useError(out, "failed", "nothing was "+t.done()+": "+err.Error(), exitGeneric), true
	}
	return true, exitOK, false
}

func publishReviewHelpLines(cmd manifest.Command) []string {
	verb := "publish"
	if cmd.ID == docScheduleCommandID {
		verb = "schedule"
	}
	return []string{
		"review:",
		"  At a terminal, bp shows every difference and asks before it " + verb + "s. In a script:",
		"  --review                    print the change and stop; -o json has the signed review",
		"  --confirm-review <file|->   " + verb + " exactly what that review shows",
		"  --yes does not confirm a review. A review lasts 30 minutes and stops counting when",
		"  the draft or the published version changes.",
	}
}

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
