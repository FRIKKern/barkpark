package cli

import (
	"fmt"
	"strconv"
	"strings"
)

// globals are the CLI-wide flags parsed BEFORE the noun/verb. They are
// hand-parsed (not flag.FlagSet) so they can stop at the first non-flag token
// — the noun — and hand the remainder to the manifest-driven dispatcher
// untouched. Command-local flags (from the manifest) are parsed later by the
// command runner.
type globals struct {
	server    string
	token     string // --token: explicit bearer token; wins over a named server's saved token
	workspace string
	project   string
	dataset   string
	output    string // table | json | yaml | minimal

	jsonOut bool // --json: shorthand for -o json
	quiet   bool // -q: minimal receipt on writes
	verbose bool // -v
	noColor bool // --no-color
	dryRun  bool // --dry-run: print the request, do not send (M0 decision A1); built-ins: dry_run.go
	yes     bool // --yes: skip the prod write-guard confirm
	help    bool // -h/--help
	version bool // --version/-V: print the CLI version and exit
	full    bool // --full: force the full server view even where a brief agent default applies

	// view is the request-side response projection: applyQuery appends ?view=
	// when it is non-empty. The CLI resolves it in runCommand (resolveView —
	// brief for machine output on a command whose manifest declares views);
	// the MCP handlers set it directly on their local globals copy. Never a
	// user flag — --full is the user-facing escape hatch.
	view string

	// Pagination knobs. Present? tracked so a command can tell "user set --limit"
	// from "user left it default".
	limit     int
	limitSet  bool
	offset    int
	offsetSet bool
	all       bool

	// outputSet records whether -o/--output (or --json) was explicit, so the
	// runner can fall back to the tty-vs-pipe default only when the user did not
	// choose.
	outputSet bool

	// datasetSet records whether -d/--dataset was TYPED IN ARGV, as opposed to
	// dataset merely holding a value some other layer supplied. It exists for
	// the verbs whose OWN --dataset flag the global parser eats: parseGlobals
	// consumes -d/--dataset wherever it appears (by design — the global scope
	// triple may sit before or after the noun), so a command-local `dataset`
	// flag can never see it and must read g.dataset instead. Reading g.dataset
	// UNCONDITIONALLY is the trap (cloud_site_cmd.go:163): the resolved content
	// context also carries an ambient dataset from ~/.config/barkpark/config.json
	// / BARKPARK_DATASET, so an unflagged `bp cloud workspace export --profile dev`
	// would silently become dataset-narrowed by the operator's saved context —
	// one silent wrong answer traded for another. Only an explicitly-typed flag
	// may scope a bundle, and this bit is how a verb tells the difference.
	datasetSet bool

	// noCache is --no-cache: bypass the on-disk capabilities manifest cache for
	// BOTH the read and the write. It is the diagnostic escape hatch for the
	// fresh window (manifest.DefaultManifestTTL) — the one thing an operator can
	// type to be certain the command tree in front of them came from the server
	// this second, and the answer to "the server changed and bp has not noticed
	// yet". Bypassing the WRITE too is deliberate: a --no-cache run must leave
	// the cache exactly as it found it, so it diagnoses the cache instead of
	// silently repairing it.
	noCache bool

	// noRetry is --no-retry: send every request once. It turns off the 429
	// and transient-500 retries, the manifest fetch's 429 re-ask, the task
	// ledger write retry and the resend in `bp task create`, for a caller that
	// backs off on its own. Same effect as BARKPARK_NO_RETRY=1
	// (internal/apiclient/retry_optout.go).
	noRetry bool

	// manifestPath is the --manifest <path> override: load the manifest from a
	// local file instead of GET /v1/capabilities. Lets the CLI run before the
	// capabilities endpoint is deployed. Empty means no override.
	manifestPath string

	// session is --session <slug>: the type:session document this invocation
	// logs to. The highest-precedence layer of the session-doc binding
	// (session_doc_header.go); empty means "not stated on this command line".
	session string
}

// globalSpec maps a long/short flag to whether it takes a value. Hand-rolled so
// we can split cleanly at the first positional (the noun).
var valueFlags = map[string]bool{
	"-s": true, "--server": true,
	"--token": true,
	"-w":      true, "--workspace": true,
	"-p": true, "--project": true,
	"-d": true, "--dataset": true,
	"-o": true, "--output": true,
	"--limit": true, "--offset": true,
	"--manifest": true,
	"--session":  true,
}

