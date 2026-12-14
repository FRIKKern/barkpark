<!-- doc-tier: human -->
# tooling/

Instruments that analyse, verify and exercise the repository. Nothing here ships
in the product; the one shared import is `chrome/`, which build and harness
scripts elsewhere use to start Chrome. Each subfolder is one instrument. Most are dependency-free Node scripts; a few
are shell or Python.

"Run by" names the workflow, script or test that runs the folder today. "By
hand" means nothing in CI runs it; a person or agent runs it when needed.

## Codebase-intelligence pipeline

Scores how good the codebase is, what to fix first, and how files relate. The
entry point is `node tooling/status/status.mjs`; the full pipeline, its signals
and its arcs are described in [`status/README.md`](status/README.md), and the
canonical signal definitions in [`SIGNALS.md`](SIGNALS.md).

Two old names still show up in comments and report text. **Cody** is the
pipeline's first name: "the Cody grade" is the `quality/` scorecard, and the
`CODY_PLATFORM` variable picks the platform profile for reach. Cody was also a
tool that bound code constants to Barkpark papers; it was removed in #36780.
**cqvN** (cqv2 to cqv8) were the build rounds: cqv3 added multi-vote and the
calibration loop, cqv5 the symbol graph, cqv7 doc priority and the never-worse
pattern, and cqv8 the concept map.

| Folder | What it answers | Entry | Run by |
|---|---|---|---|
| `status/` | Full report, incremental; the pipeline's front door | `status.mjs` | `codebase-intel.yml`; tests in `pr-meta.yml` |
| `research-coverage/` | Has every file been evaluated? What changed? | `coverage.mjs scan` | `research-coverage-suite.yml` |
| `blast-radius/` | What does a change affect? Did it touch the wire contract? | `check.mjs` | `build-index.mjs`: `architecture.yml`, `status.mjs`; `check.mjs`: pre-push hook via `install-hook.sh` |
| `file-importance/` | How important is each file? | `build-signals.mjs` → `merge.mjs` | `build-signals.mjs`: `status.mjs`, `research-coverage-suite.yml`; `merge.mjs`: by hand |
| `usefulness/` | How depended-on is each file (reach)? | `usefulness.mjs` | `status.mjs` |
| `ergonomics/` | Which files are too bloated to work in? | `ergonomics.mjs` | `status.mjs`; tests in `research-coverage-suite.yml` |
| `risk/` | Is important code tested? Where do bugs land? | `risk.mjs` | `status.mjs`; tests in `research-coverage-suite.yml` |
| `consistency/` | Do we follow a style? Where do we break it? | `consistency.mjs scan` | `status.mjs` |
| `intentions/` | Which goals does each file serve? | `intentions.mjs`, `review.mjs` | `status.mjs` (merge); tagging by hand (codebase-quality skill) |
| `cochange/` | Which files change together? | `cochange.mjs` | `status.mjs` |
| `combined/` | What is both important and inconsistent? | `combine.mjs` | `status.mjs` |
| `fit/` | Which weights do the composites use? | `fit.mjs` | `codebase-intel.yml` (calibrate) |
| `quality/` | The scorecard and ranked worklists | `quality.mjs` | `status.mjs` |
| `aesthetics/` | Is the file tree tidy? | `aesthetics.mjs`, `compare.mjs` | `pr-meta.yml` (aesthetics job); tests in `research-coverage-suite.yml` |
| `deps/` | Dependency and supply-chain audit | `deps.mjs` | `status.mjs` |
| `scope/` | Which files belong to this task or intention? | `scope.mjs <intention\|task>` | by hand |
| `symbol-graph/` | Function-level dependency graph | `build-symbols.mjs` | `architecture.yml` |
| `map/` | Is the map current? What breaks if I touch this file? | `query.mjs` (front door over `manifest.mjs`, `what-breaks.mjs`, `scope.mjs`) | by hand |
| `concept-map/` | How well does the code map onto feature folders? | `anatomy.mjs`, `ci-boundary.mjs` | `ci-boundary.mjs` and its tests: `architecture.yml`; `anatomy.mjs`: by hand |
| `barkpark-sync/` | Publish every file as a Barkpark paper | `generate.mjs` → `push.mjs` | `status.mjs` (`--publish` only; `codebase` dataset) |
| `lib/` | Shared helpers: scoring, consensus, formulas, host lookup | (library) | imported by the passes; tests in `pr-meta.yml` |

