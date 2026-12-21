<!-- doc-tier: human | canonical-for: docs-ledgers-folder | budget: 500tok -->
# docs/ledgers

Frozen evidence from two finished efforts: the PDS crown proof (`pds-*`, mostly
July to September 2026) and the deploy-reliability exit (`deploy-reliability-exit-*`,
August 2026). The files are records, not guides. Code reads some of them, so do
not move or delete a file without updating its readers in the same PR.

Scripts that open files here:

| Script | File |
|---|---|
| `scripts/pds-pull-proof.sh` | `pds-schema-row-census.md` (sentinel roster) |
| `scripts/pds-charter-ledger-sweep.sh` | `pds-charter-ledger-adjudication.md` (default `--table`) |
| `scripts/check-doc-budgets.sh` | both `deploy-reliability-exit-*.md` (byte caps) |
| `scripts/elixir-path-escape-check.sh` | both `deploy-reliability-exit-*.md` (scanned docs) |
| `scripts/deploy-reliability-exit-run.test.sh` | `deploy-reliability-exit-2026-08-10.md` |

These cite files here in comments or messages: `pds-door-census.sh`,
`pds-crown-launch.sh`, `pds-idle-sampler.sh`, `pds-scratch-target.sh`,
`pds-window-sentinel.test.sh` and `internal/cli/cloud_workspace_cmd.go`. The
PDS charter (`.claude/workflows/bp-pds-charter.md`) points at most of them.
