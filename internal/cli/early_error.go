package cli

import (
	"fmt"
	"strings"
)

// early_error.go: a refusal that comes before the command itself has started,
// or before its write is sent, for a caller who typed -o json (or --json).
// docs/cli/error-exit-table.md promises that `bp … -o json > out.json` leaves
// one error body in the file. These refusals wrote only to stderr.
//
// Only a typed -o json counts. Without it, on a pipe too, each of these
// refusals keeps the text and the stream it had.

// typedJSON is true when the caller asked for JSON on the command line.
func typedJSON(out *writer) bool { return out.outputExplicit && out.output == "json" }

// earlyErrorBody writes the error body on stdout and is true when the caller
// typed -o json. Otherwise it writes nothing, and the caller prints its text.
func earlyErrorBody(out *writer, code, msg string) bool {
	return typedJSON(out) && renderErrorEnvelope(out, code, msg, "", "")
}

// earlyError is a refusal of one line: the error body with a typed -o json, and
// `bp: <msg>` on stderr otherwise. It returns exit.
func earlyError(out *writer, code string, exit int, format string, args ...any) int {
	msg := fmt.Sprintf(format, args...)
	if !earlyErrorBody(out, code, msg) {
		out.userErr("%s", msg)
	}
	return exit
}

// sayAborted is the line after a confirmation that was not given. With a typed
// -o json the refusal is on stdout already, so nothing is added.
func sayAborted(out *writer, format string, args ...any) {
	if !typedJSON(out) {
		out.errf("aborted: "+format, args...)
	}
}

// readOutputFlag sets the output from -o, --output and --json when parseGlobals
// refused the command line and so returned no globals. The last valid one wins,
// as in parseGlobals, and nothing after "--" counts.
func readOutputFlag(out *writer, args []string) {
	for i := 0; i < len(args) && args[i] != "--"; i++ {
		key, val, inline := strings.Cut(args[i], "=")
		inline = inline && strings.HasPrefix(key, "--")
		if key == "--json" && !inline {
			out.output, out.outputExplicit = "json", true
			continue
		}
		if !valueFlags[key] {
			continue
		}
		if !inline {
			// A known flag here means this one has no value.
			if i+1 >= len(args) || isKnownGlobalFlag(args[i+1]) {
				continue
			}
			i++
			val = args[i]
		}
		if (key == "-o" || key == "--output") && validOutput(val) {
			out.output, out.outputExplicit = val, true
		}
	}
}
