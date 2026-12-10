package cli

import (
	"strings"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// commandFlagBelongsInBody reports whether a command-local flag rides in the
// JSON request body instead of the query string. Batch writes declare this
// through the manifest. Other commands name their body flags below.
//
//   - A BATCH write command's payload IS a JSON body (the `ops` array), so its
//     scalar control flags belong at the body head. bulldocs.patch's `--if-rev`
//     optimistic-concurrency guard is the motivating case: the server reads
//     `Map.get(params, "ifRev")`, so a `?if-rev=1` query param never matched and
//     the guard was a silent no-op (a stale patch overwrote a newer paper
//     instead of 412). Routed through the body (as camelCase `ifRev`, see
//     bodyFlagKey) the guard fires. Client-consumed flags (`file` carries the
//     payload via the --file path; `set`/`quiet`/`all` are consumed by the CLI
//     itself) are excluded — this MUST mirror applyQuery's clientOnly set, or a
//     batch write's own control flag (e.g. `doc mutate --quiet`) would both skip
//     the query string AND leak into the wire body.
//   - cycle.open predates the batch rule: it is a non-batch write whose *_json
//     contract flags ride the body by id. Retained verbatim.
func commandFlagBelongsInBody(cmd manifest.Command, name string) bool {
	// clientConsumed mirrors applyQuery's clientOnly set: these flags never ride
	// the wire (as query OR body) — the CLI consumes them locally.
	switch name {
	case "file", "set", "quiet", "all":
		return false
	}
	if cmd.Writes && cmd.Batch {
		return true
	}
	switch cmd.ID {
	case "barkifact.publish":
		switch name {
		case "id", "ifRev", "entry", "title", "description":
			return true
		}
	case "barkifact.rollback":
		return name == "ifRev" || name == "toRev"
	}
	if cmd.ID == "cycle.open" {
		switch name {
		case "experiment_contract_json", "correction_of_json", "correction_of_digest", "release_gate_receipt_json":
			return true
		}
	}
	// task.stamp's PROSE rides the body, because in the query string it rides the
	// REQUEST LINE — and that is where the wall is.
	//
	// MEASURED, not assumed (task-b71ece4e1a8d1f6d): a stamp whose encoded URI
	// reaches 9,933 bytes is refused, deterministically, 3/3, as
	// `stream error: … INTERNAL_ERROR; received from peer`. 9,913 bytes lands.
	// The refusal names no field, no bound and no unit, is indistinguishable
	// from a network blip, and is DETERMINISTIC WHILE LOOKING TRANSIENT — so the
	// response it invites is retry, and the conclusion after two retries is "the
	// ledger is unreliable tonight".
	//
	// WHY THIS IS THE FIX RATHER THAN A LIMIT CHECK: a server cannot describe a
	// request it never finished parsing. No validation message is reachable from
	// a request line the peer rejected, so the only repair that can produce a
	// good error is to stop putting prose there. `close` already posts its
	// reason in the body and has no such wall (URI 69 bytes against a 9,812-byte
	// reason); this puts stamp on the same footing.
	//
	// THE SERVER ALREADY ACCEPTS BOTH, so this needs no coordinated deploy:
	// Phoenix merges query and body into conn.params, and TasksController.stamp/2
	// reads Map.get(params, "evidence") / "note" off that merge. An OLD bp keeps
	// working against a NEW server and vice versa. The query path is retained for
	// compatibility, NOT because it is correct.
	//
	// `criterion-text` RIDES THE BODY TOO, under the snake_case key the server
	// reads. The generic bodyFlagKey would camelCase it to "criterionText", which
	// TasksController reads as NO key at all - so stampBodyKey maps it to
	// "criterion_text", one of the two spellings stamp_criterion_text/1 accepts
	// (`Map.get(params, "criterion_text") || Map.get(params, "criterion-text")`).
	//
	// It matters because it is the OFF-BY-ONE GUARD: a --met carrying no
	// criterion-text is refused 409 criterion_text_required. So a silent key
	// rename here fails CLOSED rather than flipping a neighbouring criterion -
	// but it would still be a refusal nobody could diagnose, which is why the
	// key is pinned by a test rather than trusted.
	if cmd.ID == "task.stamp" {
		switch name {
		// `amended-criterion` is criterion wording too — the --amend
		// replacement (task-f65368969b1a2471) — and rides the body under the
		// snake_case key for the same reason criterion-text does.
		case "evidence", "note", "criterion-text", "amended-criterion":
			return true
		}
	}
	// task.landed's `--files` MANIFEST rides the body, and it is the one flag on
	// this command that MUST: it is a LIST, and the query string has no honest
	// spelling for one here.
	//
	// The query-string form would be `files[]=a&files[]=b` — the bracket shape
	// applyQuery gives a repeated flag, and the shape the server's own refusal
	// sentence offers as an alternative. It breaks in the ONE-path case, which is
	// the common case: a single occurrence keeps the plain `files=a` spelling,
	// Plug decodes that to the STRING "a", and Landed.check_files/1 refuses a
	// non-list outright — so `--files x` would 400 while `--files x --files y`
	// worked, an arity-dependent failure no caller could guess. Riding the body
	// as a JSON array (buildBody emits the whole []string for a repeatable body
	// flag) makes one path and forty the same shape.
	//
	// And it keeps a 40-path manifest off the REQUEST LINE, which is where the
	// measured wall is (see the task.stamp note above: ~9.9KB of encoded URI is
	// refused as an unattributable stream error). 40 paths is the server's own
	// verbatim limit, so the largest legal manifest is the one that would have
	// come closest to it.
	if cmd.ID == "task.landed" && name == "files" {
		return true
	}
	return false
}

// commandHasSuppliedBodyArgs reports whether the caller supplied a value for any
// declared arg that lands in the request BODY. Such an arg has to be merged into
// a --file payload rather than dropped, so its presence disqualifies the
// ship-the-file-verbatim shortcut in buildBodyWithStdinOwnership. Args that ride
// the path or the query string are already on the wire and do not count.
func commandHasSuppliedBodyArgs(cmd manifest.Command, args map[string]string) bool {
	for _, a := range cmd.Args {
		if cmd.ArgLocation(a) != "body" {
			continue
		}
		if v, ok := args[a.Name]; ok && v != "" {
			return true
		}
	}
	return false
}

// commandHasSetBodyFlags reports whether the caller actually set any body-membership
// flag on cmd. When true, a --file payload for a non-mutation write must be parsed
// and merged (so e.g. bulldocs.patch's --if-rev joins the ops object at the body
// head) rather than shipped verbatim.
func commandHasSetBodyFlags(cmd manifest.Command, flags map[string][]string) bool {
	for _, f := range cmd.Flags {
		if commandFlagBelongsInBody(cmd, f.Name) && len(flags[f.Name]) > 0 {
			return true
		}
	}
	return false
}

// bodyFlagKey maps a hyphenated CLI flag name to the camelCase JSON key the API
// reads for it (`if-rev` → `ifRev`). Names without a hyphen — cycle.open's
// snake_case *_json contract flags, single-word flags — pass through unchanged,
// so the server-side spelling is preserved exactly.
// stampBodyKey is bodyFlagKey for task.stamp, where one flag needs a spelling
// the generic camelCase rule would destroy. `criterion-text` must arrive as
// "criterion_text": the server reads that or the hyphenated form, never
// "criterionText". Kept as a named seam rather than an if buried inside
// bodyFlagKey so the exception is visible from either function.
func stampBodyKey(name string) string {
	switch name {
	case "criterion-text":
		return "criterion_text"
	case "amended-criterion":
		// Params.stamp_amended_criterion/1 reads "amended_criterion" or
		// "amended-criterion"; the camelCase "amendedCriterion" is NO key.
		return "amended_criterion"
	}
	return bodyFlagKey(name)
}

// stampBodyKey2 applies that exception ONLY to task.stamp. Every other command
// keeps the generic camelCase rule, so this cannot silently change a body key
// on some unrelated verb that happens to declare a hyphenated flag.
func stampBodyKey2(cmd manifest.Command, name string) string {
	if cmd.ID == "task.stamp" {
		return stampBodyKey(name)
	}
	return bodyFlagKey(name)
}

func bodyFlagKey(name string) string {
	if !strings.Contains(name, "-") {
		return name
	}
	parts := strings.Split(name, "-")
	var b strings.Builder
	b.WriteString(parts[0])
	for _, p := range parts[1:] {
		if p == "" {
			continue
		}
		b.WriteString(strings.ToUpper(p[:1]))
		b.WriteString(p[1:])
	}
	return b.String()
}