var boolFlags = map[string]bool{
	"--json": true, "-q": true, "--quiet": true,
	"-v": true, "--verbose": true,
	"--no-color": true, "--dry-run": true,
	"--yes": true, "--all": true, "--full": true,
	"--no-cache": true,
	"--no-retry": true,
	"-h":         true, "--help": true,
	"--version": true, "-V": true,
}

// isKnownGlobalFlag reports whether tok resolves to a global flag parseGlobals
// recognises — a bare short/long flag, or a long flag carrying an inline
// `--flag=value`. Used to guard against consuming a following known flag as a
// value.
func isKnownGlobalFlag(tok string) bool {
	key := tok
	if eq := strings.IndexByte(tok, '='); eq >= 0 && strings.HasPrefix(tok, "--") {
		key = tok[:eq]
	}
	return valueFlags[key] || boolFlags[key] || asksForHelp(key)
}

// asksForHelp is true for --help and -help, for -h, and for -h written together
// with other short global flags (-qh). A word like -fixed is text.
func asksForHelp(a string) bool {
	return a == "--help" || a == "-help" || strings.HasPrefix(a, "-") && strings.Contains(a, "h") && strings.Trim(a[1:], "swpdoqvhV") == ""
}

// misdashed is the long global flag that a spells with one dash or with the long
// dash some keyboards make of two (-dry-run, —json, —help), with or without a
// =value, or "". Only the whole word counts: -fixed is text. --dry-run counts in
// capitals too: a command that skips flags it does not know would be carried out.
func misdashed(a string) string {
	word, _, _ := strings.Cut(a, "=")
	if name := strings.TrimLeft(word, "-–—"); name != word && word != "--dry-run" && strings.EqualFold(name, "dry-run") {
		return "--dry-run"
	}
	for _, dash := range []string{"-", "–", "—"} {
		if name, ok := strings.CutPrefix(word, dash); ok && word != "-help" {
			if flag := "--" + name; valueFlags[flag] || boolFlags[flag] {
				return flag
			}
		}
	}
	return ""
}

// inCapitals is true for --help and -help with capital letters in them, as in
// -Help and --HELP, and for -H, which no command uses for anything else.
func inCapitals(a string) bool {
	return a == "-H" || !asksForHelp(a) && (strings.EqualFold(a, "--help") || strings.EqualFold(a, "-help"))
}

// asksInCapitals is true for args[i] such as -Help, unless it may be the value of
// the flag before it: `--name -Help` is a name. Only the command knows which of its
// own flags take a value, so any flag that is not known to take none counts.
func asksInCapitals(args []string, i int) bool {
	word, _, _ := strings.Cut(args[i], "=")
	if !inCapitals(word) {
		return false
	}
	if i == 0 {
		return true
	}
	before := args[i-1]
	flag := before != "--" && (strings.HasPrefix(before, "--") || len(before) == 2 && before[0] == '-')
	return !flag || boolFlags[before] || strings.Contains(before, "=") || inCapitals(before)
}

// looksLikeValue is true for a word such as -show right after a flag such as
// --title. asksForHelp takes it for short flags written together, but one of them
// needs a value (valueFlags), so it was meant as the value of the flag before it.
func looksLikeValue(before, word string) bool {
	if !strings.HasPrefix(before, "--") || before == "--" || strings.Contains(before, "=") || boolFlags[before] || word == "--help" || word == "-help" {
		return false
	}
	return strings.ContainsFunc(word, func(letter rune) bool { return valueFlags["-"+string(letter)] })
}

// needsValue does not repeat the word after the flag, which may be a password.
// It names --flag=<value> only for the flags of task create: every command with a
// flag of one of those names reads that form, and not every command does.
func needsValue(flag string) error {
	if taskCreateValueFlags[flag] {
		return fmt.Errorf("flag %q needs a value; write one that starts with a dash as %s=<value>", flag, flag)
	}
	return fmt.Errorf("flag %q needs a value", flag)
}

