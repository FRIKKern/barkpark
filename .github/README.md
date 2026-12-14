<!-- doc-tier: human -->
# .github/

Besides `workflows/`, this folder holds data files that CI scripts read:
allow-lists, ratchets, generated lists and path lists. Each row names the
file's main reader. "Ratchet" means a count may only go down; "generated"
means a script writes it and a check fails if it is edited by hand.

## Data files

| File | What it is | Main reader | Kind |
|---|---|---|---|
| `required-checks.json` | The required status checks for `main` and why each is required | `scripts/required-checks-*.sh`, many workflows | generated; held, do not edit without the repo lead |
| `required-checks-growth.allow` | The one way a PR may add a required check | `scripts/required-checks-floor.sh` | allow-list; held |
| `shell-harness-legs.json` | Every shell-harness leg: its arms and commands | `scripts/shell-harness-dispatch.sh`, `shell-harnesses.yml` | hand-edited |
| `shell-harness-batches.json` | How the legs are grouped into CI jobs | `scripts/shell-harness-batches.py`, `shell-harnesses.yml` | generated |
| `shell-harness-check-runs.txt` | The exact check-run names `shell-harnesses.yml` publishes | `scripts/shell-harness-dispatch.sh`, `scripts/required-checks-generate.sh` | generated |
| `workflow-owners.json` | Named owner lane for each workflow off the PR path that can fail unattended: no `pull_request` arm and at least one `push`, `schedule`, `workflow_run` or `release` arm (dispatch-only workflows have no row) | `scripts/workflow-owner-check.sh` (reds on a missing, stale or dead row) | hand-edited |
| `main-red-holds.json` | Merge holds for reds that reproduce on clean `main` | `scripts/main-red-hold.sh`, `scripts/bp-merge.sh`, `pr-meta.yml` | written by `main-red-hold.sh` |
| `hex-audit-baseline.txt` | Known `mix hex.audit` advisories | `scripts/hex-audit-oracle.sh`, `security.yml` | baseline |
| `committed-symlinks.allow` | Symlinks that are committed on purpose | `scripts/committed-symlink-check.sh` | allow-list |
| `comment-status-literal.allow` | Per-file count of test comments that repeat an HTTP status list | `scripts/comment-status-literal-check.sh` | ratchet |
| `unreachable-assert-message.allow` | Per-file count of ExUnit `assert` messages that can never print | `scripts/unreachable-assert-message-check.sh` | ratchet |
| `run-level-readers.allow` | Files allowed to read workflow-run feeds, with the reason | `scripts/run-level-reader-census.sh` | allow-list |
| `main-push-workflows.txt` | Every workflow whose push arm reaches `main`, marked ALWAYS or CONDITIONAL | `scripts/main-verdict-presence.sh` (`--write-manifest` writes it), `main-gate-watch.yml` | generated |
| `ci-pr-inventory.md` | Snapshot of which workflows run on PRs (dated; may be stale) | `scripts/ci-pr-inventory.py` writes it | generated snapshot |
| `dependabot.yml` | Dependabot configuration | GitHub | config |

## `ci-paths/`

One file per part of `lane-gates.yml` (`deploy`, `doc`, `fold`, `go`,
`pipefail`): the path globs whose change runs that part, one glob per line.
`scripts/ci-paths-match.sh` matches a change against them, and
`scripts/fold-coverage-proof.sh` checks them.
