# doc-truth — the standing doc-truth verifier

Turns the one-time 22-agent doc audit into a **repeatable tool**. The one-time
audit was ~84% accurate and false-flagged `.github/workflows/js-tests.yml` — a
path that actually exists. This verifier's defining feature is the **re-verify
gate** that audit lacked: no candidate finding is emitted until its check has
been re-run independently and survived.

The verifier is a **lead generator, not an authority.** Every finding carries a
confidence tag and the evidence that produced it. Low-confidence leads never
auto-apply — they land in a human-review queue.

## What it does

```
node tooling/doc-truth/verify-docs.mjs [--json] [--emit-refs] [<doc>...]
```

1. **Extract** — parse a markdown doc into typed claims from backtick spans and
   fenced code blocks.
2. **Verify** — check each claim against ground truth (the on-disk tree + the
   currency manifest, the symbol graph, the router).
3. **Re-verify gate** — before emitting any candidate `false`/`stale`, re-run
   its check independently. If it now passes, suppress and mark `confirmed`.
4. **Route** — high-confidence survivors → findings; low-confidence leads →
   `humanQueue`.

Default corpus is the 92-doc audit corpus
(`fixtures/audit-2026-06-21-corpus.json`); pass paths/dirs to scope.

## Claim taxonomy

| Type | What it matches | Ground truth | Failure status |
|---|---|---|---|
| `path` | repo file paths (`api/…`, `tooling/…`, or `*.ext`) | `manifest.json` files + `fs.existsSync` | `false` (high if anchored to a top dir; low if unanchored/relative) |
| `symbol` | Elixir refs: `Barkpark.Foo.bar`, `func/2`, `defmodule X` | `symbol-graph/symbols.json` | `false` (always **low** — prose extraction is fuzzy) |
| `route` | `/v1/…`, `GET /papers/:slug` | grep `router.ex` + plugin sources | `unverifiable` only — routes are dynamic, **never** flagged false |
| `lineref` | `mix.exs:55`, `content.ex ~:2153/:2172`, `router.ex line ~672` | read the file, scan ±3 of the cited line for an anchor token | `stale` (high) when the line number drifted; the dominant stale category |
| `command` | `mix …`, `bp …`, `make …`, `npm …`, `curl …` | `which` on PATH; `make` target in `Makefile` | `unverifiable` — subcommand semantics aren't checked, so we don't over-claim |

Globs/wildcards (`js/**`, `priv/plugins/*/plugin.json`) and brace patterns are
**not** treated as literal paths.

## The re-verify gate (the never-worse guarantee)

- **path flagged absent** → re-check the literal path at repo root AND in the
  manifest, independently. If it exists, the finding is **suppressed** and
  marked `confirmed`. This is the `js-tests.yml` case: the doc references
  `.github/workflows/js-tests.yml`, the file exists, the one-time audit wrongly
  "fixed" it — the gate re-verifies and emits nothing.
- **lineref flagged stale** → re-resolve the file and re-scan a **wider** window
  (±5 vs ±3) so an off-by-a-few near-miss doesn't become a false stale.
- **symbol false** is low-confidence by construction — it never becomes a hard
  finding; the human queue owns it.

A `node_modules/…` path is never flagged false: `node_modules` is excluded from
the manifest, so the verifier can't prove absence — flagging it would risk the
exact false positive the gate exists to prevent.

## Run it

```bash
# verify the full audit corpus (human report)
node tooling/doc-truth/verify-docs.mjs

# one doc / a directory, machine-readable
node tooling/doc-truth/verify-docs.mjs docs/ops/ --json

# optional sidecar: doc -> [referenced repo files] (gitignored output)
node tooling/doc-truth/verify-docs.mjs --emit-refs   # writes doc-refs.json
```

## The acceptance test

```bash
node tooling/doc-truth/acceptance.mjs
```

Two metrics:

