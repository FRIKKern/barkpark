package cli

// doc_groq_cmd.go is `bp doc groq`: a GROQ read over a dataset. The manifest
// verb took the query as one shell argument and printed JSON only. This
// built-in sends the same GET the manifest verb built (?query=, plus --params
// and --perspective when given, on the manifest's path), and adds a query
// file or stdin, a table for a list of objects, and --watch over the listen
// stream. -o json and -o yaml render through renderSuccess, as before. A query
// too long for a URL goes as a POST with a JSON body, as @sanity/client sends it.

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/url"
	"os"
	"os/signal"
	"sort"
	"strings"
	"time"

	"github.com/FRIKKern/barkpark/internal/apiclient"
	"github.com/FRIKKern/barkpark/internal/manifest"
	"github.com/mattn/go-runewidth"
)

const (
	docGroqMaxQueryBytes = 32_753 // the GROQ read's own cap on a query
	// docGroqMaxGetTarget is the most a GET's request target (path plus
	// encoded query string) may hold: past it the server's request-line cap
	// (api/config/runtime.exs) answers 414 with an empty body.
	docGroqMaxGetTarget = 32_753
	docGroqMaxTableRows = 1000
)

var (
	docGroqStdin io.Reader = os.Stdin
	// docGroqWatchGap is the least time between two runs under --watch.
	docGroqWatchGap = time.Second
	// docGroqWatchContext ends --watch: Ctrl-C in a terminal, a cancel in a test.
	docGroqWatchContext = func() (context.Context, context.CancelFunc) {
		return signal.NotifyContext(context.Background(), os.Interrupt)
	}
)

var docGroqScopedPrefix = "/w/:workspace_slug/p/:project_slug"

// docGroqCommand is the manifest's doc.groq, so the URL is composed and the
// json/yaml answer rendered by the same code the manifest verb used.
var docGroqCommand = manifest.Command{
	ID: "doc.groq", Noun: "doc", Verb: "groq", AuthTier: "none", DefaultOutput: "json",
	HTTP:         manifest.HTTP{Method: "GET", PathTemplate: "/v1/data/groq/:dataset"},
	ScopedPrefix: &docGroqScopedPrefix,
}

// docGroqRequest is the read as it goes out: the manifest's GET, or the POST
// docGroqPost builds, with its JSON body. explain says it asked for the plan.
type docGroqRequest struct {
	cmd     manifest.Command
	url     string
	body    []byte
	explain bool
}

func printDocGroqHelp(out *writer) {
	out.outf("usage: bp doc groq <query> | - | --query-file <path>")
	out.outf("                   [--params <json>] [--perspective published|drafts|raw] [--explain] [--watch] [-o json|table|yaml]")
	out.outf("")
	out.outf("Runs a GROQ query over the dataset, as Sanity's query API answers it.")
	out.outf("The query is the argument, the file --query-file names, or stdin when the")
	out.outf("argument is -. A file or stdin may hold up to 32,753 bytes. A query too")
	out.outf("long for a URL is sent as a POST, as Sanity's client sends it.")
	out.outf("")
	out.outf("-o json (the default) prints the result as JSON. -o table prints a result")
	out.outf("that is a list of objects as a table: a column per key, nested values as")
	out.outf("compact JSON, lines cut to the terminal width, at most the first 1,000 rows.")
	out.outf("Any other result prints as JSON.")
	out.outf("")
	out.outf("--explain asks the server how it plans each top-level *[...] read: the")
	out.outf("filter, whether SQL keeps exactly the matches (exact), narrows them and the")
	out.outf("filter is checked again in memory (narrowed), or narrows nothing (memory).")
	out.outf("-o json and -o yaml print the whole answer with its explain list; -o table")
	out.outf("prints the result, then one plan line per read on stderr.")
	out.outf("")
	out.outf("flags:")
	out.outf("  --query-file <path>  read the query from a file")
	out.outf("  --params <json>      the query's parameters as one JSON object, e.g. '{\"slug\":\"intro\"}'")
	out.outf("  --perspective <p>    published (the server's default), drafts or raw")
	out.outf("  --explain            ask for the server's plan of each top-level *[...] read")
	out.outf("  --watch              keep listening and run the query again after each change")
	out.outf("                       to what it matches, at most once a second, until Ctrl-C")
	out.outf("")
	out.outf("examples:")
	out.outf("  bp doc groq '*[_type == \"post\"]{_id, title}' -o table")
	out.outf("  bp doc groq --query-file posts.groq --watch")
	out.outf("  echo '*[_type == \"post\"][0]' | bp doc groq -")
}