// parseGlobals extracts recognised global flags from anywhere in args and
// returns the remaining tokens (noun, verb, positionals, and command-local
// flags) as rest, in order. Global flags may appear before OR after the noun —
// `barkpark doc ls post -o json` works the same as `barkpark -o json doc ls
// post`. An UNRECOGNISED `--flag` (or a token that is not a global flag) is
// passed through to rest untouched, so a command-local flag the manifest
// declares (and any positional) reaches the command runner. The very first
// unrecognised token is the noun; the global parser does not special-case it —
// it just collects whatever is not a known global into rest.
//
// One subtlety: a token that is NOT a known global flag and does NOT start with
// '-' (a positional) might be the value of an unknown command-local flag we
// just passed through. We can't know command-local flag arity here (that needs
// the manifest), so we never consume a value for an unknown flag — command-local
// flag/value pairing is resolved later in splitArgs. We only consume values for
// KNOWN global value-flags.
func parseGlobals(args []string) (globals, []string, error) {
	g := globals{}
	// Help first, so that no spelling of it becomes an argument or a flag's value.
	var noValue error
	meant := ""
	for i := 0; i < len(args); i++ {
		a := args[i]
		if a == "--" {
			break
		}
		if valueFlags[a] && i+1 < len(args) && args[i+1] == "--" {
			i++ // the value of a, as it is read below
			continue
		}
		if flag, _, valued := strings.Cut(a, "="); asksForHelp(flag) || asksInCapitals(args, i) {
			if i > 0 && asksForHelp(flag) && looksLikeValue(args[i-1], flag) {
				noValue = needsValue(args[i-1])
				continue
			}
			if g.help = true; valued {
				return g, nil, fmt.Errorf("flag %q takes no value", flag)
			}
		}
		if meant == "" {
			meant = misdashed(a)
		}
	}
	if noValue != nil && !g.help {
		return g, nil, noValue
	}
	// As text, -dry-run would carry out what somebody asked to have shown. The
	// answer names the flag alone: what follows it can be a token.
	if meant != "" && !g.help {
		return g, nil, flagValueErrorf("a long flag takes two dashes and small letters: did you mean %s? For the word itself, write it after --", meant)
	}
	var rest []string
	i := 0
	for i < len(args) {
		a := args[i]

		// "--" ends the flags: it and the rest pass through untouched, so the
		// command's own parser sees it too (task-379127ebdf341017).
		if a == "--" {
			return g, append(rest, args[i:]...), nil
		}

		if asksForHelp(a) || asksInCapitals(args, i) {
			i++
			continue
		}
		// Only with help: left out with its value, so the page is the command's.
		if flag := misdashed(a); flag != "" {
			i++
			if valueFlags[flag] && !strings.Contains(a, "=") && i < len(args) &&
				args[i] != "--" && !isKnownGlobalFlag(args[i]) && misdashed(args[i]) == "" {
				i++
			}
			continue
		}

		// Plain positional or bare "-": passes through to rest.
		if a == "" || a[0] != '-' || a == "-" {
			rest = append(rest, a)
			i++
			continue
		}

		// Support --flag=value form.
		key := a
		inlineVal := ""
		hasInline := false
		if eq := strings.IndexByte(a, '='); eq >= 0 && strings.HasPrefix(a, "--") {
			key = a[:eq]
			inlineVal = a[eq+1:]
			hasInline = true
		}

		takesValue := valueFlags[key]
		isBool := boolFlags[key]
		if !takesValue && !isBool {
			// Not a global flag — a command-local flag (or its '-' value). Pass
			// the token through verbatim; the command runner pairs it.
			rest = append(rest, a)
			i++
			continue
		}

		// An inline value on a bool flag (`--yes=false`) is a usage error, not a
		// silently-ignored token: set() discards val for bools, so accepting it
		// would make `--yes=false` set g.yes=true — the exact opposite of intent,
		// silently defeating the prod write-guard. Reject it (exit 2).
		if isBool && hasInline {
			return g, nil, fmt.Errorf("flag %q takes no value", key)
		}

		val := inlineVal
		if takesValue && !hasInline {
			if i+1 >= len(args) {
				return g, nil, fmt.Errorf("flag %q needs a value", key)
			}
			next := args[i+1]
			// A following token that is itself a KNOWN global flag (-v,
			// --output, ...) is never a legitimate value for this flag — it
			// means the caller forgot the value. Binding it anyway produces a
			// confusing downstream error (e.g. invalid --output "-v") instead
			// of the real complaint. A token that merely starts with '-' but
			// is not a known global flag (a negative number, an unknown
			// command-local flag) is still accepted as a value below.
			if next != "-" && strings.HasPrefix(next, "-") && isKnownGlobalFlag(next) {
				return g, nil, fmt.Errorf("flag %q needs a value", key)
			}
			val = next
			i++
		}

		if err := g.set(key, val); err != nil {
			return g, nil, err
		}
		i++
	}
	return g, rest, nil
}

