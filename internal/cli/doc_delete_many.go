package cli

// doc_delete_many.go is `bp doc delete <type> <id> <id>...`: delete several
// documents in one command, as `sanity documents delete <id> <id>...` does.
//
// One id is the manifest verb doc.delete, untouched. With more than one id
// this built-in runs that same manifest verb once per id. A local target
// is confirmed once for the batch. Each delete still has its own dry run
// and claimed-draft guards. It prints one line per id and
// exits non-zero when any delete failed.

import (
	"strings"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// docDeleteManyGated: more than one id after the type. --help stays with the
// manifest verb's own help page.
func docDeleteManyGated(g globals, tail []string) bool {
	if g.help {
		return false
	}
	pos, _ := splitDocDeleteTail(tail)
	return len(pos) > 2
}

// splitDocDeleteTail separates the positionals (type, then ids) from the flag
// tokens, which ride along on every per-id call. After `--` every token is a
// positional.
func splitDocDeleteTail(tail []string) (pos, flags []string) {
	for i := 0; i < len(tail); i++ {
		t := tail[i]
		if t == "--" {
			pos = append(pos, tail[i+1:]...)
			break
		}
		if strings.HasPrefix(t, "-") && t != "-" {
			flags = append(flags, t)
			continue
		}
		pos = append(pos, t)
	}
	return pos, flags
}

// runDocDeleteMany is the built-in entry: load the manifest, find doc.delete,
// and hand it to deleteDocsOneByOne.
func runDocDeleteMany(out *writer, g globals, ctx manifest.Context, tail []string) int {
	m, err := loadManifest(g, ctx)
	if err != nil {
		return earlyError(out, "failed", exitGeneric, "%v", err)
	}
	cmd, ok := m.Tree().Lookup("doc", "delete")
	if !ok {
		return useError(out, "unknown_command", "doc delete: this server declares no doc delete verb", exitUsage)
	}
	return deleteDocsOneByOne(out, g, ctx, m, *cmd, tail)
}

// deleteDocsOneByOne runs the manifest doc.delete once per id. A usage error
// (a bad flag, a declined prod confirm) holds for every id alike, so it stops
// the run; any other failure is reported and the next id is tried.
func deleteDocsOneByOne(out *writer, g globals, ctx manifest.Context, m *manifest.Manifest, cmd manifest.Command, tail []string) int {
	pos, flags := splitDocDeleteTail(tail)
	if len(pos) < 2 {
		return usageErrf(out, func() { usageCommand(out, cmd) }, "doc delete: name a type and at least one id")
	}
	typ, ids := pos[0], pos[1:]
	confirm := localBatchConfirmation(out, g, ctx, cmd)
	var failed []string
	first := exitOK
	for i, id := range ids {
		args := append([]string{typ, id}, flags...)
		code := runCommandStep(out, g, ctx, m, cmd, args, confirm)
		if code == exitOK {
			if g.dryRun {
				out.errf("would delete  %s", id)
			} else {
				out.errf("deleted  %s", id)
			}
			continue
		}
		out.errf("failed   %s  (exit %d)", id, code)
		failed = append(failed, id)
		if first == exitOK {
			first = code
		}
		if code == exitUsage {
			if rest := ids[i+1:]; len(rest) > 0 {
				out.errf("stopped: %s not tried", strings.Join(rest, ", "))
			}
			break
		}
	}
	if len(failed) > 0 {
		out.errf("doc delete: %d of %d failed: %s", len(failed), len(ids), strings.Join(failed, ", "))
	}
	return first
}
