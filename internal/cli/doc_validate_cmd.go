package cli

// doc_validate_cmd.go is `bp doc validate`: every document of the dataset
// checked against its schema, from GET /v1/data/validate/<dataset> (NDJSON:
// one line per failing document, then a summary line). It writes nothing.

import (
	"bufio"
	"bytes"
	"encoding/json"
	"fmt"
	"net/url"
	"time"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// exitDocValidate is the exit when a document breaks an error-level rule.
const exitDocValidate = exitGeneric

// docValidateTimeout is a little over the server's own 10-minute limit.
const docValidateTimeout = 11 * time.Minute

func printDocValidateHelp(out *writer) {
	out.outf("usage: bp doc validate [--type <type>[,<type>...]] [--perspective drafts|published] [--level error] [-o json|yaml]")
	out.outf("")
	out.outf("Checks every document against its schema with the rules a write runs, and")
	out.outf("lists each one that breaks a rule: field path, rule and message. Use it after")
	out.outf("an import or a schema change. A field the credential may not read counts as")
	out.outf("empty. At most 100 findings per document (the rest are counted) and 50,000")
	out.outf("documents per run (narrow it with --type). Nothing is written.")
	out.outf("")
	out.outf("  --type <types>     only these types, at most 50")
	out.outf("  --perspective <p>  drafts (the default for an editor) or published")
	out.outf("  --level error      hide warnings and documents that only have warnings")
	out.outf("")
	out.outf("exit codes: 0 when no document breaks an error-level rule, 1 when one does.")
}

type docValidateArgs struct{ types, perspective, level string }

func parseDocValidateArgs(tail []string) (docValidateArgs, error) {
	var a docValidateArgs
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
			return a, fmt.Errorf("unexpected %s; name types with --type", tail[i])
		}
		v, ni, err := flagValue(tail, i, inline, hasInline, key)
		if err != nil {
			return a, err
		}
		*dst, i = v, ni
	}
	if a.perspective != "" && a.perspective != "drafts" && a.perspective != "published" {
		return a, fmt.Errorf("--perspective is drafts or published, not %q", a.perspective)
	}
	if a.level != "" && a.level != "error" && a.level != "warning" {
		return a, fmt.Errorf("--level is error or warning, not %q", a.level)
	}
	return a, nil
}

type docValidateFinding struct {
	Path    string `json:"path"`
	Code    string `json:"code"`
	Message string `json:"message"`
}

type docValidateLine struct {
	ID       string               `json:"_id"`
	Type     string               `json:"_type"`
	Errors   []docValidateFinding `json:"errors"`
	Warnings []docValidateFinding `json:"warnings"`
	Cut      int                  `json:"cut"`
}

type docValidateSummary struct {
	Marker   string `json:"_barkpark_validate"`
	Checked  int    `json:"checked"`
	Stopped  bool   `json:"stopped"`
	Complete bool   `json:"complete"`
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
	u := ctxScopedURL(ctx, "/v1/data/validate/"+url.PathEscape(docDiffDataset(ctx)))
	if len(q) > 0 {
		u += "?" + q.Encode()
	}
	status, body, _, _, err := doRequestUsing(dispatchClientWithTimeout(docValidateTimeout), "GET", u, ctxAuthHeaders(ctx), nil)
	if err != nil {
		return useError(out, "request_failed", fmt.Sprintf("doc validate: the request failed: %v", err), exitGeneric)
	}
	if status < 200 || status >= 300 {
		ae := classifyError(status, body)
		if ae.exit == exitOK || ae.exit == exitDocValidate {
			ae.exit = exitServer // 1 means "a document breaks a rule" here
		}
		return useError(out, ae.code, "doc validate: "+ae.errorMessage(), ae.exit)
	}

	docs := []docValidateLine{}
	var sum docValidateSummary
	errs, warns := 0, 0
	sc := bufio.NewScanner(bytes.NewReader(body))
	sc.Buffer(make([]byte, 0, 64*1024), 16*1024*1024)
	for sc.Scan() {
		raw := sc.Bytes()
		if len(bytes.TrimSpace(raw)) == 0 {
			continue
		}
		if bytes.Contains(raw, []byte(`"_barkpark_validate"`)) {
			_ = json.Unmarshal(raw, &sum)
			continue
		}
		var d docValidateLine
		if err := json.Unmarshal(raw, &d); err != nil {
			return useError(out, "failed", fmt.Sprintf("doc validate: the server's answer did not parse: %v", err), exitServer)
		}
		if a.level == "error" {
			if d.Warnings = []docValidateFinding{}; len(d.Errors) == 0 {
				continue
			}
		}
		errs, warns = errs+len(d.Errors), warns+len(d.Warnings)
		docs = append(docs, d)
	}
	if !sum.Complete {
		return useError(out, "failed", "doc validate: the server stopped part-way, so the check is incomplete; run it again or narrow it with --type", exitServer)
	}
	code := exitOK
	if errs > 0 {
		code = exitDocValidate
	}

	if out.emitStructured(map[string]any{"documents": docs, "summary": map[string]any{
		"checked": sum.Checked, "failing": len(docs), "errors": errs, "warnings": warns, "stopped": sum.Stopped,
	}}) {
		return code
	}
	for _, d := range docs {
		out.outf("%s %s", d.Type, d.ID)
		for _, f := range d.Errors {
			out.outf("  error    %s  %s (%s)", f.Path, f.Message, f.Code)
		}
		for _, f := range d.Warnings {
			out.outf("  warning  %s  %s (%s)", f.Path, f.Message, f.Code)
		}
		if d.Cut > 0 {
			out.outf("  … and %d more findings", d.Cut)
		}
	}
	out.outf("%d checked, %d failing: %d errors, %d warnings", sum.Checked, len(docs), errs, warns)
	if sum.Stopped {
		out.outf("stopped at 50,000 documents; the rest were not checked. Narrow it with --type.")
	}
	return code
}
