package cli

import (
	"fmt"
	"sort"
	"strings"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// usageBuiltins is the noun list behind the top-level "built-ins:" usage line —
// the third copy of the CLI-native noun set (dispatch in cli.go, completion in
// builtins.go, this line). It was a hand-maintained prose string until
// 2026-07-17 and drifted 27 nouns behind the dispatch switch (stuck at 19 since
// ba95b12e5, 2026-07-03); TestUsageBuiltinsCoverAllDispatchedBuiltins now fails
// if a dispatched noun is missing. Rendering sorts the entries.
var usageBuiltins = []string{
	"agent", "attach", "barkparks", "capabilities", "chat", "chat-host", "cloud", "cmux", "completion", "context", "deploy",
	"dev", "doctor", "export", "go-live", "help", "import", "instance", "latency", "launch", "listen", "login", "logout",
	"make", "mcp", "migrate", "onramp", "paper", "provider", "register", "seed", "server",
	"servers", "setup", "signup", "sites", "style", "subscribe", "task", "tasks", "team", "teams",
	"tinker", "uninstall", "upgrade", "use", "vercel", "version", "whoami",
}

// usageBuiltinLines renders the "built-ins:" block for usageTop: the noun set
// sorted, greedy-wrapped so no emitted line runs past ~100 columns (46 nouns on
// one line would wrap raggedly in any terminal).
func usageBuiltinLines() []string {
	nouns := append([]string(nil), usageBuiltins...)
	sort.Strings(nouns)
	const prefix = "built-ins: "
	const indent = "  "
	const width = 100
	var lines []string
	cur := ""
	for _, n := range nouns {
		if cur == "" {
			cur = n
			continue
		}
		if len(prefix)+len(cur)+len(" · ")+len(n) > width {
			lines = append(lines, cur)
			cur = n
			continue
		}
		cur += " · " + n
	}
	if cur != "" {
		lines = append(lines, cur)
	}
	for i := range lines {
		if i == 0 {
			lines[i] = prefix + lines[i]
		} else {
			lines[i] = indent + lines[i]
		}
	}
	return lines
}

// usageTop prints the top-level usage without a manifest (the earliest error
// path, before the tree is loaded).
func usageTop(out *writer) {
	out.errf("barkpark — headless CMS client (TUI with no args, CLI with a command)")
	out.errf("")
	out.errf("usage: barkpark [global flags] <noun> <verb> [args] [flags]")
	out.errf("       barkpark                       launch the interactive TUI")
	out.errf("")
	out.errf("global flags:")
	out.errf("  -s, --server <name|url> API base URL or a saved server name (see 'bp servers')")
	out.errf("      --token <tok>      bearer token (overrides a named server's saved token)")
	out.errf("  -w, --workspace <slug> workspace")
	out.errf("  -p, --project <slug>   project")
	out.errf("  -d, --dataset <name>   dataset (default production)")
	out.errf("  -o, --output <fmt>     table | json | yaml | minimal")
	out.errf("      --json             shorthand for -o json")
	out.errf("  -q, --quiet            minimal receipt (writes: rev + ids)")
	out.errf("  -v, --verbose          show diagnostics on stderr")
	out.errf("  -V, --version          print the bp version and exit")
	out.errf("      --no-color         disable colour")
	out.errf("      --no-retry         send each request once: no 429/5xx retry (or BARKPARK_NO_RETRY=1)")
	out.errf("      --set <k=v>        write body field (repeatable); --file <path>|- for JSON")
	out.errf("  -f <path>              alias for --file (JSON body from a file or '-' for stdin)")
	out.errf("      --dry-run          show what would be done, send nothing; a command that cannot refuses")
	out.errf("      --yes              skip the prod write confirmation")
	out.errf("      --limit/--offset/--all   pagination")
	out.errf("      --session <slug>   session doc a task close / paper publish logs to (or BARKPARK_SESSION)")
	// The help line NAMES THE WRITER. A flag that takes a file and never says
	// which file sent every reader to `bp capabilities -o json`, whose rendered
	// brief this loader cannot use (task-9f726e783347b60e).
	out.errf("      --manifest <path>  load the manifest from a file (offline); write one with `%s`", manifestCaptureCmd)
	out.errf("")
	for _, line := range usageBuiltinLines() {
		out.errf("%s", line)
	}
	out.errf("")
	out.errf("tasks:")
	out.errf("  bp tasks               open the live portrait task board (glanceable pane;")
	out.errf("                         the scriptable verbs stay under `bp task …`)")
	out.errf("")
	out.errf("server switching:")
	out.errf("  bp servers             list saved servers (★ = active)")
	out.errf("  bp use <name|url>      make a saved server active (instant, no network)")
	out.errf("  bp -s <name> <cmd>     run one command against a saved server")
	out.errf("")
	out.errf("data migration:")
	out.errf("  bp migrate <from> <to> copy documents server→server (dry-run by default;")
	out.errf("                         --yes to execute; cloud target needs --yes + ⚠)")
	out.errf("  bp export [--type T]   stream the active dataset as NDJSON to stdout")
	out.errf("                         (backup: bp export > backup.ndjson; --perspective p)")
	out.errf("  bp import <file>       restore a bp export NDJSON backup (--dry-run first)")
	out.errf("")
	out.errf("papers:")
	out.errf("  bp paper view <slug>   render a Bulldocs paper to the terminal (the CLI")
	out.errf("                         counterpart to opening it in the browser)")
	out.errf("  bp bulldocs publish <slug> --file payload.json")
	out.errf("                         WRITE a paper — a blocks payload, never hand-rolled")
	out.errf("                         HTML. Guide: /papers/paper-authoring-excellence")
	out.errf("")
	out.errf("new-site deploy:")
	out.errf("  bp vercel quick-setup --site <slug> --app-dir <path>")
	out.errf("                         provision a workspace + schema + seed + read token,")
	out.errf("                         then link/env/deploy to Vercel (--no-deploy to stop early)")
	out.errf("")
	out.errf("schema authoring + local dev:")
	out.errf("  bp make schema <name>  print a fill-the-blanks schema v2 JSON skeleton")
	out.errf("  bp seed <type> [--count N]   fabricate sample documents as drafts")
	out.errf("  bp tinker [--dataset <d>] [--perspective <p>]   interactive REPL (query/doc/mutate)")
	out.errf("")
	out.errf("Barkpark Cloud (requires bp login):")
	out.errf("  bp barkparks           list every Barkpark in your fleet")
	out.errf("  bp launch hetzner --name <n>    provision a Barkpark into a connected provider")
	out.errf("  bp go-live --name <n>           provision a fully-managed Barkpark")
	out.errf("  bp sites               list / create / inspect hosted sites running on a Barkpark")
	out.errf("  bp deploy <site> --artifact-url <url>   enqueue a build for a hosted site")
	out.errf("")
	out.errf("direct provider control (your own credentials, no control plane):")
	out.errf("  bp cloud hetzner <resource> <verb>   servers / ssh-keys / images / pricing")
	out.errf("                         straight against the Hetzner API (bp cloud hetzner -h)")
	out.errf("")
	out.errf("run `barkpark capabilities` to list manifest commands.")
}

// usageTreeTop lists every manifest command grouped by noun.
func usageTreeTop(out *writer, m *manifest.Manifest, tree *manifest.Tree) {
	out.outf("barkpark commands (server %s, tier %s):", m.Server.Name, m.AuthTier)
	out.outf("")
	for _, name := range tree.NounNames() {
		n, _ := lookupNoun(tree, name)
		out.outf("%s — %s", n.Name, n.Summary)
		for _, c := range sortedVerbs(n) {
			out.outf("  %-16s %s", c.Verb, c.Summary)
		}
		out.outf("")
	}
}

// usageNoun lists the verbs under one noun: the manifest's verbs, then — for a
// noun that carries any — the CLI-native built-ins the manifest never declares,
// rendered from the SAME nounBuiltins registry Execute dispatches them from
// (noun_builtins.go). `bp task create` shipped for months as a built-in this
// block did not print, so `bp task --help` actively told readers a working verb
// did not exist; the block is derived, never hand-listed, so that cannot recur.
func usageNoun(out *writer, tree *manifest.Tree, noun string) {
	n, ok := lookupNoun(tree, noun)
	if !ok {
		return
	}
	out.errf("usage: barkpark %s <verb> [args]", noun)
	if n.Summary != "" {
		out.errf("  %s", n.Summary)
	}
	out.errf("")
	out.errf("verbs:")
	for _, c := range sortedVerbs(n) {
		out.errf("  %-16s %s", c.Verb, c.Summary)
	}
	if lines := builtinVerbLines(noun); len(lines) > 0 {
		out.errf("")
		for _, line := range lines {
			out.errf("%s", line)
		}
	}
}

// usageCommand prints the arg/flag signature of one command.
func usageCommand(out *writer, cmd manifest.Command) {
	var sig strings.Builder
	sig.WriteString("usage: barkpark ")
	sig.WriteString(cmd.Noun)
	sig.WriteString(" ")
	sig.WriteString(cmd.Verb)
	for _, a := range cmd.Args {
		if a.Required {
			sig.WriteString(" <" + a.Name + ">")
		} else {
			sig.WriteString(" [" + a.Name + "]")
		}
	}
	out.errf("%s", sig.String())
	if cmd.Summary != "" {
		out.errf("  %s", cmd.Summary)
	}

	// Positional args carry a `summary` in the manifest, but the signature line
	// above shows only their names — so on a usage error (missing/misordered
	// arg) the user never learns what each one MEANS. Surface the descriptions,
	// mirroring the flags block. Rendered only when at least one arg has a
	// summary, to avoid an empty header for summary-less commands.
	if anyArgSummary(cmd.Args) {
		out.errf("")
		out.errf("arguments:")
		for _, a := range cmd.Args {
			out.errf("  %-16s %s", a.Name, a.Summary)
		}
	}

	// A manifest write command takes its body from --set/--file/-f, but those
	// are PER-COMMAND manifest flags, not universal machinery — `doc patch`
	// declares only [set] and its parser rightly rejects --file. Compose the
	// hint from the flags this command actually declares, so `bp doc create -h`
	// still says HOW to supply the document while help never advertises a flag
	// the parser will refuse. A write with neither flag (body from positional
	// args, e.g. task claim) gets no body line at all.
	if cmd.SendsBody() {
		if hint := writeBodyHint(cmd); hint != "" {
			out.errf("")
			out.errf("body: %s", hint)
		}
	}

	if len(cmd.Flags) > 0 {
		out.errf("")
		out.errf("flags:")
		for _, f := range cmd.Flags {
			// A bool flag takes no value; everything else does. Show a <value>
			// placeholder for value flags so the two are distinguishable, matching
			// the native surfaces' `--name <value>` style.
			name := f.Name
			if !f.IsSwitch() {
				name = f.Name + " <value>"
			}
			out.errf("  --%-14s %s", name, f.Summary)
		}
	}

	// bp handles these flags locally in splitDocPatchOps, so the server's
	// doc.patch flag list only covers the usual body options.
	if cmd.ID == docPatchCommandID {
		out.errf("")
		out.errf("field operations (require doc mutate on the server):")
		out.errf("  --unset <field>                   remove the field")
		out.errf("  --inc <field>=<number>            add to the field")
		out.errf("  --dec <field>=<number>            subtract from the field")
		out.errf("  --set-if-missing <field>=<value>  set the field only if absent")
		out.errf("                                    use <field>:=<json> for a typed value")
	}

	// Manifest commands don't list the generic pagination/write globals in their
	// per-command Flags, so surface the ones relevant to this command's kind.
	if cmd.Paginated {
		out.errf("")
		out.errf("pagination: --limit <n> · --offset <n> · --all")
	}

	// The envelope key. Three verbs of this same CLI return their rows under
	// three DIFFERENT keys (task ready → docs, doc ls → documents, task get →
	// doc) and no help named any of them, so every parser guessed — and one
	// keyed on `tasks`/`id` read ZERO rows out of a 310 KB response and printed
	// a confident EMPTY QUEUE. An empty read and an empty result are
	// indistinguishable downstream. Registry and drift check:
	// list_envelope_help.go.
	for _, line := range listEnvelopeHelpLines(cmd) {
		out.errf("%s", line)
	}

	// The envelope key was only half the guess. WHERE THE CLAIM SITS INSIDE A
	// ROW also differs per verb — `.doc.claim` on `task get`, `.claim` on the
	// flat `ls`/`ready`/`prime` rows — and each verb's path is ABSENT on the
	// others, so the wrong one answers null on every row and reads as UNCLAIMED.
	// Derived from taskReadShapes() so help and behaviour cannot drift
	// (tasks_claim_path.go).
	for _, line := range taskClaimPathHelpLines(cmd) {
		out.errf("%s", line)
	}

	// WHICH END `bp task events --limit N` READS. The server's summary is
	// accurate ("omit --since to replay from the start") and still does not
	// reach the reader who types `--limit 200` wanting to know what JUST
	// happened: they get the two hundred OLDEST events in the ledger, zero
	// recent hits, and no error. The generic truncation notice cannot cover it
	// — that one is gated on cmd.Paginated and this feed is keyset, not offset
	// (tasks_events_window.go).
	for _, line := range taskEventsHelpLines(cmd) {
		out.errf("%s", line)
	}

	// `--match` is honoured entirely client-side (see tasks_match.go), so the
	// manifest cannot declare it and the flags block above cannot show it. A
	// flag nobody can discover is a flag nobody uses — and this one exists
	// precisely because the reader who needs it is following a hint.
	if cmd.ID == taskLsCommandID {
		out.errf("")
		out.errf("search: --match <substring>  case-insensitive over doc_id and title, walks every page")
		// The scan flags (tasks_scan.go) are undeclarable for the same reason,
		// and the SPLIT is part of the help: a reader has to be able to tell
		// which narrowing the server did and which one cost a full walk.
		out.errf("")
		out.errf("scan (foreign claims):")
		out.errf("  --status <lifecycle_status>  server-side filter[lifecycle_status]; one of %s", strings.Join(taskLifecycleStatuses, ", "))
		out.errf("  --claimed                    rows currently held by SOMEONE (client-side, implies --all)")
		out.errf("  --claimed-by <worker>        rows held by that worker      (client-side, implies --all)")
		out.errf("  --assignee <worker>          rows assigned to that worker  (client-side, implies --all)")
		out.errf("  e.g. bp task ls --status in_progress --claimed -o json")
	}
	// `doc mutate` is the ONE command whose whole payload is a free-form batch
	// the manifest cannot describe: its flags are --file/--quiet, and the shape
	// of a mutation lives only in the server's apply_one clauses. Without this
	// block the caller's next move after a `malformed` 400 is to open
	// mutations.ex — which is exactly what was reported (#18). The list and its
	// derivation live in mutate_shapes.go, guarded against server drift by
	// TestMutateHelpNamesEveryServerMutationClause.
	// `--criterion-text-file` is resolved and consumed client-side
	// (tasks_stamp_criterion_file.go), so the manifest cannot declare it and the
	// flags block above cannot show it — the same undeclarable shape as `task ls
	// --match`. Without this block the ONLY documented way to supply the guard
	// text stays the double-quoted shell argument that executes the criterion's
	// own backticks.
	if cmd.ID == taskStampCommandID {
		// The three outcomes and what each does to `met` come FIRST: the
		// manifest's own --miss summary is server-owned and says met never
		// flips without naming the verb that does, which is the whole defect
		// (tasks_stamp_withdraw_remedy.go).
		out.errf("")
		for _, line := range stampOutcomeHelpLines() {
			out.errf("%s", line)
		}
		out.errf("")
		for _, line := range stampCriterionTextHelpLines() {
			out.errf("%s", line)
		}
		out.errf("")
		for _, line := range stampAmendHelpLines() {
			out.errf("%s", line)
		}
		// The out-of-row pin is undeclarable for the same reason
		// --criterion-text-file is (tasks_stamp_expect_pin.go), and it is the
		// ONLY guard on this verb that a scripted caller cannot satisfy by
		// echoing the row back at itself — so it has to be discoverable here.
		out.errf("")
		for _, line := range stampExpectPinHelpLines() {
			out.errf("%s", line)
		}
	}
	// `bp task get` documented only its one positional argument — it never
	// mentioned `-o json` and never described the envelope, so every reader
	// hand-rolled a path walk against an undocumented shape that actively
	// teaches the wrong guess. Lines and their guard live in
	// tasks_get_misread.go, beside the sentinels they describe.
	if cmd.ID == taskGetCommandID {
		out.errf("")
		for _, line := range taskGetEnvelopeHelpLines() {
			out.errf("%s", line)
		}
	}
	if needsPublishReview(cmd) {
		out.errf("")
		for _, line := range publishReviewHelpLines(cmd) {
			out.errf("%s", line)
		}
	}
	if cmd.ID == docMutateCommandID {
		out.errf("")
		for _, line := range mutateShapeLines() {
			out.errf("%s", line)
		}
	}
	if cmd.Writes {
		out.errf("")
		out.errf("write globals: --dry-run (print the request, don't send) · --yes (skip the prod confirmation)")
	}
}

// writeBodyHint composes the body-source hint for a write command from the
// flags its manifest declares. Empty when the command declares neither --set
// nor --file (its body comes from positional args).
func writeBodyHint(cmd manifest.Command) string {
	hasSet := false
	for _, f := range cmd.Flags {
		if f.Name == "set" {
			hasSet = true
			break
		}
	}
	var parts []string
	if hasSet {
		parts = append(parts, "--set key=value (repeatable)")
	}
	if commandHasFileFlag(cmd) {
		parts = append(parts, "--file <path>|-  (JSON from a file or stdin)")
	}
	return strings.Join(parts, " | ")
}

func anyArgSummary(args []manifest.Arg) bool {
	for _, a := range args {
		if a.Summary != "" {
			return true
		}
	}
	return false
}

// usageSuggestNouns prints a "did you mean?" hint for the closest known noun
// (when the typed noun looks like a typo), then the full noun list.
func usageSuggestNouns(out *writer, tree *manifest.Tree, typed string) {
	nouns := tree.NounNames()
	if best, ok := nearestNoun(typed, nouns); ok {
		out.errf("did you mean `barkpark %s`?", best)
	}
	out.errf("known nouns: %s", strings.Join(nouns, ", "))
	out.errf("run `barkpark capabilities` for the full command list.")
}

// authHiddenNoun reports whether `typed` names a REAL command that the server
// filtered out of this caller's tier-scoped manifest — the noun exists in the
// product but is invisible to this caller because their AuthTier is too low — as
// opposed to a genuine typo or an unsupported command.
//
// It is true only when ALL hold:
//   - the caller is NOT admin: an admin's manifest is the whole tree, so a noun
//     missing for them is genuinely unknown, never merely hidden (this is what
//     keeps admin callers from ever receiving a false auth-hidden diagnosis);
//   - `typed` is in the baked, non-secret noun catalog (completionNouns, owned by
//     builtins.go) — the client's static knowledge of every command that CAN
//     exist, independent of any one caller's tier;
//   - `typed` is absent from the tier-filtered tree the server actually returned.
//
// This leaks nothing the server hides: it reports only that the non-secret noun
// NAME exists (the baked catalog already ships that list in cleartext) — never a
// hidden verb, arg, or route. The server's existence-hiding of the verbs stays
// intact; the CLI only turns a misleading "unknown command" into "authenticate".
func authHiddenNoun(tree *manifest.Tree, tier, typed string) bool {
	if tier == "admin" {
		return false
	}
	if _, visible := lookupNoun(tree, typed); visible {
		return false
	}
	for _, n := range completionNouns {
		if n == typed {
			return true
		}
	}
	return false
}

// authTierLabel renders an auth tier for a user-facing message, mapping the empty
// tier (no credential presented) to the explicit word "none" so the diagnosis
// never prints a bare "tier=".
func authTierLabel(tier string) string {
	if tier == "" {
		return "none"
	}
	return tier
}

// suggestUnknownNoun renders the diagnosis for an unrecognised TOP-LEVEL noun,
// distinguishing a tier-HIDDEN real command from a genuine typo. When `typed`
// names a baked-catalog noun the server filtered out of this caller's tier tree
// (authHiddenNoun), it reports the command as existing-but-hidden and points at
// `bp login` / --token instead of emitting a misleading "did you mean?" — so a
// hidden noun is also never offered as a typo target, and (because a hidden noun
// is by definition absent from the tree) soleReadVerb up in the dispatch switch
// never sees it to auto-infer its verb. Otherwise it falls back to the ordinary
// noun typo suggestion (usageSuggestNouns / nounHint). Always returns exitUsage.
//
// This is the single classification point wired into every unknown-noun site in
// cli.go's dispatch (help <noun>, bare noun, and noun+token), so the three paths
// can never drift on how they treat a tier-hidden command.
// THE REFUSAL NAMES THE CREDENTIAL IT USED (task-06d3d67167306406). "tier=none,
// run barkpark login" is true and useless when the caller ALREADY has a working
// login and a stale BARKPARK_TOKEN in the shell outranked it: the advice is to
// redo the thing that already works, and nothing on screen says which credential
// produced the tier. prov (resolveContextProv) supplies the missing noun — the
// source label, plus, in the shadow case, the one-line remedy that actually
// restores the command. Anonymous/default callers still see the login advice,
// which for them is correct.
func suggestUnknownNoun(out *writer, tree *manifest.Tree, tier, typed string, prov tokenProvenance, manifestFile string) int {
	if authHiddenNoun(tree, tier, typed) {
		label := authTierLabel(tier)
		// A TIER-LIMITED MANIFEST, not a credential failure. When the tree came
		// from --manifest/BARKPARK_MANIFEST, the tier that hid this command is
		// the one baked into the FILE at capture time; the live credential was
		// never consulted and may well be admin. The old copy blamed the
		// credential and sent the operator to `barkpark login`, which cannot
		// fix a stale capture no matter how many times it succeeds — the file
		// has to be re-captured. Detection is the override path itself, which
		// is exact: a hidden noun under a file manifest is hidden BY that file.
		// The captured tier is named because the manifest carries auth_tier.
		if manifestFile != "" {
			return usageErrHintf(out, func() {
				out.errf("`barkpark %s` is a real command, but it is missing from the manifest FILE you loaded (%s), which was captured at auth_tier=%s.", typed, manifestFile, label)
				out.errf("that is a TIER-LIMITED MANIFEST, not a credential failure: the file bakes in the auth tier of whoever fetched it, and your live credential was never consulted.")
				out.errf("re-capture it WITH the credential you want, from a healthy server: `%s`", manifestCaptureCmd)
			}, manifestCaptureCmd, manifestFileTierMsg(), typed, manifestFile, label, manifestCaptureCmd)
		}
		cred := prov.describe()
		shadow := prov.shadowsSaved()
		return usageErrHintf(out, func() {
			out.errf("`barkpark %s` is a real command, but it is not available at your current auth tier (tier=%s).", typed, label)
			out.errf("credential in use: %s", cred)
			if shadow {
				out.errf("%s", prov.shadowWarning(shadowReasonTierNone))
				out.errf("%s", prov.shadowFix())
				return
			}
			out.errf("run `barkpark login` — or pass `--token <tok>` — with a credential that grants it, then retry.")
		}, tierHiddenHint(prov), tierHiddenMsg(prov), typed, label, cred)
	}
	return usageErrHintf(out, func() {
		usageSuggestNouns(out, tree, typed)
		// A REFUSAL FROM A CLIENT THAT KNOWS IT IS BEHIND MUST SAY SO
		// (pds-bl-bp-search-false-negative). `unknown command "search"` is
		// literally how six independent agents in one wave concluded the verb
		// did not exist and fell back to grep — dispatch is manifest-driven, so
		// the server had declared it the whole time and only their bp's copy was
		// old. staleClientNote reads the already-persisted update-check cache
		// (no network, no latency, "" whenever staleness is not PROVEN), and it
		// lives inside this closure, which usageErrHintf runs only on human
		// output — so -o json/yaml stdout stays byte-identical.
		if note := staleClientNote(); note != "" {
			out.errf("%s", note)
		}
	}, nounHint(tree, typed), "unknown command %q", typed)
}

// tierHiddenMsg is the machine-readable refusal for a tier-hidden noun. The
// %q/%s/%s slots are (typed, tier label, credential source) — the credential is
// the field this row added, and it is in BOTH shapes so a JSON consumer and a
// human read the same fact.
func tierHiddenMsg(prov tokenProvenance) string {
	if prov.shadowsSaved() {
		return "command %q exists but is hidden at your auth tier (tier=%s); the credential in use came from %s — " +
			prov.EnvVar + " is set in your shell and shadows the " + prov.Alt +
			" credential for this server, so `unset " + prov.EnvVar + "` and retry before logging in again"
	}
	return "command %q exists but is hidden at your auth tier (tier=%s); the credential in use came from %s — run `barkpark login` (or pass --token <tok>) with a credential that grants it"
}

// manifestFileTierMsg is the machine-readable refusal for a command hidden by a
// tier-limited manifest FILE. The %q/%s/%s/%s slots are (typed, file path,
// captured tier, re-capture command). It deliberately does NOT mention the
// credential in use: the credential is not what hid the command.
func manifestFileTierMsg() string {
	return "command %q exists but is missing from the manifest file %s, which was captured at auth_tier=%s — the manifest is TIER-LIMITED, not your credential; re-capture it with `%s`"
}

// tierHiddenHint is the copy-pasteable fix. In the shadow case the fix is NOT
// `barkpark login` — the login already exists; it is unsetting the env var that
// buried it.
func tierHiddenHint(prov tokenProvenance) string {
	if prov.shadowsSaved() {
		return "unset " + prov.EnvVar
	}
	return "barkpark login"
}

// usageSuggestVerb prints a "did you mean?" hint for the closest verb under a
// known noun (when the typed verb looks like a typo), then the noun's full verb
// list. It is usageSuggestNouns one level down the tree.
func usageSuggestVerb(out *writer, tree *manifest.Tree, noun, typedVerb string) {
	if n, ok := lookupNoun(tree, noun); ok {
		verbs := make([]string, 0, len(n.Verbs))
		for _, c := range n.Verbs {
			verbs = append(verbs, c.Verb)
		}
		if best, ok := nearestVerb(typedVerb, verbs); ok {
			out.errf("did you mean `barkpark %s %s`?", noun, best)
		}
	}
	usageNoun(out, tree, noun)
}

// soleReadVerb reports the ONE verb a verbless invocation of n can safely be
// re-dispatched to, and whether that inference may fire at all. See the rule
// documented at the dispatch site (cli.go): exactly one verb, AFFIRMATIVELY
// declared non-writing (an undeclared `writes` key is UNKNOWN, not safe), and
// the typed token must not be a near-typo of that verb (a mistyped verb is a
// typo to correct, not an argument to forward) nor look like a flag.
func soleReadVerb(n *manifest.TreeNoun, typed string) (*manifest.Command, bool) {
	if len(n.Verbs) != 1 {
		return nil, false
	}
	sole := n.Verbs[0]
	// FAIL CLOSED on unknown write intent. The test is `NonWriting()` — the
	// manifest AFFIRMATIVELY declared `"writes": false` — and NOT `!sole.Writes`,
	// which a command that simply OMITS the key also satisfies via Go's zero
	// value. This is an AUTO-EXECUTION gate: a single-verb noun shipped without
	// the flag (a new plugin, or a server on an older manifest schema) must be
	// SUGGESTED, never run. See manifest.Command.NonWriting.
	if !sole.NonWriting() || strings.HasPrefix(typed, "-") || typed == "" {
		return nil, false
	}
	if _, isTypo := nearestVerb(typed, []string{sole.Verb}); isTypo {
		return nil, false
	}
	return sole, true
}

// argShapedToken reports whether the token typed where a verb belongs CANNOT be
// a verb: it contains whitespace. No manifest verb has ever carried a space, so
// such a token is definitively an ARGUMENT the caller forgot to put a verb in
// front of (`bp search "PDS crown proof"`). This is a structural fact about the
// token, not a guess about intent — which is why the multi-verb suggestion below
// is allowed to fire on it while `soleReadVerb`'s AUTO-RUN still is not.
func argShapedToken(typed string) bool {
	return strings.ContainsAny(typed, " \t\n")
}

// freeTextReadVerbs returns the verbs of n that could plausibly consume a
// free-text argument, in the manifest's own declared order: NON-WRITING (a
// destructive verb is never suggested for a fat-fingered invocation) and
// declaring exactly ONE required string arg (so the typed phrase fills it
// exactly). Nothing is inferred beyond the manifest's own declarations.
//
// WHY THIS EXISTS. `soleReadVerb` / `noVerbMsg`'s did-you-mean arm fire only
// when a noun declares exactly ONE verb. The live server declares THIRTEEN for
// `search`, so on a real server `bp search "<phrase>"` got a bare 13-verb list
// and never the runnable fix — while the regression test that claimed to cover
// it (TestExecuteRealNounFreeTextInfersSoleVerb) used a fixture whose `search`
// noun has a single verb, so it was green and unreachable from production.
// A lead read one such result as "nothing found", concluded a row was unfiled,
// and a near-duplicate PR was built on a 7390-line file.
func freeTextReadVerbs(n *manifest.TreeNoun) []*manifest.Command {
	var out []*manifest.Command
	for _, c := range n.Verbs {
		if c.Writes {
			continue
		}
		required := 0
		stringy := true
		for _, a := range c.Args {
			if !a.Required {
				continue
			}
			required++
			if a.Type != "" && a.Type != "string" {
				stringy = false
			}
		}
		if required == 1 && stringy {
			out = append(out, c)
		}
	}
	return out
}

// searchPhraseVerb reports the verb a VERBLESS `bp search <token…>` must be
// re-dispatched to, and whether that re-dispatch may fire at all.
//
// THE DEFECT IT CLOSES. `bp search "fork" --type task` answered
// {"ok":false,"error":{"code":"usage","message":"no verb \"fork\" under `barkpark
// search`"}} — the CLI reported the PHRASE THE USER TYPED as if it were a
// misspelled verb. That envelope carries no `documents` key, so every caller
// that reads results and not the error sees NOTHING FOUND. It cost this campaign
// a wrong handover brief and a near-duplicate filing in one day.
//
// WHY SEARCH-ONLY AND NOT A GENERAL "free-text verb" RULE. A manifest-driven
// rule ("re-dispatch to the noun's first non-writing verb taking one required
// string arg") is tempting, but on the LIVE manifest it fires for `doc` (→ ls),
// `task` (→ get), `media` (→ get), `tag` (→ docs), `graph` (→ show) and ten
// more — turning every fat-fingered verb on every noun into a silent read
// against a verb the caller never named. `search` is the one noun whose entire
// declared purpose IS free text, and `query` is the verb that consumes it, so
// this is the one place where "the token is a phrase" is a fact and not a guess.
// The general case stays where it already is: `noVerbMsg`/`verbHint` NAME the
// runnable correction and still refuse (exitUsage). `soleReadVerb`'s one-verb
// rule is untouched.
//
// The verb is still taken from the MANIFEST, never hard-coded: if the server
// stops declaring a non-writing `search query` with exactly one required string
// arg, the inference disappears and the caller gets the old precise error back.
func searchPhraseVerb(n *manifest.TreeNoun, noun, typed string) (*manifest.Command, bool) {
	if noun != "search" || typed == "" || strings.HasPrefix(typed, "-") {
		return nil, false
	}
	for _, c := range n.Verbs {
		if c.Verb != "query" {
			continue
		}
		if c.Writes {
			return nil, false
		}
		required := 0
		for _, a := range c.Args {
			if !a.Required {
				continue
			}
			required++
			if a.Type != "" && a.Type != "string" {
				return nil, false
			}
		}
		if required != 1 {
			return nil, false
		}
		return c, true
	}
	return nil, false
}

// nearestSiblingVerb returns the verb of n that the typed token most looks like
// a typo of, for the AMBIGUITY note the search re-dispatch prints. It only fires
// for a single bareword (a token with whitespace is unambiguously a phrase), so
// `bp search sugestions` can say what it searched for AND name `suggestions`,
// while `bp search "PDS crown proof"` just searches.
func nearestSiblingVerb(n *manifest.TreeNoun, typed string) (string, bool) {
	if argShapedToken(typed) {
		return "", false
	}
	verbs := make([]string, 0, len(n.Verbs))
	for _, c := range n.Verbs {
		verbs = append(verbs, c.Verb)
	}
	return nearestVerb(typed, verbs)
}

// noVerbMsg is the error line for a REAL noun followed by no valid verb. It
// never says the noun is unknown (that was the bug), and it carries the fix in
// the message itself — which matters because `-o json` renders only this string
// in the error envelope and skips the usage help block entirely.
// hiddenVerbTierNote is appended to a "no verb" refusal when the caller is below
// the admin tier. The manifest tree is filtered BY TIER, so under a visible noun
// a write verb (`bp doc create` at tier none) is simply absent — and `no verb
// "create"` read as "bp cannot create documents", with nothing saying that a
// credential would reveal it. The noun-level twin is suggestUnknownNoun's
// tier-hidden branch; this is the same fact one level down. Empty at admin,
// where the tree is complete and the refusal is a plain typo.
func hiddenVerbTierNote(tier string) string {
	if tier == "admin" {
		return ""
	}
	return fmt.Sprintf(" (your auth tier is %s and the server hides the verbs it does not grant — "+
		"`barkpark login` or --token <tok> with a stronger credential may reveal it)", authTierLabel(tier))
}

func noVerbMsg(n *manifest.TreeNoun, noun, typed string) string {
	verbs := make([]string, 0, len(n.Verbs))
	for _, c := range n.Verbs {
		verbs = append(verbs, c.Verb)
	}
	base := fmt.Sprintf("no verb %q under `barkpark %s` — `%s` is a known noun", typed, noun, noun)
	if len(n.Verbs) == 1 {
		// One obvious answer, but not auto-run (a writing verb, or the token
		// looked like a typo/flag) — name the literal corrected command. When the
		// token is a near-typo of that verb it IS the mistyped verb, so it must be
		// replaced rather than appended as an argument (`search quer` →
		// `search query`, never `search query quer`).
		sole := n.Verbs[0].Verb
		fixed := fmt.Sprintf("barkpark %s %s", noun, sole)
		if _, isTypo := nearestVerb(typed, []string{sole}); !isTypo && typed != "" && !strings.HasPrefix(typed, "-") {
			fixed += " " + typed
		}
		return fmt.Sprintf("%s; did you mean `%s`?", base, fixed)
	}
	if len(verbs) == 0 {
		return base + "; it declares no verbs"
	}
	// MULTI-VERB NOUN + an ARGUMENT-SHAPED token. Nothing is auto-run here (never
	// guess a caller into one of thirteen verbs), but the message must still hand
	// back something RUNNABLE instead of a list to shop from. The named verb is
	// the FIRST free-text read verb in the manifest's own declared order — the
	// same ordering `noVerbMsg` already trusts for `n.Verbs[0]` above — and any
	// other candidate is disclosed by name so the suggestion never pretends to be
	// the only answer. Exit code is unchanged (exitUsage): this is copy, not a
	// new success path.
	if cands := freeTextReadVerbs(n); len(cands) > 0 && argShapedToken(typed) {
		msg := fmt.Sprintf("%s, but %q contains spaces so it is an ARGUMENT, not a verb; did you mean `barkpark %s %s %q`?",
			base, typed, noun, cands[0].Verb, typed)
		if len(cands) > 1 {
			others := make([]string, 0, len(cands)-1)
			for _, c := range cands[1:] {
				others = append(others, c.Verb)
			}
			msg += fmt.Sprintf(" (other verbs taking a free-text argument: %s)", strings.Join(others, ", "))
		}
		return msg + fmt.Sprintf(" All verbs: %s", strings.Join(verbs, ", "))
	}
	return fmt.Sprintf("%s with verbs: %s", base, strings.Join(verbs, ", "))
}

// nounHint returns the machine-mode did-you-mean suggestion for a mistyped noun
// — the ready-to-run "barkpark <noun>" for the nearest known noun, or "" when
// nothing is close enough to be a likely typo. It replays nearestNoun (the same
// matcher usageSuggestNouns prints to human stderr) so the `-o json` error
// envelope's `hint` field carries the identical suggestion an agent can execute.
func nounHint(tree *manifest.Tree, typed string) string {
	if best, ok := nearestNoun(typed, tree.NounNames()); ok {
		return "barkpark " + best
	}
	return ""
}

// verbHint returns the machine-mode did-you-mean suggestion for a mistyped verb
// under a KNOWN noun — "barkpark <noun> <verb>" for the nearest verb, or "" when
// nothing is close. The verb-level sibling of nounHint (replays nearestVerb,
// mirroring usageSuggestVerb's human stderr line).
func verbHint(tree *manifest.Tree, noun, typed string) string {
	n, ok := lookupNoun(tree, noun)
	if !ok {
		return ""
	}
	verbs := make([]string, 0, len(n.Verbs))
	for _, c := range n.Verbs {
		verbs = append(verbs, c.Verb)
	}
	if best, ok := nearestVerb(typed, verbs); ok {
		return "barkpark " + noun + " " + best
	}
	// Not a typo of any verb — but an argument-shaped token on a noun with a
	// free-text read verb still has ONE runnable correction, and the `-o json`
	// envelope's `hint` is the field a scripted caller actually executes.
	if cands := freeTextReadVerbs(n); len(cands) > 0 && argShapedToken(typed) {
		return fmt.Sprintf("barkpark %s %s %q", noun, cands[0].Verb, typed)
	}
	return ""
}

// nearestNoun returns the known noun closest to typed by Levenshtein distance,
// when that distance is small enough to be a likely typo. Returns ("", false)
// when nothing is close, so an unrelated word doesn't get a misleading hint.
func nearestNoun(typed string, nouns []string) (string, bool) {
	return nearestToken(typed, nouns)
}

// nearestVerb returns the verb closest to typed by Levenshtein distance, using
// the same likely-typo threshold as nearestNoun. Powers the verb-level "did you
// mean?" hint when a known noun is followed by a mistyped verb.
func nearestVerb(typed string, verbs []string) (string, bool) {
	return nearestToken(typed, verbs)
}

// nearestToken is the shared edit-distance matcher behind the noun- and
// verb-level "did you mean?" hints. It returns the candidate closest to typed
// when that distance is small enough to be a likely typo, and ("", false)
// otherwise so an unrelated word never gets a misleading hint.
func nearestToken(typed string, candidates []string) (string, bool) {
	best := ""
	bestDist := 1 << 30
	for _, c := range candidates {
		if d := levenshtein(typed, c); d < bestDist {
			bestDist, best = d, c
		}
	}
	maxDist := 2
	if len(typed) < 4 {
		maxDist = 1
	}
	if best != "" && bestDist <= maxDist && bestDist < len(typed) {
		return best, true
	}
	return "", false
}

// levenshtein is the classic edit distance over bytes (noun names are ASCII).
func levenshtein(a, b string) int {
	la, lb := len(a), len(b)
	if la == 0 {
		return lb
	}
	if lb == 0 {
		return la
	}
	prev := make([]int, lb+1)
	for j := 0; j <= lb; j++ {
		prev[j] = j
	}
	for i := 1; i <= la; i++ {
		cur := make([]int, lb+1)
		cur[0] = i
		for j := 1; j <= lb; j++ {
			cost := 1
			if a[i-1] == b[j-1] {
				cost = 0
			}
			cur[j] = min(cur[j-1]+1, min(prev[j]+1, prev[j-1]+cost))
		}
		prev = cur
	}
	return prev[lb]
}

func sortedVerbs(n *manifest.TreeNoun) []*manifest.Command {
	verbs := make([]*manifest.Command, len(n.Verbs))
	copy(verbs, n.Verbs)
	sort.Slice(verbs, func(i, j int) bool { return verbs[i].Verb < verbs[j].Verb })
	return verbs
}