## Truth instruments

| Folder | What it does | Run by |
|---|---|---|
| `grip/` | Records each fact at the authority level it was read at, so a claim cannot outrank its source. Holds the run ledger. | `grip-suite.yml` |
| `pds/` | Checks whether a stored reason can be re-derived or is only distinct text | `research-coverage-suite.yml` (`rerun-adjudicate.test.mjs`), `shell-harnesses.yml` (D-number leg); `lane-gates.yml` Compose smoke reruns when it changes, because the image copies it |
| `doc-truth/` | Checks that docs still match the code they cite | `lane-gates.yml` (doc-gates job), `codebase-intel.yml`, `search-template-gates.yml` |

## Browser rigs

All of these go through `chrome/` and refuse to start a browser on a machine
marked no-browser.

| Folder | What it does | Run by |
|---|---|---|
| `chrome/` | Shared Chrome launcher and the no-browser guard | imported by every rig, the paper-editor host tests and `web/scripts/speed-insights-csp-probe.mjs` (`ci.yml`); `console-harness.yml` diffs `process.mjs` against its console copy |
| `studio-journey/` | Drives create → type → save in a live Studio | `studio-journey-smoke.yml`, `scripts/studio-journey-smoke.sh` |
| `search-smoke/` | Drives the search-starter journey | `search-starter-smoke.yml` |
| `paper-excellence/` | `rig/` renders a paper from JSON and photographs it; `twin/` and `RUBRIC.md` are the epic's reference pages | `rig/`: `paper-rig.yml`; `twin/*.json`: `scripts/paper-dialect-ratchet.sh` in `lane-gates.yml` (doc-gates job) |
| `entra-signin/` | Signs an Entra test user in to an organization's OIDC connection | by hand |

## CI and fleet

| Folder | What it does | Run by |
|---|---|---|
| `gate-map/` | Answers "which committed instruments read this path?" | `pr-meta.yml`, shell-harness legs |
| `task-obsession/` | Flags a PR that touches files a recently closed task already landed | `pr-meta.yml` (re-land check), shell-harness legs |
| `fleet/` | Provider-neutral agent worker loop and spend aggregation | shell-harness legs |

## Docs build

| Folder | What it does | Run by |
|---|---|---|
| `typedoc/` | TypeDoc config for the JS packages | `typedoc.yml`, root `package.json` |
| `twoslash-mocks/` | Type stubs for twoslash code fences | `twoslash.yml` (push to main, nightly) |

## Benches and fixtures

| Folder | What it does | Run by |
|---|---|---|
| `groq-bench/` | GROQ latency, Barkpark vs Sanity; `conformance/` rebuilds the GROQ test-suite fixture | `groq-bench.yml` (dispatch only) |
| `scaffy-duels/` | The Scaffy benchmark duel harness and its results | `api/test/barkpark/pds_meter_rider_test.exs` reads it |
| `scaffy-mine/` | Reproducible Scaffy frequency numbers | by hand |
| `chat-drive/` | Raw capture and check script behind `internal/pdrender/testdata/chat_stable_frames_real.json` | provenance only |
| `webview-spike/` | One fixture read by `apps/mobile/__tests__/paperRenderer.test.tsx` | the mobile test |

## Rules

- Derived outputs (reports, indexes, batches, results) are gitignored.
  Regenerate them; do not commit them. Each folder's `.gitignore` lists its own.
  Four are committed on purpose, as evidence: `groq-bench/results/` (raw runs
  that `summarize` pools), `scaffy-duels/results/` (the duel record),
  `research-coverage/research-ledger.jsonl` (the canonical ledger) and
  `fit/auc-history.jsonl` (a 2026-06-20 snapshot; CI uploads fresh runs as the
  `calibration` artifact).
- A new instrument gets a row here, and a README in its folder when the row
  cannot carry its usage.
- An instrument that nothing runs for a long time is a candidate for deletion;
  git history keeps it.