type docGroqArgs struct {
	query, queryFile, params, perspective string
	fromStdin, watch, explain             bool
}

func parseDocGroqArgs(tail []string) (docGroqArgs, error) {
	var a docGroqArgs
	var pos []string
	for i := 0; i < len(tail); {
		key, inline, hasInline := splitFlagToken(tail[i])
		var dst *string
		switch key {
		case "--":
			pos = append(pos, tail[i+1:]...)
			i = len(tail)
			continue
		case "--watch":
			if hasInline {
				return a, fmt.Errorf("flag --watch takes no value")
			}
			a.watch = true
			i++
			continue
		case "--explain":
			if hasInline {
				return a, fmt.Errorf("flag --explain takes no value")
			}
			a.explain = true
			i++
			continue
		case "--query-file":
			dst = &a.queryFile
		case "--params":
			dst = &a.params
		case "--perspective":
			dst = &a.perspective
		default:
			if strings.HasPrefix(key, "-") && key != "-" {
				return a, fmt.Errorf("unknown flag %s", key)
			}
			pos = append(pos, tail[i])
			i++
			continue
		}
		v, ni, err := flagValue(tail, i, inline, hasInline, key)
		if err != nil {
			return a, err
		}
		if strings.TrimSpace(v) == "" {
			return a, fmt.Errorf("flag %s needs a value", key)
		}
		*dst, i = v, ni
	}
	switch {
	case len(pos) > 1:
		return a, fmt.Errorf("give the query as one argument (quote it), or use --query-file")
	case len(pos) == 1 && a.queryFile != "":
		return a, fmt.Errorf("give the query once: as the argument or with --query-file, not both")
	case len(pos) == 0 && a.queryFile == "":
		return a, fmt.Errorf("name the query: an argument, - for stdin, or --query-file <path>")
	case len(pos) == 1 && pos[0] == "-":
		a.fromStdin = true
	case len(pos) == 1:
		a.query = pos[0]
	}
	return a, nil
}

// docGroqReadQuery returns the query from the argument, the file or stdin.
// A file or stdin is read up to the read's cap and refused past it.
func docGroqReadQuery(a docGroqArgs) (string, error) {
	if !a.fromStdin && a.queryFile == "" {
		return a.query, nil
	}
	r, src := docGroqStdin, "stdin"
	if a.queryFile != "" && a.queryFile != "-" {
		f, err := os.Open(a.queryFile)
		if err != nil {
			return "", fmt.Errorf("cannot read the query file: %v", err)
		}
		defer f.Close()
		r, src = f, a.queryFile
	}
	b, err := io.ReadAll(io.LimitReader(r, docGroqMaxQueryBytes+1))
	if err != nil {
		return "", fmt.Errorf("cannot read the query from %s: %v", src, err)
	}
	if len(b) > docGroqMaxQueryBytes {
		return "", fmt.Errorf("the query in %s is longer than %d bytes, the most a GROQ read takes", src, docGroqMaxQueryBytes)
	}
	q := strings.TrimSpace(string(b))
	if q == "" {
		return "", fmt.Errorf("%s holds no query", src)
	}
	return q, nil
}

// runDocGroq is `bp doc groq`.
func runDocGroq(out *writer, g globals, ctx manifest.Context, tail []string) int {
	if g.help {
		printDocGroqHelp(out)
		return exitOK
	}
	out.resolveOutputForCommand(g, docGroqCommand.DefaultOutput)
	a, err := parseDocGroqArgs(tail)
	if err != nil {
		return usageErrf(out, func() { printDocGroqHelp(out) }, "doc groq: %v", err)
	}
	query, err := docGroqReadQuery(a)
	if err != nil {
		return usageErrf(out, nil, "doc groq: %v", err)
	}
	req, err := docGroqBuildRequest(ctx, a, query)
	if err != nil {
		return usageErrf(out, nil, "doc groq: %v", err)
	}
	if g.dryRun {
		return dryRun(out, req.cmd, req.url, docGroqHeaders(ctx, req), req.body)
	}
	if a.watch {
		return docGroqWatch(out, ctx, a, query, req)
	}
	return docGroqRun(out, ctx, req)
}

