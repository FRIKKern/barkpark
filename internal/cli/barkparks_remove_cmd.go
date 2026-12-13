package cli

import (
	"bufio"
	"fmt"
	"strings"
)

const barkparksRemoveUsage = "bp barkparks remove <id> --registry-only [--force-live] [--yes]"

func runBarkparksRemove(out *writer, args []string, yes bool) int {
	var id string
	var registryOnly, forceLive bool
	for _, arg := range args {
		switch {
		case arg == "--registry-only":
			registryOnly = true
		case arg == "--force-live":
			forceLive = true
		case strings.HasPrefix(arg, "-") || id != "":
			return useError(out, "usage", fmt.Sprintf("unexpected argument %q (usage: %s)", arg, barkparksRemoveUsage), exitUsage)
		default:
			id = arg
		}
	}
	if id == "" || !registryOnly {
		return useError(out, "usage", barkparksRemoveUsage, exitUsage)
	}

	cfg, ok := requireCloud(out)
	if !ok {
		return exitAuth
	}

	out.errf("Plan to remove registry row %q. The server and DNS records will stay in place.", id)
	if forceLive {
		out.errf("This can detach an instance that reported a heartbeat in the last 24 hours.")
	}
	if !yes {
		if !destroyStdinIsTTY(destroyStdin) {
			return useError(out, "usage", "registry removal needs confirmation — re-run with --yes", exitUsage)
		}
		fmt.Fprint(out.stderr, "Remove this registry row? [y/N] ")
		line, _ := bufio.NewReader(destroyStdin).ReadString('\n')
		if answer := strings.TrimSpace(strings.ToLower(line)); answer != "y" && answer != "yes" {
			out.errf("Registry removal cancelled.")
			return exitOK
		}
	}

	if err := cfg.CloudClient().DetachRegistryOnly(cloudCtx(), id, forceLive); err != nil {
		return cloudFail(out, "remove registry row", err)
	}
	if !out.emitStructured(map[string]any{"ok": true, "status": "removed", "id": id}) {
		out.outf("Removed registry row %q.", id)
	}
	return exitOK
}
