package cli

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/signal"
	"strconv"
	"strings"

	"github.com/FRIKKern/barkpark/internal/apiclient"
	"github.com/FRIKKern/barkpark/internal/manifest"
)

func printListenHelp(out *writer) {
	out.outf("usage: bp listen [type[,type…]] [--query <groq> [--params <json>]] [--ids a,b]")
	out.outf("                 [--perspective published|drafts|raw] [--no-result] [--since <eventId>]")
	out.outf("")
	out.outf("Stream the live change feed as JSON, one event per line, until Ctrl-C.")
	out.outf("Optional positional: a comma-separated type list (e.g. `bp listen post,article`).")
	out.outf("")
	out.outf("  --query <groq>       only documents matching *[…] before or after the write;")
	out.outf("                       each frame carries its transition (appear, update, disappear)")
	out.outf("  --params <json>      the query's parameters as a JSON object, e.g. '{\"t\":\"post\"}'")
	out.outf("  --ids a,b            only these document ids")
	out.outf("  --perspective <p>    published drops drafts; drafts or raw")
	out.outf("  --no-result          leave the document out of each frame")
	out.outf("  --since <eventId>    replay the events after this id, then stream live")
}

// runListen streams the live change feed (`bp listen [type[,type…]] [flags]`),
// printing each event's data payload one per line until interrupted (Ctrl-C) or
// the stream ends. The flags narrow and resume the stream as the listen API does
// (--query/--params, --ids, --perspective, --no-result, --since). A built-in
// (not a manifest verb) because SSE is a long-lived streaming response, not the
// single JSON body the generic command path decodes.
func runListen(out *writer, g globals, ctx manifest.Context, args []string) int {
	if g.help {
		printListenHelp(out)
		return exitOK
	}
	// Validate every argument before opening any connection, mirroring
	// runExport: a second positional, an unknown flag, bad --params JSON or an
	// unknown perspective exits at exit-usage instead of streaming a
	// mysteriously filtered feed.
	opts, msg := parseListenArgs(args)
	if msg != "" {
		return usageErrf(out, nil, "%s", msg)
	}
	types := opts.Types

	client := apiclient.New(apiclient.Config{
		BaseURL:   ctx.Server,
		Token:     ctx.Token,
		Workspace: ctx.Workspace,
		Project:   ctx.Project,
		Dataset:   ctx.Dataset,
	})

	// Ctrl-C cancels the context, which ends the stream cleanly (exit 0).
	sigCtx, stop := signal.NotifyContext(context.Background(), os.Interrupt)
	defer stop()

	// On an interactive terminal, print a one-line readiness banner to stderr
	// (like `stripe listen`) so the user knows the stream connected instead of
	// staring at a frozen cursor until the first event. Gated to isTTY and on
	// stderr, so `bp listen | jq` keeps stdout NDJSON clean.
	if out.isTTY {
		if types != "" {
			out.errf("listening for changes on %s (types: %s) — Ctrl-C to stop", ctx.Server, types)
		} else {
			out.errf("listening for changes on %s — Ctrl-C to stop", ctx.Server)
		}
	}

	// The stream now survives drops (deploy / proxy idle timeout): Listen backs
	// off and reconnects, resuming from the last event id. On an interactive
	// terminal, note each reconnect on stderr so the user sees the gap; stdout
	// NDJSON stays clean for `bp listen | jq`.
	// The type list is applied HERE. The server's listen route does not read
	// `?types=` — it streams every type in scope — so `bp listen post` printed
	// article mutations too (stranger walk, 2026-09-30). The param still rides
	// the request for a server that learns to filter.
	wanted := listenTypeSet(types)
	err := client.ListenWith(sigCtx, opts, func(event, data string) error {
		if !listenEventWanted(wanted, event, data) {
			return nil
		}
		out.outf("%s", data)
		return nil
	}, func() {
		if out.isTTY {
			out.errf("reconnecting to %s …", ctx.Server)
		}
	})
	if err != nil && sigCtx.Err() == nil {
		out.errf("listen: %v", err)
		// A refused connect exits by the error table (3 auth, 4 not found,
		// 8 server), so a script can tell a bad token from a blip. Anything
		// else (transport error, a stream cut short) stays exit 1.
		var refused *apiclient.ListenRefusedError
		if errors.As(err, &refused) {
			return classifyError(refused.Status, refused.Body).exit
		}
		return exitGeneric
	}
	return 0
}