- **Recall** — of the audit's 87 real findings (`falseAll` + `staleAll`), how
  many the verifier reproduces, matched on `(doc basename, category)`. Reported
  honestly — **not** hard-failed. The audit was 22 LLM agents reading prose; the
  verifier only reproduces the *mechanical* subset (missing paths → `false`,
  drifted linerefs → `stale`). Many prose-level findings (counts, plugin lists,
  "mark resolved") are intentionally out of reach, and several audit findings
  have since been *fixed* in the live docs — a correct verifier must NOT
  reproduce those.
- **The gate (MUST PASS)** — asserts the verifier emits no `false`/`stale`
  finding for `.github/workflows/js-tests.yml`. Prints `GATE: PASS|FAIL` and
  exits non-zero on failure.

## Code-comment citations (citation-truth epic)

The markdown verifier read only `.md`. A 53-agent citation-truth sweep found that
**27 of 29** confusion/citation defects lived in `@moduledoc` / `///` / `//`
**doc-comment prose** it never parsed — drifted linerefs, dead-dependency
citations, retired-tech assertions. The verifier now reads that prose too, reusing
the **same** extract → classify → verify → re-verify pipeline.

```bash
# scan every tracked .ex/.exs/.go/.ts comment/doc prose
node tooling/doc-truth/verify-docs.mjs --code [--json]
```

- **`extractCommentSpans(text, lang)`** pulls `@moduledoc`/`@doc` heredocs and
  `#` runs (Elixir), `//` `///` `/** */` (Go/TS) into synthetic spans of the
  **same shape** `extractSpans` yields, so `claimsFromSpan` / `verifyClaim` /
  `reverify` run unchanged. The corpus walk dispatches on extension.
- **Bare-range linerefs** — a `file.ext … NNN-NNN` span classifies as a lineref
  *without* a `:`/backtick cue, but only for a **resolvable** basename and never a
  date. This is what catches the flagship
  `capabilities.ex:1527 → router.ex … 716-724` (the real `/v1/auth` lines drifted).
- **Same-package basename resolution** — a code file citing a bare `types.ts`
  resolves to the `types.ts` next to it before any global hit (several exist),
  catching `listen.ts:10 → types.ts:117-126` (real `ListenEvent` is line 818).
- **Precision** — comment prose is noisy, so the HIGH lane is scoped: lineref +
  explicit **backticked** path stay high; symbol/route drop to the low-confidence
  queue. Bare prose that merely *reads* like a path (an `internal/system` tier, a
  `deploy/restart` cycle) is never a claim.

### retired-terms — context-aware dead-tech denylist

```bash
node tooling/doc-truth/retired-terms.mjs [--json]
```

