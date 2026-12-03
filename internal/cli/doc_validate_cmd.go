package cli

// doc_validate_cmd.go is `bp doc validate`: run every stored document's schema
// rules and list what breaks them, as `sanity documents validate` does. It
// reads GET /v1/data/validate/<dataset>, which streams one NDJSON line per
// document with findings and a closing summary line.

import (
	"bufio"
	"bytes"
	"encoding/json"
	"fmt"
	"net/url"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// exitDocValidate is what `bp doc validate` returns when a document breaks an
// error-level rule.
const exitDocValidate = exitGeneric

func printDocValidateHelp(out *writer) {
	out.outf("usage: bp doc validate [--type <t>[,<t>...]] [--perspective drafts|published] [--level error|warning] [-o json]")
	out.outf("")
	out.outf("Runs the schema rules of every document in the dataset, the same rules a")
	out.outf("save runs, and lists each document that breaks one: its errors and")
	out.outf("warnings, each with the field path, the rule code and the message.")
	out.outf("Use it after an import or a schema change. Nothing is written.")
	out.outf("")
	out.outf("flags:")
	out.outf("  --type <t>[,<t>...]  only these types (at most 50)")
	out.outf("  --perspective <p>    drafts or published (default: drafts for an editor, published for a read-only token)")
	out.outf("  --level error        hide warnings (the default, warning, shows both)")
	out.outf("  -o json              {documents: [...], summary: {...}}")
	out.outf("")
	out.outf("A document lists at most 100 findings and says how many more it has. The")
	out.outf("server stops after 50,000 documents and says so; narrow with --type.")
	out.outf("A field the credential may not read reports nothing.")
	out.outf("")
	out.outf("exit codes: 0 when no document breaks an error rule, 1 when one does. A")
	out.outf("refused request exits with that refusal's own code. Use it as a CI check.")
	out.outf("")
	out.outf("example:")
	out.outf("  bp doc validate --type post --level error")
}

type docValidateArgs struct {
	types, perspective, level string
}

func parseDocValidateArgs(tail []string) (docValidateArgs, error) {
	a := docValidateArgs{level: "warning"}
	for i := 0; i < len(tail); {
		key, inline, hasInline := splitFlagToken(tail[i])
		var dst *string
		switch key {
		case "--type":
			dst = &a.types
		case "--perspective":
			dst = &a.perspective
		case "--level":
			dst = &a.level
		default:
			return a, fmt.Errorf("unexpected argument %s", tail[i])
		}
		v, ni, err := flagValue(tail, i, inline, hasInline, key)
		if err != nil {
			return a, err
		}
		if v == "" {
			return a, fmt.Errorf("flag %s needs a value", key)
		}
		*dst, i = v, ni
	}
	if a.level != "error" && a.level != "warning" {
		return a, fmt.Errorf("--level is error or warning, not %q", a.level)
	}
	if a.perspective != "" && a.perspective != "drafts" && a.perspective != "published" {
		return a, fmt.Errorf("--perspective is drafts or published, not %q", a.perspective)
	}
	return a, nil
}

type docValidateFinding struct {
	Path    string `json:"path"`
	Code    string `json:"code"`
	Message string `json:"message"`
}

type docValidateDoc struct {
	ID       string               `json:"_id"`
	Type     string               `json:"_type"`
	Errors   []docValidateFinding `json:"errors"`
	Warnings []docValidateFinding `json:"warnings"`
	Cut      int                  `json:"cut"`
}

// runDocValidate is `bp doc validate`.
func runDocValidate(out *writer, g globals, ctx manifest.Context, tail []string) int {
	if g.help {
		printDocValidateHelp(out)
		return exitOK
	}
	a, err := parseDocValidateArgs(tail)
	if err != nil {
		return usageErrf(out, func() { printDocValidateHelp(out) }, "doc validate: %v", err)
	}
	q := url.Values{}
	if a.types != "" {
		q.Set("type", a.types)
	}
	if a.perspective != "" {
		q.Set("perspective", a.perspective)
	}
	suffix := "/v1/data/validate/" + url.PathEscape(docDiffDataset(ctx))
	if len(q) > 0 {
		suffix += "?" + q.Encode()
	}
	status, body, err := doRequest("GET", ctxScopedURL(ctx, suffix), ctxAuthHeaders(ctx), nil)
	if err != nil {
		return useError(out, "request_failed", fmt.Sprintf("doc validate: the request failed: %v", err), exitGeneric)
	}
	if status < 200 || status >= 300 {
		ae := classifyError(status, body)
		exit := ae.exit
		if exit == exitOK || exit == exitDocValidate {
			exit = exitServer
		}
		return useError(out, ae.code, "doc validate: "+ae.errorMessage(), exit)
	}

	docs, summary, err := parseDocValidateStream(body)
	if err != nil {
		return useError(out, "failed", "doc validate: "+err.Error(), exitServer)
	}
	if a.level == "error" {
		kept := docs[:0]
		for _, d := range docs {
			if len(d.Errors) > 0 {
				d.Warnings = []docValidateFinding{}
				kept = append(kept, d)
			}
		}
		docs = kept
	}
	exit := exitOK
	if n, _ := summary["errors"].(float64); n > 0 {
		exit = exitDocValidate
	}
	if out.emitStructured(map[string]any{"documents": toGeneric(docs), "summary": summary}) {
		return exit
	}
	for _, d := range docs {
		out.outf("%s %s", d.Type, d.ID)
		for _, f := range d.Errors {
			out.outf("  error    %s  %s  %s", f.Path, f.Code, f.Message)
		}
		for _, f := range d.Warnings {
			out.outf("  warning  %s  %s  %s", f.Path, f.Code, f.Message)
		}
		if d.Cut > 0 {
			out.outf("  (%d more not shown)", d.Cut)
		}
	}
	out.outf("checked %v documents: %v with findings, %v errors, %v warnings",
		summary["checked"], summary["failing"], summary["errors"], summary["warnings"])
	if stopped, _ := summary["stopped"].(bool); stopped {
		out.outf("stopped after %v documents; narrow the check with --type", summary["checked"])
	}
	return exit
}

// parseDocValidateStream splits the NDJSON body into document lines and the
// summary line. A body with no summary, or one that says the check broke off,
// is an error: a partial list must never read as a clean dataset.
func parseDocValidateStream(body []byte) ([]docValidateDoc, map[string]any, error) {
	docs := []docValidateDoc{}
	var summary map[string]any
	sc := bufio.NewScanner(bytes.NewReader(body))
	sc.Buffer(make([]byte, 0, 64*1024), len(body)+1)
	for sc.Scan() {
		line := bytes.TrimSpace(sc.Bytes())
		if len(line) == 0 {
			continue
		}
		var probe map[string]any
		if err := json.Unmarshal(line, &probe); err != nil {
			return nil, nil, fmt.Errorf("the server's answer did not parse: %v", err)
		}
		if probe["_barkpark_validate"] == "summary" {
			summary = probe
			continue
		}
		var d docValidateDoc
		if err := json.Unmarshal(line, &d); err != nil {
			return nil, nil, fmt.Errorf("the server's answer did not parse: %v", err)
		}
		docs = append(docs, d)
	}
	if err := sc.Err(); err != nil {
		return nil, nil, fmt.Errorf("the server's answer did not parse: %v", err)
	}
	if summary == nil {
		return nil, nil, fmt.Errorf("the server's answer ended before its summary; the list is incomplete")
	}
	if inc, _ := summary["incomplete"].(bool); inc {
		return nil, nil, fmt.Errorf("the check broke off on the server; the list is incomplete")
	}
	delete(summary, "_barkpark_validate")
	return docs, summary, nil
}
