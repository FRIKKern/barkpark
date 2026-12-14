<!-- doc-tier: agent | canonical-for: ci-pr-path-inventory | budget: 6000tok -->
# The PR-path CI inventory — which workflows a pull request can start, and their authority

**Regenerated 2026-12-14 from `origin/main` `8817137c9`, offline, from the
`.github/workflows/` files and `.github/required-checks.json` only.** The rows
are the output of `workflow_graphs()` / `topology()` in
`scripts/ci-pr-inventory.py`; none is typed by hand. Regenerate rather than edit.

This regeneration does **not** include the measured columns of the 2026-09-06
table (fire rate over merged PR heads, real compute, main red rate, verdicts).
Those need the GitHub API:

```
scripts/ci-pr-inventory.py --selftest                  # prove the derivations offline
scripts/ci-pr-inventory.py --json > rows.json          # measure (~6 min, ~1400 API calls)
scripts/ci-pr-inventory.py --render rows.json          # re-render the table, zero API calls
scripts/ci-pr-inventory.py --unaccounted               # contexts neither required nor excluded
```

The last measured table (2026-09-06, `cf1f6144e`) and its follow-up notes
(2026-09-09 to 2026-10-07) are in git:
`git show 8d814ed04:.github/ci-pr-inventory.md`. Many workflows it names have
since been folded, renamed or removed, so read it as history.

## Headline

| | |
|---|---|
| workflow files on `8817137c9` | 87 |
| declare `on: pull_request` | **55** |
| of those, declare a workflow-level `paths:` filter | 42 |
| of those, also run on `push` | 47 |
| required contexts (`.github/required-checks.json`) | **9** |
| PR workflows that hold a required context | **8** |
| PR workflows that are advisory only | **47** |
| jobs across the 55 PR workflows | 141 |

**Authority** is read, never typed: a workflow is `required` when one of its
jobs is named like a context in `.github/required-checks.json`;
`feeds-required` when a job sits in the `needs:` closure of such a job;
otherwise `advisory`. No workflow is `feeds-required` at workflow level:
`needs:` is workflow-local and no workflow here is a reusable workflow, so the
feeding happens inside the required workflows.

**`declares paths:`** means only that the `pull_request` arm has a
`paths`/`paths-ignore` key. It says nothing about how often the workflow fires;
the 2026-09-06 measurement found filters that matched every PR. The required
workflows have no `paths:` on purpose: a filtered workflow publishes no check
run, and an absent required context blocks a PR forever. They narrow inside a
`changes` job instead.

## The table

| workflow | authority | declares `paths:` | push arm | other triggers | jobs | required contexts held |
|---|---|---|---|---|---|---|
| `architecture.yml` | required | no | yes | `workflow_dispatch` | 4 | `Boundary gate` |
| `barkdown-parity.yml` | required | no | no | `workflow_dispatch` | 3 | `Barkdown parity gate` |
| `ci.yml` | required | no | yes | — | 1 | `Web gate` |
| `cloud.yml` | required | no | yes | — | 7 | `Cloud gate` |
| `console-harness.yml` | required | no | yes | — | 10 | `Console gate` |
| `elixir.yml` | required | no | yes | — | 9 | `Elixir gate` |
| `lane-gates.yml` | required | no | yes | — | 12 | `Compose smoke`, `Go gate` |
| `pr-task-gate.yml` | required | no | no | — | 1 | `PR references an active task` |
| `astro-finder-drift.yml` | advisory | yes | yes | — | 1 | — |
| `astro-finder-render-smoke.yml` | advisory | yes | yes | `workflow_dispatch` | 2 | — |
| `astro-search-finder-test.yml` | advisory | yes | yes | — | 2 | — |
| `barkui.yml` | advisory | no | yes | — | 10 | — |
| `bp-graph-drift.yml` | advisory | yes | yes | — | 1 | — |
| `breakglass-watch.yml` | advisory | yes | no | `schedule`, `workflow_dispatch` | 2 | — |
| `chronicle-paper.yml` | advisory | yes | no | `schedule`, `workflow_dispatch` | 2 | — |
| `connectors.yml` | advisory | yes | yes | — | 2 | — |
| `create-quickstart-smoke.yml` | advisory | yes | yes | — | 1 | — |
| `cron-overdue-probe.yml` | advisory | yes | yes | `schedule`, `workflow_dispatch` | 2 | — |
| `crown-reconcile.yml` | advisory | yes | no | `schedule`, `workflow_dispatch` | 2 | — |
| `dependabot-task-trailer.yml` | advisory | yes | no | `pull_request_target` | 2 | — |
| `gh-retry-selftest.yml` | advisory | yes | yes | — | 1 | — |
| `go-format.yml` | advisory | yes | yes | — | 2 | — |
| `grip-suite.yml` | advisory | yes | yes | `schedule`, `workflow_dispatch` | 1 | — |
| `hundesteder.yml` | advisory | yes | yes | — | 1 | — |
| `js-tests.yml` | advisory | yes | yes | — | 2 | — |
| `main-collapse-gates.yml` | advisory | yes | yes | `workflow_dispatch` | 1 | — |
| `main-gate-watch.yml` | advisory | yes | no | `schedule`, `workflow_dispatch` | 7 | — |
| `main-red-owner.yml` | advisory | yes | yes | `schedule`, `workflow_dispatch` | 1 | — |
| `mobile.yml` | advisory | yes | yes | — | 1 | — |
| `paper-editor.yml` | advisory | yes | yes | — | 2 | — |
| `paper-rig.yml` | advisory | yes | yes | `workflow_dispatch` | 1 | — |
| `pdrender-wasm.yml` | advisory | yes | yes | — | 1 | — |
| `plugin-node.yml` | advisory | yes | yes | — | 3 | — |
| `posix-vacuous-green-census.yml` | advisory | yes | yes | `schedule`, `workflow_dispatch` | 2 | — |
| `pr-meta.yml` | advisory | no | yes | `schedule`, `workflow_dispatch` | 3 | — |
| `research-coverage-suite.yml` | advisory | yes | yes | — | 2 | — |
| `scaffy-catalog-drift.yml` | advisory | yes | yes | `schedule`, `workflow_dispatch` | 1 | — |
| `search-starter-smoke.yml` | advisory | yes | yes | `schedule`, `workflow_dispatch` | 4 | — |
| `search-template-gates.yml` | advisory | yes | yes | — | 6 | — |
| `security.yml` | advisory | no | yes | `schedule` | 2 | — |
| `sheet-grid-js.yml` | advisory | yes | yes | — | 1 | — |
| `shell-harnesses.yml` | advisory | yes | yes | `workflow_dispatch` | 3 | — |
| `studio-browser.yml` | advisory | yes | yes | — | 1 | — |
| `studio-instrument-selftests.yml` | advisory | yes | yes | — | 1 | — |
| `studio-journey-smoke.yml` | advisory | yes | yes | `schedule`, `workflow_dispatch` | 1 | — |
| `studio-scrim-threshold.yml` | advisory | yes | yes | — | 2 | — |
| `studio-tui.yml` | advisory | yes | yes | — | 2 | — |
| `supersede-sweep.yml` | advisory | no | no | — | 1 | — |
| `task-lease-renew.yml` | advisory | no | yes | `schedule`, `workflow_dispatch` | 2 | — |
| `taskboard-drive.yml` | advisory | yes | yes | `workflow_dispatch` | 1 | — |
| `typedoc.yml` | advisory | yes | yes | — | 1 | — |
| `vendored-assets.yml` | advisory | yes | yes | — | 1 | — |
| `web-fork-drift.yml` | advisory | yes | yes | — | 1 | — |
| `weekly-changelog.yml` | advisory | yes | yes | `schedule`, `workflow_dispatch` | 2 | — |
| `windows-smoke.yml` | advisory | yes | yes | — | 1 | — |