The semantic complement: verify-docs catches drifted *citations*, retired-terms
catches drifted *claims* — prose asserting a gutted technology is current
(`cytoscape` after the graph pane went Canvas2D). **Not a blind grep** — a term is
allowed when it sits within ~170 chars of a negation/historical word
(`gutted`, `removed`, `retired`, `NOT`, `historically`, `legacy`, `mirror`,
`compatible` …), carries an inline `doc-truth-allow` pragma, or lives under an
allowlisted path (`test/`, `CHANGELOG`, git-history docs, this tool's fixtures).
So `Canvas2D, NOT Cytoscape` and `Cytoscape is fully gutted` **pass**, while a
planted `# uses Cytoscape to render` (a live-use verb bound directly to the term)
**flags**. Exit is **never-worse** against the frozen corpus.

### The code-comment acceptance test

```bash
node tooling/doc-truth/acceptance-code-comments.mjs
```

Hard gates (`fixtures/citation-corpus-2026-07.json`): **(a) fail-before** — every
FIXED defect (2 linerefs + 1 path + 7 dead-terms) is caught by the guard. The
linerefs/paths verify against committed frozen WINDOWS of their pre-fix source
(`fixtures/frozen/`, ±context), so the proof survives the live tree being
corrected; the dead-terms verify against their frozen `cite` text. **(a″)
pass-after** — the same defects are GONE from the live tree (closes the loop).
**(a′) live never-worse** — retired-terms over the real tree is clean now that
the purge slices landed (a re-introduction fails here). **(b)** the clean control
(`fixtures/control-clean.ex`) plus `graph_view.ex` / `root.html.heex` (canonical
historical mentions) emit **zero** false positives; **(c)** a planted
live-Cytoscape assertion and a planted stale lineref are both caught; **(d)** the
markdown `acceptance.mjs` (js-tests.yml gate) still passes. The `liveLeads` in the
corpus are drift the guard newly surfaces but no slice fixed — advisory, tracked
as follow-up, and reflected in the Citation-truth grade. Wired into
`lane-gates.yml` (doc-gates job), fail-closed, triggering on `.ex/.go/.ts/.md` changes.

## P2–P5 (removed)

The waterfall (P2, each fact once), highways (P3), priority (P4) and remake (P5)
instruments, and the `tooling/map/` front door that ran them, had no runner in
CI, scripts, hooks or skills, so they were removed. Their code and the notes
that stood here are in git at `ce7287231`
(`git show ce7287231:tooling/doc-truth/README.md`).

## P6 — metric-currency (`metric-currency.mjs`)

P1–P5 verify *static* claims. **P6 guards the class of claim that re-rots on its
own: hand-coded LIVE metrics in prose.** The truth-audit's #1 honest limit — docs
that pin the quality grade / per-critic scores drift every commit (the audit fixed
83→81 once; nothing kept it synced). `metric-currency.mjs` compares the README
`## Codebase grade` table against the live `tooling/quality/quality-report.json`
and reports any stale number — overall, per-critic scores, and the `N-critic`
count claim (normalizing `Dead-code` ≡ `Dead code`). Default is REPORT-ONLY
(exits non-zero so the standing loop / CI surfaces drift; **SKIPs** at exit 0 when
the gitignored report is absent). `--fix` **regenerates** the grade-section numbers
(scores, overall `/100`, grade letter, count) FROM the live report — the audit's
durable fix made executable: regenerate the metric, don't hand-maintain it.

```bash
node tooling/doc-truth/metric-currency.mjs          # ✓ FRESH | ✗ DRIFT list
node tooling/doc-truth/metric-currency.mjs --json
node tooling/doc-truth/metric-currency.mjs --fix    # re-sync README from the live report
```

Wired into the `codebase-intel.yml` drift-guard job (it already regenerates
`quality-report.json`). Run `--fix` after a recompute and the grade can never
silently rot.

## P7 — printed `bp` commands (`verify-bp-commands.mjs` + `bp-cli-sources.mjs`)

**This gate proves a printed command PARSES. It never claims the command
SUCCEEDS** — no server is contacted, no token is resolved, nothing is run. A
command that parses can still 401, 404, or do the wrong thing to the right
dataset.

It replaces the verifier's one vacuous green: `verifyCommand` used to return
`confirmed` for ANY `bp …` on `which bp` alone, so every wrong `bp` command in
the tree read as verified. Resolution now runs against a **union of the CLI's
own sources**, because no single one knows the whole surface:

| | source | file | what only it knows |
|---|---|---|---|
| A | manifest rows | `docs/cli/fixtures/full-manifest.json` | the server-declared noun/verb tree (`doc`, `task`, `workspace`, …). Drop it and manifest-driven commands go falsely RED |
| B | `completionNouns` | `internal/cli/builtins.go` | the built-in top-level nouns. B knows `cloud` is a noun — and nothing more |
| C | `parseHzArgs` allowlists | `internal/cli/*.go` | a leaf's declared value/bool flags |
| D | router dispatch | `internal/cli/*.go` (`case "x":`, `if verb == "x"`, and verb TABLES like `siteVerbMatrix`) | the DEPTH. **Not optional**: `bp cloud barkpark ls` cannot be RED from A+B+C, because B has `cloud` and nothing left can adjudicate the token after it |
| E | `"--flag"` literals | `internal/cli/*.go`, file-scoped | hand-rolled parsers that declare no allowlist. Without E, `bp login --device` and every `bp vercel quick-setup` flag is UNPROVEN |

**D reads dispatch by SHAPE, not by spelling.** A `switch`/`case "x":` and a
lookup table are two spellings of one fact, and a reader keyed to either one
goes blind the moment the other is used: #18555 replaced `runCloudSite()`'s verb
switch with `siteVerbMatrix` and every correct `bp cloud site …` line in
`templates/` went UNRESOLVED on docs nobody had touched. D therefore reads the
TABLE — its `Verb:`, `Aliases:`, `Scope:` and handler columns — and reaches it
the way the binary does, by following the call that hands a user-typed token
into it. A function that merely RENDERS a table (`bp sites matrix`) donates no
verbs to anything. The selftest holds both arms: dropping a row, dropping an
alias, or widening a `…Only` scope each changes a verdict, and a token the table
never declares still REDs.

**Laws.** A token that resolves in NO source is UNRESOLVED and the gate FAILS —
it never skips what it cannot adjudicate. A source that cannot be LOADED fails
the run outright. Absence may be DECLARED, never assumed: `--offline` drops [A],
is accepted only when every target is under `templates/**` (a shipped template
has no manifest fixture in its tree), and PRINTS `SOURCE A DECLARED ABSENT`.
**UNPROVEN is not a pass** — a flag set no source enumerates is reported by name
and by count, and is a different verdict from UNRESOLVED.

Two extractor fixes it depends on, both in `verify-docs.mjs`: fenced lines are
joined across a trailing `\` (a shell continuation is one command, not two
fragments — unjoined, the one correct multi-line command in the tree reds for
the flags on its second line), and required-flag checks run on **fenced lines
only, by bracket DEPTH** (a flag printed inside `[…]` is shown optional, so it
is neither required by a synopsis nor supplied by a doc line; an inline prose
fragment naming one flag is an illustration, not an invocation).

```bash
node tooling/doc-truth/verify-bp-commands.mjs --selftest        # 36 cases, every law proved BY MUTATION
node tooling/doc-truth/verify-bp-commands.mjs templates/**/*.md # exit 1 on any UNRESOLVED, 2 on a dead source
node tooling/doc-truth/verify-bp-commands.mjs --brief <doc>...  # source letters only, no citations
node tooling/doc-truth/verify-bp-commands.mjs --json <doc>...
```

The selftest is mutation-shaped on purpose: each law's negative half (drop D,
drop A, drop E, drop the continuation join, drop the depth rule) must FAIL, or
its positive half proves nothing.

### The mutations run over FIXTURES, not the live READMEs

`fixtures/bp-commands/` holds a corpus the selftest OWNS: `clean.md` (must
GREEN) plus one file per defect class — `unknown-flag.md`, `unknown-subnoun.md`,
`unresolvable-head.md` (each must RED, by name, with a reason).

Anchoring a mutation to `templates/**` looks equivalent and is not. Those files
are edited by other rows — #6941 repaired the `--barkpark` defects the gate was
built to catch — so a mutation pointed at them stops proving anything the moment
someone repairs a README, **and keeps reporting green while it proves nothing**.
Fixtures test the LOGIC; the live `templates/**` case at the end tests the
WIRING, which fixtures cannot. Both are needed, and the live one now refuses to
pass when its corpus filters to empty or yields zero commands.

`clean.md` also pins all four markup shapes a command appears in — fenced,
`$ `-prompted, backslash-continued, and inline in prose — and a selftest case
asserts each shape is present, so the corpus cannot quietly stop exercising one.

### Every green cites the line that made it green

A source letter (`[D]`) is a claim the reader cannot check. Each GREEN row
therefore names the **specific authority** that adjudicated each token:

```
  ✓ L42 `bp cloud site create --name my-search …` [D+C+E]
        ↳ D cloud    → internal/cli/cli.go:391            case "cloud":
        ↳ D site     → internal/cli/hetzner_cmd.go:118    case "site", "sites":
        ↳ D create   → internal/cli/cloud_site_cmd.go:88  case "create":
        ↳ C+E --name → internal/cli/cloud_site_cmd.go:159 parseHzArgs allowlist
```

Source **[A] cites a row, not a line** (`full-manifest.json#cloud.site.create`)
— that manifest ships as a single line of JSON, so a `:<line>` would be a
fiction, and printing one would be exactly the kind of plausible-looking
falsehood this gate exists to catch.

A citation is only worth more than nothing if it is TRUE, so the selftest
re-opens every file the run cited and demands the token actually be declared on
that line — and then **shifts every citation by one line and demands the
read-back FAIL**. Without that mutation, a citation check that never opened the
file would pass just as happily.

## Meta-lesson

The verifier is a **lead generator, not an authority.** It earns trust through
three disciplines, not by claiming to be right:

1. **Confidence-tag every claim** — `high` (mechanical ground truth) vs `low`
   (fuzzy prose extraction).
2. **Re-verify before emitting** — the never-worse guarantee. A finding that
   doesn't survive an independent re-check is suppressed, not shipped.
3. **Human queue for the rest** — low-confidence leads are surfaced for a human,
   never auto-applied.

Mechanical recall beats inflated recall: a `false` that is actually `confirmed`
on re-check costs more than a missed prose nuance.

## doc-drift-check — the drift an ORDINARY change causes

`scripts/doc-drift-check.sh` is the PR-time half of doc truth. The gates above
ask structural questions about the doc spine; this one asks the three questions
a code change actually rots, and it asks them **diff-scoped**, the same shape as
`scripts/format-diff-scope.sh`: a finding is your red only when your own diff
touches the doc that carries it (or touches a file an example declares as a
dependency). Inherited drift is printed and stays neutral.

| Check | Reds on | Deliberately silent about |
|---|---|---|
| links + routes | a relative target that resolves nowhere | `http(s)`, absolute, anchor-only and templated targets; a bare extensionless route that a `.md`, a directory or an `index.md` serves |
| exposed placeholders | `FIXME` / `TBD` / `TODO:` / `<PLACEHOLDER>` / `REPLACE_ME` standing as prose | the same words inside a fenced block or an inline code span — that is a quotation, not an assertion |
| allowlisted examples | a fenced block marked `<!-- doc-exec: allowlisted -->` exiting non-zero | every unmarked fence, which is never run and never judged |

Cold-tier docs, `_attic/`, any `fixtures/` tree and `tooling/grip/ledger/` are
out of the corpus: retired, frozen or deliberately-broken text is not drift.

An executable example is opt-in, and it runs with a fresh `mktemp -d` as cwd, so
a side-effectful one damages nothing but its own sandbox. `$DOC_DRIFT_REPO`
points back at the repo root. This block is one, and it is the gate's own
non-vacuity proof — it plants a broken link and demands the extractor SEE it:

<!-- doc-exec: allowlisted deps=scripts/doc-drift-extract.py,scripts/doc-drift-check.sh -->
```bash
printf '%s\n' '# t' 'A [dead link](nope.md) in prose.' '`[quoted](nope.md)` is not.' > t.md
out=$(python3 "$DOC_DRIFT_REPO/scripts/doc-drift-extract.py" t.md)
echo "$out" | grep -qx 'link	2	nope.md'   # prose link is SEEN
test "$(echo "$out" | wc -l)" -eq 1         # code-span link is NOT
```

Run it: `bash scripts/doc-drift-check.sh` (scoped to `origin/main...HEAD`), and
`bash scripts/doc-drift-check.test.sh` for the twelve regression arms — six
fixture classes, two scope arms, and a vacuity control that proves an empty
corpus REFUSES rather than passing clean.

### When your PR touches a doc — three rules

The three contributor rules — a new durable fact goes into its CANONICAL OWNER,
an INDEPENDENT READER reviews the doc change, and RE-RUN the supported startup
paths a doc names — plus the coverage table saying what is mechanised and what
is review-only, are CANONICAL in
[`docs/ops/merge-gates.md`](../../docs/ops/merge-gates.md) §"When your PR
touches a doc — three contributor rules". They are not restated here: that page
is the `canonical-for: merge-gates` owner, and one topic gets one answer. This
file stays the MECHANISM: what the extractor sees, what the corpus excludes, and
how the twelve regression arms prove it.