// docGroqBuildRequest is the GET the manifest verb sent, or the POST when that
// GET's request target would pass the server's request-line cap.
func docGroqBuildRequest(ctx manifest.Context, a docGroqArgs, query string) (docGroqRequest, error) {
	base, err := (&manifest.Manifest{}).BuildURL(docGroqCommand, ctx, nil)
	if err != nil {
		return docGroqRequest{}, err
	}
	q := url.Values{"query": {query}}
	if a.params != "" {
		q.Set("params", a.params)
	}
	if a.perspective != "" {
		q.Set("perspective", a.perspective)
	}
	if a.explain {
		q.Set("explain", "true")
	}
	u := base + "?" + q.Encode()
	if pu, err := url.Parse(u); err != nil || len(pu.RequestURI()) <= docGroqMaxGetTarget {
		return docGroqRequest{cmd: docGroqCommand, url: u, explain: a.explain}, nil
	}
	return docGroqPost(ctx, a, query)
}

// docGroqPost is the same read as Sanity's POST: the dated query route, which
// is mounted only under the workspace and project prefix, with {query,
// params, perspective, explain} as JSON. --params goes as its text; the server decodes
// it as it does on a GET and refuses what is not one object.
func docGroqPost(ctx manifest.Context, a docGroqArgs, query string) (docGroqRequest, error) {
	cmd := docGroqCommand
	cmd.AuthTier = "scoped_read"
	cmd.HTTP = manifest.HTTP{Method: "POST", PathTemplate: "/v2025-02-19/data/query/:dataset"}
	u, err := (&manifest.Manifest{}).BuildURL(cmd, ctx, nil)
	if err != nil {
		return docGroqRequest{}, err
	}
	body := map[string]any{"query": query}
	if a.params != "" {
		body["params"] = a.params
	}
	if a.perspective != "" {
		body["perspective"] = a.perspective
	}
	if a.explain {
		body["explain"] = true
	}
	b, err := json.Marshal(body)
	if err != nil {
		return docGroqRequest{}, err
	}
	return docGroqRequest{cmd: cmd, url: u, body: b, explain: a.explain}, nil
}

// docGroqHeaders is the credential, plus the body's type when there is one.
func docGroqHeaders(ctx manifest.Context, req docGroqRequest) map[string]string {
	headers := map[string]string{}
	for k, v := range ctxAuthHeaders(ctx) {
		headers[k] = v
	}
	if req.body != nil {
		headers["Content-Type"] = "application/json"
	}
	return headers
}

// docGroqRun sends the read once and prints the answer.
func docGroqRun(out *writer, ctx manifest.Context, req docGroqRequest) int {
	headers := docGroqHeaders(ctx, req)
	out.credentialSent = headers["Authorization"] != ""
	status, body, err := doRequest(req.cmd.HTTP.Method, req.url, headers, req.body)
	if err != nil {
		return useError(out, "request_failed", fmt.Sprintf("doc groq: the request failed: %v", err), exitGeneric)
	}
	if status < 200 || status >= 300 {
		ae := classifyError(status, body)
		ae.credentialSent = out.credentialSent
		renderError(out, ae)
		return ae.exit
	}
	if out.output == "table" {
		payload := unwrapResult(body)
		if !docGroqTable(out, payload) {
			out.renderRaw(payload)
		}
		if req.explain {
			docGroqPlanLines(out, body)
		}
		return exitOK
	}
	if req.explain && docGroqWholeAnswer(out, body) {
		return exitOK
	}
	renderSuccess(out, docGroqCommand, body)
	if req.explain {
		docGroqPlanLines(out, body)
	}
	return exitOK
}