## Workflows with no `pull_request` arm (32)

`absent-context-census.yml`, `api-image.yml`, `barkui-readme-capture.yml`, `cli-release-cadence.yml`, `cli-release.yml`, `codebase-intel.yml`, `core-without-owned-tables.yml`, `cp-ops.yml`, `deploy-harnesses.yml`, `deploy.yml`, `deprecate.yml`, `elixir-main-red-attribution.yml`, `elixir-nightly.yml`, `engine-release.yml`, `groq-bench.yml`, `landed-mark.yml`, `landed-open-report.yml`, `next-sanity-site.yml`, `paper-readers.yml`, `pds-scratch-round-trip.yml`, `pipefail-sigpipe-scan.yml`, `portable-doc-editor-release.yml`, `release-artifact.yml`, `release-curator-draft.yml`, `release.yml`, `renew-mail-cert.yml`, `required-checks-drift.yml`, `retag.yml`, `scheduled-arm-health.yml`, `seal-reading.yml`, `stale-verdict-watch.yml`, `twoslash.yml`.

## Moves taken

Venue changes recorded in the 2026-09 inventory, checked against `8817137c9`.
The full notes and their measurements are in
`git show 8d814ed04:.github/ci-pr-inventory.md`.

| date | workflow | change | today |
|---|---|---|---|
| 2026-09-09 | `pr-meta.yml` | The filebase aesthetics critic (~573 s of a 615 s PR run) became its own `aesthetics` job with `if: github.event_name != 'pull_request'`: main push, nightly and dispatch only. | still so |
| 2026-09-09 | `architecture.yml` | Kept its PR arm and gained `push: main` + `workflow_dispatch`, instead of the table's `move-to-nightly` verdict. task-6891e8f620c1bdea had made this gate red before the merge, and moving it off the PR would undo that; the main arm warms the api build cache that PRs restore. | still so; `Boundary gate` is now a required context |
| 2026-09-15 | `cli-release-cadence.yml` | Lost its `pull_request` arm: its red is cleared by a release, not by a PR. | now `schedule` + `workflow_dispatch` only |
| 2026-09-15 | `pipefail-sigpipe-scan.yml` | Lost its `pull_request` arm: it checks repo state, not a diff. | push arm later folded into `lane-gates.yml`; the file keeps the cron |
| 2026-09-16 | `posix-vacuous-green-census.yml` | PR arm restored a day after removal, so the offending PR owns the red instead of main. | still so |
| 2026-10-07 | `security.yml` | Not moved (`scripts/required-checks.test.sh` uses it as a live fixture); the Sobelow guard and reconcile steps run only when the `sobelow_gate` path set fires. | still so |
