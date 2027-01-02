package cli

// doc_patch_ops_cmd.go: `bp doc patch <type> <id>` with --unset, --inc, --dec
// or --set-if-missing, the patch operations the mutate route applies but the
// manifest verb doc.patch (a plain --set) cannot build. The doc.patch body is
// built the usual way, so every --set check holds; the operations join that one
// patch, which is sent through doc.mutate so --dry-run, the production confirm
// and the claimed-draft guard still apply.

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"strings"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// docPatchOpFlags maps each flag to the patch key the server reads.
var docPatchOpFlags = map[string]string{
	"--unset": "unset", "--inc": "inc", "--dec": "dec", "--set-if-missing": "setIfMissing",
}

// docPatchOpsGated: one of the four flags is present. --help stays with the
// manifest verb's own help page.
func docPatchOpsGated(g globals, tail []string) bool {
	for _, t := range tail {
		if _, ok := docPatchOpFlags[strings.SplitN(t, "=", 2)[0]]; ok || t == "--" {
			return ok && !g.help
		}
	}
	return false
}

// splitDocPatchOps takes the four flags (`--flag value` or `--flag=value`) out
// of tail. ops holds them in the server's shape: "unset" a list of fields, the
// others a field→value object.
func splitDocPatchOps(tail []string) (ops map[string]any, rest []string, err error) {
	ops = map[string]any{}
	for i := 0; i < len(tail); i++ {
		if tail[i] == "--" {
			return ops, append(rest, tail[i:]...), nil
		}
		name, val, inline := strings.Cut(tail[i], "=")
		key, ok := docPatchOpFlags[name]
		if !ok {
			rest = append(rest, tail[i])
			continue
		}
		if !inline {
			if i+1 >= len(tail) {
				return nil, nil, fmt.Errorf("%s needs a value", name)
			}
			i++
			val = tail[i]
		}
		if err := addDocPatchOp(ops, name, key, val); err != nil {
			return nil, nil, err
		}
	}
	return ops, rest, nil
}

func addDocPatchOp(ops map[string]any, flag, key, val string) error {
	if key == "unset" {
		if strings.TrimSpace(val) == "" {
			return fmt.Errorf("%s needs a field name", flag)
		}
		list, _ := ops[key].([]any)
		ops[key] = append(list, val)
		return nil
	}
	field, text, ok := strings.Cut(val, "=")
	typed := strings.HasSuffix(field, ":")
	field = strings.TrimSuffix(field, ":")
	if !ok || strings.TrimSpace(field) == "" {
		return fmt.Errorf("invalid %s %q (want field=value, or field:=json for a typed value)", flag, val)
	}
	var value any = text
	if key != "setIfMissing" {
		// Unmarshalling null into a float64 silently leaves it at zero.
		amount := strings.TrimSpace(text)
		var n float64
		if amount == "null" || json.Unmarshal([]byte(amount), &n) != nil {
			return fmt.Errorf("invalid %s %q: %q is not a number", flag, val, text)
		}
		value = n
	} else if typed && json.Unmarshal([]byte(text), &value) != nil {
		return fmt.Errorf("invalid %s %q: %q is not valid JSON", flag, val, text)
	}
	if ops[key] == nil {
		ops[key] = map[string]any{}
	}
	ops[key].(map[string]any)[field] = value
	return nil
}

// runDocPatchOps is the built-in entry.
func runDocPatchOps(out *writer, g globals, ctx manifest.Context, tail []string) int {
	m, err := loadManifest(g, ctx)
	if err != nil {
		return earlyError(out, "failed", exitGeneric, "%v", err)
	}
	patchCmd, ok := m.Tree().Lookup("doc", "patch")
	mutateCmd, ok2 := m.Tree().Lookup("doc", "mutate")
	if !ok || !ok2 {
		return useError(out, "unknown_command", "doc patch: this server declares no doc patch or doc mutate verb", exitUsage)
	}
	usage := func() { usageCommand(out, *patchCmd) }
	ops, rest, err := splitDocPatchOps(tail)
	if err != nil {
		return usageErrf(out, usage, "doc patch: %v", err)
	}
	editClaimed, rest := extractClaimedDraftPatchFlag(rest)
	pos, flags, err := splitArgsWithManifest(m, *patchCmd, rest)
	var args map[string]string
	if err == nil {
		args, err = bindArgs(*patchCmd, pos)
	}
	var raw []byte
	if err == nil {
		raw, _, _, err = buildBody(*patchCmd, flags, args)
	}
	if err != nil {
		return usageErrf(out, usage, "%v", err)
	}
	batch, err := addDocPatchOps(raw, ops)
	f, ferr := os.CreateTemp("", "bp-doc-patch-*.json")
	if ferr == nil {
		defer os.Remove(f.Name())
		_, werr := f.Write(batch)
		ferr = errors.Join(werr, f.Close())
	}
	if err = errors.Join(err, ferr); err != nil {
		out.userErr("doc patch: %v", err)
		return exitGeneric
	}
	mutateTail := []string{"--file", f.Name()}
	if editClaimed {
		mutateTail = append(mutateTail, claimedDraftMutationFlag)
	}
	return runCommand(out, g, ctx, m, *mutateCmd, mutateTail)
}

// addDocPatchOps adds the operations to the one patch in a doc.patch body. A
// `--set field:=null` already sits in `unset`; --unset fields join it.
func addDocPatchOps(raw []byte, ops map[string]any) ([]byte, error) {
	var batch struct {
		Mutations []map[string]map[string]any `json:"mutations"`
	}
	if err := json.Unmarshal(raw, &batch); err != nil || len(batch.Mutations) != 1 || batch.Mutations[0]["patch"] == nil {
		return nil, errors.New("the doc patch body is not one patch mutation")
	}
	p := batch.Mutations[0]["patch"]
	if set, ok := p["set"].(map[string]any); ok && len(set) == 0 {
		delete(p, "set")
	}
	for key, v := range ops {
		if fields, ok := v.([]any); ok {
			prior, _ := p[key].([]any)
			v = append(prior, fields...)
		}
		p[key] = v
	}
	return json.Marshal(batch)
}
