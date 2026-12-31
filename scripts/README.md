<!-- doc-tier: human | canonical-for: scripts-folder-index | budget: 2600tok -->
# scripts/

Repository automation and a few deployed runtime scripts: CI checks, census and
ratchet gates, deploy and release steps, operator tools, and the self-tests
that prove each of them can fail. Most files here are CI and repo tooling that
do not ship in the product, while runtime scripts such as
`scripts/connectors/cloud-sandbox-runner.mjs` are installed on deployed hosts
by `deploy/instance-deploy.sh`. Top-level shell, Node, Python and Elixir
scripts sit beside the subfolders listed below.

Most files are run by a workflow under `.github/workflows/`, by a shell-harness
leg in `.github/shell-harness-legs.json`, by the `Makefile`, or by an API test.
To find what runs a file, search for its path:
`git grep -n 'scripts/<name>' -- .github Makefile api/test`.
A file nothing runs is a candidate for deletion; git history keeps it.

## Naming

- A script is `<family>-<what>.<ext>`, for example `main-red-breaker.sh`,
  `workflow-owner-check.sh`, `pds-ledger-census.sh`. The family prefix groups
  related tools; see the table below.
- `-check`, `-census` and `-ratchet` scripts are gates: they exit non-zero on
  a finding. `-probe`, `-proof` and `-smoke` scripts exercise a live or local
  system. `-measure` scripts write numbers.
- Tests sit beside the script they test: `<name>.test.sh` or
  `<name>.test.mjs`. Nine `pds-*` tests still use `<name>_test.sh`;
  `shell-harnesses.yml` and `.github/shell-harness-legs.json` name them, so
  renaming them needs a workflow change. Python tests are `*.test.py`,
  `*_test.py` or `test_*.py`.
- Many scripts carry their own `--selftest` arm instead of a separate test.
- A new shell test sources `lib/harness.sh` for `ok`, `bad`, `section`, a
  scratch dir and the pass/fail summary instead of pasting its own copies.
- Shared fixtures go under `scripts/fixtures/<tool>/`.

## Families

| Family | What it covers | Run by |
|---|---|---|
| `pds-*` | The PDS ledger censuses, receipt census, pull proof, door census and their tests | `shell-harnesses.yml`, `pds-scratch-round-trip.yml`, `elixir-nightly.yml`, API tests under `api/test/barkpark/pds_*` |
| `required-checks*` | Generate, verify and apply the required-check list; `required-checks.test.sh` is its mutation suite and `required-checks-test-*` are that suite's arm modules | `required-checks-drift.yml`, `ci.yml` and others |
| `studio-*` | Studio desk measurement (`studio-desk-measure.mjs`), browser probes, literal and link lint | `studio-instrument-selftests.yml`, `studio-browser.yml`, `studio-journey-smoke.yml`, `lane-gates.yml` |
| `main-*` | The main-red breaker (is a red inherited from main?), main gate watch, run-window checks | `main-gate-watch.yml` and most CI workflows' red-attribution steps |
| `deploy-*` | Deploy rebuild (`make rebuild`), convergence, concurrency and supersede checks | `deploy.yml`, `main-gate-watch.yml`, `.githooks/post-merge` |
| `workflow-*` | Lints for workflow files: job shape, run-block length, owners, trigger coverage | `pr-meta.yml`, `shell-harnesses.yml`, `required-checks-drift.yml` |
| `console-*` | Cloud console harness, pins, path-escape and export checks | `console-harness.yml` |
| `ci-*` | CI plumbing: apt fallbacks, test watchdog, job measurement (`ci-measure.sh`) | `elixir.yml`, `cloud.yml`, `security.yml`, `pr-meta.yml` |
| `elixir-*` | The list of test files, partitioning and weights, test lanes, impacted tests, path-escape check, the watch for a red or missing night | `elixir.yml`, `elixir-main-red-attribution.yml`, `elixir-nightly.yml`, `cron-overdue-probe.yml` |
| `landed-*` | Landed marks on tasks and the open-landed report | `landed-mark.yml`, `landed-open-report.yml`, `pr-meta.yml` |
| `release-*` | Release scan, migrations and curator draft | `release-curator-draft.yml`, `shell-harnesses.yml` |
| `cp-*` | Control-plane operator commands (`cp-ops.sh`) | `cp-ops.yml`, `shell-harnesses.yml` |
| `merge-*`, `pr-*` | Merge check, merge-gate stamps, PR task gate, PR overlap | `pr-task-gate.yml`, `pr-meta.yml`, `lane-gates.yml`, `elixir.yml`, `security.yml` |
| `check-*`, `*-ratchet*`, `*-census*` | Repository gates: doc budgets, file size, deploy filters, vendor freshness | `lane-gates.yml`, `elixir.yml` and the workflow named in each header |
| `setup-*`, `install-*`, `github-*` | Operator setup: GitHub app and projects, guerrilla provisioning, self-host guide | by hand; documented in `docs/setup/` and `docs/ops/` |

