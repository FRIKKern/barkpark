package cli

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"os/signal"
	"strconv"
	"strings"

	"github.com/FRIKKern/barkpark/internal/apiclient"
	"github.com/FRIKKern/barkpark/internal/manifest"
)

// runListen streams the live change feed (`bp listen [type[,type…]]`), printing
// each event's data payload one per line until interrupted (Ctrl-C) or the
// stream ends. A built-in (not a manifest verb) because SSE is a long-lived
// streaming response, not the single JSON body the generic command path decodes.
func runListen(out *writer, g globals, ctx manifest.Context, args []string) int {
	if g.help {
		out.outf("usage: bp listen [type[,type…]] [--query <groq> [--params <json>]] [--ids <id>[,<id>…]]")
		out.outf("                 [--perspective published|drafts|raw] [--no-result] [--since <eventId>]")
		out.outf("")
		out.outf("Stream the live change feed as JSON, one event per line, until Ctrl-C.")
		out.outf("Optional positional: a comma-separated type list (e.g. `bp listen post,article`).")
		out.outf("")
		out.outf("--query <groq>      only documents that match `*[...]` before or after the write;")
		out.outf("                    each frame carries its transition (appear, update, disappear)")
		out.outf("--params <json>     the query's parameters as one JSON object: '{\"t\":\"post\"}'")
		out.outf("--ids <a,b>         only these documents (drafts included)")
		out.outf("--perspective <p>   published drops drafts; drafts and raw as on reads")
		out.outf("--no-result         frames carry no document body (includeResult=false)")
		out.outf("--since <eventId>   replay the events after this id, then stream live")
		return exitOK
	}
	opts, code := parseListenArgs(out, args)
	if code != exitOK {
		return code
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

// parseListenArgs reads `bp listen`'s type list and flags. Everything is
// checked here, before any connection opens: an unknown flag, a second
// positional, bad --params JSON or an unknown perspective exits with the usage
// code rather than streaming a feed narrowed some other way than asked.
func parseListenArgs(out *writer, args []string) (apiclient.ListenOptions, int) {
	var opts apiclient.ListenOptions
	var params string
	haveTypes := false
	for i := 0; i < len(args); {
		a := args[i]
		if len(a) < 2 || a[0] != '-' {
			if haveTypes {
				return opts, usageErrf(out, nil, "bp listen takes one comma-separated type list (got extra %q)", a)
			}
			opts.Types, haveTypes = a, true
			i++
			continue
		}
		key, inlineVal, hasInline := splitFlagToken(a)
		if key == "--no-result" {
			if hasInline {
				return opts, usageErrf(out, nil, "--no-result takes no value")
			}
			opts.NoResult = true
			i++
			continue
		}
		var dst *string
		switch key {
		case "--query":
			dst = &opts.Query
		case "--params":
			dst = &params
		case "--ids":
			dst = &opts.IDs
		case "--perspective":
			dst = &opts.Perspective
		case "--since":
			dst = &opts.Since
		default:
			return opts, usageErrf(out, nil, "unknown listen flag %q (bp listen takes a type list, --query, --params, --ids, --perspective, --no-result and --since)", a)
		}
		v, ni, err := flagValue(args, i, inlineVal, hasInline, key)
		if err != nil {
			return opts, usageErrf(out, nil, "%v", err)
		}
		*dst, i = v, ni
	}

	switch opts.Perspective {
	case "", "published", "drafts", "raw":
	default:
		return opts, usageErrf(out, nil, "invalid --perspective %q (want published|drafts|raw)", opts.Perspective)
	}
	if opts.Since != "" {
		if _, err := strconv.ParseUint(opts.Since, 10, 64); err != nil {
			return opts, usageErrf(out, nil, "--since %q is not an event id (want the integer eventId of a frame)", opts.Since)
		}
	}
	if params != "" {
		if opts.Query == "" {
			return opts, usageErrf(out, nil, "--params needs --query")
		}
		var obj map[string]json.RawMessage
		if err := json.Unmarshal([]byte(params), &obj); err != nil || obj == nil {
			return opts, usageErrf(out, nil, "--params must be one JSON object, e.g. '{\"t\":\"post\"}'")
		}
		opts.Params = make(map[string]string, len(obj))
		for name, raw := range obj {
			opts.Params[name] = string(raw)
		}
	}
	return opts, exitOK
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