// docGroqTable prints a list of objects as a table and reports true, or
// prints nothing and reports false for any other result.
func docGroqTable(out *writer, payload []byte) bool {
	var v any
	if json.Unmarshal(payload, &v) != nil {
		return false
	}
	rows, ok := v.([]any)
	if !ok {
		return false
	}
	for _, r := range rows {
		if _, ok := r.(map[string]any); !ok {
			return false
		}
	}
	if len(rows) == 0 {
		out.outf("(no rows)")
		return true
	}
	left := 0
	if len(rows) > docGroqMaxTableRows {
		left, rows = len(rows)-docGroqMaxTableRows, rows[:docGroqMaxTableRows]
	}
	// pickColumns leads with the identity keys and hides the other _ keys;
	// a GROQ projection names its keys on purpose, so those come back last.
	cols := pickColumns(rows, nil)
	seen := map[string]bool{}
	for _, c := range cols {
		seen[c] = true
	}
	var rest []string
	for _, r := range rows {
		for k := range r.(map[string]any) {
			if !seen[k] {
				seen[k] = true
				rest = append(rest, k)
			}
		}
	}
	sort.Strings(rest)
	cols = append(cols, rest...)
	if len(cols) == 0 {
		return false
	}

	widths := make([]int, len(cols))
	for i, c := range cols {
		widths[i] = runewidth.StringWidth(c)
	}
	cells := make([][]string, len(rows))
	for n, r := range rows {
		obj := r.(map[string]any)
		cells[n] = make([]string, len(cols))
		for i, c := range cols {
			s := truncateCell(cellString(obj[c]), cellMaxRunes)
			cells[n][i] = s
			if w := runewidth.StringWidth(s); w > widths[i] {
				widths[i] = w
			}
		}
	}
	termW := out.terminalWidth()
	line := func(c []string) {
		s := joinCols(c, widths)
		if termW > 0 {
			s = truncateCell(s, termW)
		}
		out.outf("%s", s)
	}
	line(cols)
	sep := make([]string, len(cols))
	for i := range cols {
		sep[i] = strings.Repeat("-", widths[i])
	}
	line(sep)
	for _, c := range cells {
		line(c)
	}
	if left > 0 {
		out.errf("%d more rows left out: the table draws the first %d; -o json prints them all", left, docGroqMaxTableRows)
	}
	return true
}

// docGroqWatch runs the read, then keeps the listen stream open on the same
// query and runs it again after each change, folding a burst into one run.
func docGroqWatch(out *writer, ctx manifest.Context, a docGroqArgs, query string, req docGroqRequest) int {
	opts := apiclient.ListenOptions{Query: query}
	if a.params != "" {
		if err := json.Unmarshal([]byte(a.params), &opts.Params); err != nil || opts.Params == nil {
			return usageErrf(out, nil, "doc groq: --params must be one JSON object, e.g. '{\"slug\":\"intro\"}'")
		}
	}
	if listenPerspectives[a.perspective] {
		opts.Perspective = a.perspective
	}
	client := apiclient.New(apiclient.Config{
		BaseURL: ctx.Server, Token: ctx.Token,
		Workspace: ctx.Workspace, Project: ctx.Project, Dataset: ctx.Dataset,
	})
	watchCtx, stop := docGroqWatchContext()
	defer stop()

	if code := docGroqRun(out, ctx, req); code != exitOK {
		return code
	}
	changed := make(chan struct{}, 1)
	done := make(chan error, 1)
	go func() {
		done <- client.ListenWith(watchCtx, opts, func(event, _ string) error {
			if event == "mutation" {
				select {
				case changed <- struct{}{}:
				default:
				}
			}
			return nil
		}, nil)
	}()
	if out.isTTY {
		out.errf("watching for changes — Ctrl-C to stop")
	}
	last := time.Now()
	for {
		select {
		case <-watchCtx.Done():
			<-done
			return exitOK
		case err := <-done:
			if err == nil || watchCtx.Err() != nil {
				return exitOK
			}
			out.errf("doc groq --watch: %v", err)
			var refused *apiclient.ListenRefusedError
			if errors.As(err, &refused) {
				return classifyError(refused.Status, refused.Body).exit
			}
			return exitGeneric
		case <-changed:
			if wait := docGroqWatchGap - time.Since(last); wait > 0 {
				select {
				case <-watchCtx.Done():
					continue
				case <-time.After(wait):
				}
			}
			select { // a change that came while waiting is part of this run
			case <-changed:
			default:
			}
			last = time.Now()
			if out.isTTY {
				out.errf("— changed, ran again at %s", last.Format("15:04:05"))
			}
			// A failed run is printed and the watch goes on.
			_ = docGroqRun(out, ctx, req)
		}
	}
}