The remaining top-level scripts are single tools; each header says what runs it.

## Subfolders

| Folder | What it holds | Run by |
|---|---|---|
| `fixtures/` | Test inputs for top-level scripts, one folder per tool | the matching `.test.sh` / `.test.mjs` |
| `lib/` | Shell and Python helpers sourced by other scripts (`bp-curl.sh`, `check-runs.sh`, `harness.sh`, `principal-gate.sh`, `landed_open_report.py`) | sourced; tests beside them |
| `measurements/` | Studio measurement probes, `check-prediction.mjs`, notes, and `fixtures/` with the frozen runs the studio-desk tests read | `studio-instrument-selftests.yml` |
| `taskboard-drive/` | Hermetic drive of the `bp` task board in tmux | `taskboard-drive.yml` |
| `connectors/` | Connector sandbox runner and live proofs | `connectors.yml`, `deploy.yml` |
| `engine/` | Build and pack the npm engine package | `engine-release.yml` |
| `ledger/` | `claim-health.sh` and its self-test | `shell-harnesses.yml`; `docs/setup/TASK-SYSTEM.md` |
| `dev/` | Local dev loop (`dev.sh`, `run.sh`, `watch.sh`) | `make dev` |
| `setup-guide/` | Inputs for the timed self-host guide run | `run-setup-guide.sh`, `self-host-guide-timed.sh` |
| `desk-rig-local/` | Seed and serve scripts for the local desk rig | `desk-rig-local.sh` |
| `cycle/` | CycleFleet ledger exporter and release gate | the `legendary-cycle` Codex skill (`--fleet-ledger-json`) |
| `hero/` | `Geist` variable fonts (`Geist-var-latin.woff2`, `GeistMono-var-latin.woff2`, SIL OFL) and `check-svg.py` | `generate-hero.mjs`, `check-readme.mjs` |
| `mutate-load/` | Go load driver for concurrent task create and publish over the mutate API | by hand |

## Data files

These are read by scripts, not run. Edit them only together with the script
that reads them.

| File | Read by |
|---|---|
| `.file-size-baseline` | `file-size-ratchet.py` (giant-file rows; see its header) |
| `.paper-dialect-baseline` | `paper-dialect-ratchet.sh` |
| `.posix-vacuous-green-census` | `posix-vacuous-green-census.sh` |
| `.silencer-counts`, `tenant-scope-baseline.txt` | `silencer-growth-ratchet.sh`, `tenant-scope-check.sh` |
| `.unused-export-allow` | `unused-export-check.py` |
| `canonical-marker-bindings.pin` | `docs-anchors-check.sh` |
| `claude-pinned-version.txt` | `claude-chat-e2e.sh`, `claude-chat-nightly.sh` |
| `elixir-test-weights.tsv` | `elixir.yml` test partitioning, `elixir-path-escape-check.sh` |
| `file-line-citation-check.floor.json` | `seal-reading.yml` (floor for `file-line-citation-check.mjs`) |
| `main-red-breaker.runner-local.json` | `main-red-breaker.sh` |
| `onramp-span.golden` | `check-doc-budgets.sh` |
| `pipefail-sigpipe-*baseline.txt` | `pipefail-sigpipe-scan.sh` |
| `repo-papers-freshness.manifest.json` | `repo-papers-freshness.mjs` |
| `stale-verdict-watch.baseline` | `stale-verdict-watch.sh` |
| `test-env-leak-allowlist.txt` | `test-env-leak-gate.sh` |
| `toolchain-owners.tsv` | `toolchain-drift-check.sh`, `format-check.sh` |

## Before you change a script

- Run its test or `--selftest` arm.
- Census and roster scripts (`selftest-wiring-census.sh`, `pds-door-census.sh`,
  `.posix-vacuous-green-census`) list files by name; update them in the same
  change when you add, rename or delete a script.
- Line references such as `elixir-path-escape-check.sh:100` are checked by
  `new-lineref-check.sh`; run it when you move lines.