// set applies one parsed flag. Bool flags ignore val.
func (g *globals) set(key, val string) error {
	switch key {
	case "-s", "--server":
		g.server = val
	case "--token":
		g.token = val
	case "-w", "--workspace":
		g.workspace = val
	case "-p", "--project":
		g.project = val
	case "-d", "--dataset":
		g.dataset = val
		g.datasetSet = true
	case "-o", "--output":
		if !validOutput(val) {
			return flagValueErrorf("invalid --output %q (want table|json|yaml|minimal)", val)
		}
		g.output = val
		g.outputSet = true
	case "--manifest":
		g.manifestPath = val
	case "--session":
		g.session = val
	case "--json":
		g.jsonOut = true
		g.output = "json"
		g.outputSet = true
	case "-q", "--quiet":
		g.quiet = true
	case "-v", "--verbose":
		g.verbose = true
	case "--no-color":
		g.noColor = true
	case "--dry-run":
		g.dryRun = true
	case "--yes":
		g.yes = true
	case "--all":
		g.all = true
	case "--full":
		g.full = true
	case "--no-cache":
		g.noCache = true
	case "--no-retry":
		g.noRetry = true
	case "--limit":
		n, err := strconv.Atoi(val)
		if err != nil {
			return flagValueErrorf("invalid --limit %q (want a whole number)", val)
		}
		if n < 0 {
			return flagValueErrorf("invalid --limit %q (must be >= 0)", val)
		}
		g.limit = n
		g.limitSet = true
	case "--offset":
		n, err := strconv.Atoi(val)
		if err != nil {
			return flagValueErrorf("invalid --offset %q (want a whole number)", val)
		}
		if n < 0 {
			return flagValueErrorf("invalid --offset %q (must be >= 0)", val)
		}
		g.offset = n
		g.offsetSet = true
	case "--version", "-V":
		g.version = true
	default:
		return fmt.Errorf("unhandled global flag %q", key)
	}
	return nil
}

// flagValueError is a global flag that was given a value it cannot take
// (`--limit abc`, `-o xml`). The flag itself was spelled right, so the global
// usage block would only bury the one line that says what to fix. Execute
// prints the message alone for it, the way a command-local flag's bad value
// is reported. Structural errors (a missing value, a value on a bool flag)
// stay plain errors and keep the usage block, which lists the global flags.
type flagValueError struct{ msg string }

func (e *flagValueError) Error() string { return e.msg }

func flagValueErrorf(format string, args ...any) error {
	return &flagValueError{msg: fmt.Sprintf(format, args...)}
}

func validOutput(s string) bool {
	switch s {
	case "table", "json", "yaml", "minimal":
		return true
	}
	return false
}

// globalQueryForward is ONE global value flag that may ride the query string:
// the manifest flag name it answers to, whether the user actually TYPED it, and
// the value to send.
//
// It exists because every global value flag is invisible to the manifest-driven
// flag loop in applyQuery. parseGlobals consumes -d/--dataset, --limit and
// --offset wherever they appear in argv (by design — the global scope triple may
// sit before or after the noun), so `flags["dataset"]` is NEVER populated and a
// command that declares its own `dataset` flag can never see the one the caller
// typed. Before this table each such flag needed its own hand-written line in
// applyQuery, and each one was written only after a user had already been given
// a silently unfiltered answer: limit and offset first (six commands, all
// answering with the server's default at rc=0), then dataset on task.ready —
// the third instance of the same trap in a single day.
//
// The rule is DECLARATION-driven: the knob rides when the command's own
// manifest says it accepts that flag. Adding the next global value flag to
// globalQueryForwards is now the whole change; applyQuery does not grow a line.
type globalQueryForward struct {
	name  string
	set   bool
	value string

	// paginatedProtocol marks a knob that a `paginated: true` command takes as
	// PROTOCOL whether or not it also enumerates it as a flag — true for
	// limit/offset (the seven paginated commands), false for dataset, which a
	// route reads only where it declares it.
	paginatedProtocol bool
}

// globalQueryForwards is the table applyQuery iterates. Membership is gated on
// a "was it TYPED" bit, never on the value alone: g.dataset also holds the
// ambient dataset from ~/.config/barkpark/config.json / BARKPARK_DATASET, and
// forwarding THAT would narrow a request the caller never asked to narrow —
// one silent wrong answer traded for another (see datasetSet above). A global
// with no such bit therefore does not belong in this table.
func globalQueryForwards(g globals) []globalQueryForward {
	return []globalQueryForward{
		{name: "limit", set: g.limitSet, value: strconv.Itoa(g.limit), paginatedProtocol: true},
		{name: "offset", set: g.offsetSet, value: strconv.Itoa(g.offset), paginatedProtocol: true},
		{name: "dataset", set: g.datasetSet, value: g.dataset},
	}
}