// listenPerspectives are the ?perspective values the listen route honours.
var listenPerspectives = map[string]bool{"published": true, "drafts": true, "raw": true}

// parseListenArgs reads `bp listen`'s type list and flags (`--flag value` or
// `--flag=value`). A non-empty message is a usage error.
func parseListenArgs(args []string) (apiclient.ListenOptions, string) {
	var opts apiclient.ListenOptions
	var params string
	haveTypes := false
	for i := 0; i < len(args); i++ {
		a := args[i]
		if len(a) <= 1 || a[0] != '-' {
			if haveTypes {
				return opts, fmt.Sprintf("bp listen takes one comma-separated type list (got extra %q)", a)
			}
			opts.Types, haveTypes = a, true
			continue
		}
		name, val, inline := strings.Cut(a, "=")
		if name == "--no-result" {
			if inline {
				return opts, "--no-result takes no value"
			}
			opts.NoResult = true
			continue
		}
		dst := map[string]*string{
			"--query": &opts.Query, "--params": &params, "--ids": &opts.IDs,
			"--perspective": &opts.Perspective, "--since": &opts.Since,
		}[name]
		if dst == nil {
			return opts, fmt.Sprintf("unknown listen flag %q (bp listen takes a type list, --query, --params, --ids, --perspective, --no-result and --since)", a)
		}
		if !inline {
			if i+1 >= len(args) {
				return opts, name + " needs a value"
			}
			i++
			val = args[i]
		}
		if strings.TrimSpace(val) == "" {
			return opts, name + " needs a value"
		}
		*dst = val
	}

	if opts.IDs != "" {
		var ids []string
		for _, id := range strings.Split(opts.IDs, ",") {
			if id = strings.TrimSpace(id); id != "" {
				ids = append(ids, id)
			}
		}
		if len(ids) == 0 {
			return opts, "--ids needs at least one document id"
		}
		opts.IDs = strings.Join(ids, ",")
	}
	if opts.Perspective != "" && !listenPerspectives[opts.Perspective] {
		return opts, fmt.Sprintf("unknown --perspective %q (want published, drafts or raw)", opts.Perspective)
	}
	if opts.Since != "" {
		if _, err := strconv.ParseUint(opts.Since, 10, 64); err != nil {
			return opts, fmt.Sprintf("--since %q is not an event id (want the eventId of an earlier frame)", opts.Since)
		}
	}
	if params != "" {
		if opts.Query == "" {
			return opts, "--params needs --query"
		}
		var raw map[string]json.RawMessage
		if err := json.Unmarshal([]byte(params), &raw); err != nil || raw == nil {
			return opts, fmt.Sprintf("--params must be a JSON object of query parameters, e.g. '{\"t\":\"post\"}' (got %q)", params)
		}
		opts.Params = make(map[string]json.RawMessage, len(raw))
		for name, value := range raw {
			var buf bytes.Buffer
			_ = json.Compact(&buf, value) // value came out of a valid object
			opts.Params[strings.TrimPrefix(name, "$")] = buf.Bytes()
		}
	}
	return opts, ""
}

// listenTypeSet turns `post, article` into its set of names; nil when no type
// was asked for (every event passes).
func listenTypeSet(types string) map[string]bool {
	set := map[string]bool{}
	for _, t := range strings.Split(types, ",") {
		if t = strings.TrimSpace(t); t != "" {
			set[t] = true
		}
	}
	if len(set) == 0 {
		return nil
	}
	return set
}

// listenEventWanted reports whether one SSE frame belongs on stdout. Only a
// `mutation` frame is judged, by its document type (top-level `type`, else
// `result._type`); welcome and other control frames always pass, and a frame
// that names no type is kept rather than lost.
func listenEventWanted(wanted map[string]bool, event, data string) bool {
	if wanted == nil || event != "mutation" {
		return true
	}
	var frame struct {
		Type   string `json:"type"`
		Result struct {
			Type string `json:"_type"`
		} `json:"result"`
	}
	if json.Unmarshal([]byte(data), &frame) != nil {
		return true
	}
	t := frame.Type
	if t == "" {
		t = frame.Result.Type
	}
	if t == "" {
		return true
	}
	return wanted[t]
}
