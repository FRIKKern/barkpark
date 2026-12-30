package cli

import (
	"slices"
	"strings"
)

// dry_run.go decides which commands bp carries itself take --dry-run.
//
// --dry-run is a global flag, so every command is given it, and one that never
// reads it would be carried out by somebody who asked for nothing to happen. So
// Execute asks here before anything else runs, and a built-in without a dry run is
// refused: nothing is sent and no file is changed. That is the answer for a new
// command until it is marked, a verb in nounBuiltins with DryRun, any other here.
//
// Marked means that --dry-run shows what the command would do, sends no write and
// changes no file, whatever other flags are given, --yes too.
// TestDryRunShowsThePlan runs each marked command against a server with data in it,
// and fails for one it has no case for.
//
// The server's own commands are not asked about: runCommand prints the request.

// dryRunBuiltins are the marked commands. A mark is for that command alone: what is
// below it (`setup agent run` below `setup`) needs its own. The value says whether
// the command takes words after its name; one that does not is refused with any, as
// they name another command.
var dryRunBuiltins = map[string]bool{
	"cloud deploy":                         true,
	"cloud hetzner instance decom":         true,
	"cloud hetzner instance decommission":  true,
	"cloud hetzner instance retire":        true,
	"cloud hetzner instances decom":        true,
	"cloud hetzner instances decommission": true,
	"cloud hetzner instances retire":       true,
	"cloud instance authority":             false,
	"cloud instance decommission":          true,
	"cloud instances authority":            false,
	"cloud instances decommission":         true,
	"cloud support add":                    true,
	"cloud support delete":                 true,
	"cloud support refresh":                true,
	"cloud support remove":                 true,
	"cloud support rm":                     true,
	"cloud supports add":                   true,
	"cloud supports delete":                true,
	"cloud supports refresh":               true,
	"cloud supports remove":                true,
	"cloud supports rm":                    true,
	"cloud webhook reconcile":              true,
	"cloud webhooks reconcile":             true,
	"cloud workspace export":               true,
	"cloud workspace import":               true,
	"cloud workspace list":                 false,
	"cloud workspace ls":                   false,
	"cloud workspaces export":              true,
	"cloud workspaces import":              true,
	"cloud workspaces list":                false,
	"cloud workspaces ls":                  false,
	"cmux dispatch":                        false,
	"cmux hook":                            true, // Claude Code runs it: with a dry run it must still exit 0
	"dev pull":                             true,
	"import":                               true,
	"migrate":                              true,
	"onramp":                               true,
	"setup":                                false,
	"setup agent install":                  false,
	"uninstall":                            false,
}

// dryRunRefused names the built-in that rest runs, when it has no dry run. The name
// is bp's own words, never what was typed after them: that can be a secret
// (`sites env set shop KEY=value`).
func dryRunRefused(rest []string, g globals) (string, bool) {
	noun, verb := rest[0], ""
	var tail []string
	if len(rest) > 1 {
		verb, tail = rest[1], rest[2:]
	}
	if b, ok := lookupNounBuiltin(noun, verb, g, tail); ok {
		return b.label(), !b.DryRun
	}
	if !isBuiltinNoun(noun, verb) {
		return "", false
	}
	var words []string
	for _, w := range rest {
		if strings.HasPrefix(w, "-") {
			break
		}
		words = append(words, w)
	}
	for n := len(words); n > 0; n-- {
		if takesWords, ok := dryRunBuiltins[strings.Join(words[:n], " ")]; ok {
			return noun, n < len(words) && !takesWords
		}
	}
	return noun, true
}

// isBuiltinNoun is true when Execute's switch runs the command itself. The four
// exceptions fall through it to the server's commands. No switch on noun here: the
// check of commands in the docs (tooling/doc-truth) takes such a switch for Execute's.
func isBuiltinNoun(noun, verb string) bool {
	if noun == "help" || noun == "server" || noun == "task" || noun == "chat" && verb == "approve" {
		return false
	}
	return slices.Contains(usageBuiltins, noun)
}
