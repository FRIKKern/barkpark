<!-- doc-tier: human | canonical-for: paper-excellence-render-rig | budget: 9000tok -->

# Paper render + screenshot rig

A paper goes in as committed JSON, a photograph comes out. **No server, no
database, no network** — so the same command answers the same way on a laptop,
in CI, and a year from now.

```sh
bash tooling/paper-excellence/rig/gate.sh              # the gate: render + shoot + assert
bash tooling/paper-excellence/rig/gate.sh --panel      # every committed fixture, one command
bash tooling/paper-excellence/rig/gate.sh --panel --check   # …and diff the committed numbers
bash tooling/paper-excellence/rig/baseline.sh          # re-capture the committed panel
bash tooling/paper-excellence/rig/fetch-fixtures.sh    # the ONE networked step: refresh fixtures
bash tooling/paper-excellence/rig/fetch-fixtures.sh --list   # …which slugs that would touch, no network
bash tooling/paper-excellence/rig/fixture-list-check.sh      # does that list still cover the panel?
```

Any path the shell accepts works: `gate.sh` resolves the fixture and the out-dir
to **absolute** paths before it `cd`s into `api/`. Until 2026-08-17 it did not,
so the natural repo-relative invocation
(`gate.sh tooling/paper-excellence/rig/fixtures/design-probe.json`) died inside
`render.exs`, which `File.read!`s the path verbatim from `api/`.

| file | what it does |
|---|---|
| `render.exs` | renders a fixture through the real `PortableDoc.Render` + the real bulldocs layout |
| `shoot.mjs` | serves the rendered page on loopback and photographs it, asserting DOM content |
| `census.mjs` | the heavy-rule census — one measurement function, run on the artifact AND on a rendered paper |
| `gate.sh` | render + shoot a committed fixture (`heggemsnes-act` by default, `--panel` for all 9); nonzero on any content failure |
| `baseline.sh` | the same path, writing into `baselines/` so a refresh is a reviewable diff; its no-argument slug list is DERIVED from `fixtures/*.json`, so a new fixture cannot be added without the default re-baseline covering it |
| `fetch-fixtures.sh` | pulls paper blocks from Barkpark via `bp` and rewrites `fixtures/*.json`; its no-argument slug list is **DERIVED** from `fixtures/*.json` — every fixture carrying a `source_rev` (published, so a live document stands behind it), never one carrying `_source` (authored, `bp doc get` would 404). `--list` prints that set without touching the network |
| `fixture-list-check.sh` | asserts the two facts the derivation rests on, hermetically, and is run by `gate.sh` on every run: every fixture carries exactly one of `source_rev` / `_source`, and `fetch-fixtures.sh --list` equals a second derivation of the published set written in node rather than python |
| `fixtures/` | every committed fixture is either **published** (stamped with the `source_rev` it was taken from) or **authored** (carries `_source`: hand-written, no live paper). `bash fixture-list-check.sh` prints the split — 7 published, 2 authored, 9 fixtures on 2026-09-12 |
| `baselines/` | the committed panel (see below) |

**Why the fetch list is derived and not typed** (task-15d30569241d3542). It was
a hand-written array of slugs until 2026-09-12, and a typed list is a snapshot
of the panel on the day someone typed it. `eight-minute-erasure` drifted in
2026-08-17 purely by being absent from that array; `agent-flight-recorder-charter`
(added 2026-09-10 by #17199) was absent from it again three weeks later, so a
bare refresh would have silently skipped it — the same failure, twice, from the
same cause. `baseline.sh` and `gate.sh --panel` had already stopped curating;
this one now does too, and `fixture-list-check.sh` reds if it is ever typed
back. The exclusion is a PREDICATE (`_source` present) and not a skip list, so
a third authored fixture needs no edit here.

## How it stays hermetic

`render.exs` runs under `cd api && MIX_ENV=test mix run --no-start`. Only
`:phoenix`, a PubSub and `BarkparkWeb.Endpoint.start_link/0` come up; the Repo
is never started (nothing can touch a database) and `config/test.exs` sets
`server: false` (no socket is opened). First run recompiles ~823 files
(~30-90 s); after that it is warm.

`shoot.mjs` serves the page from a temp dir on **port 0** — the OS hands out a
free port, so nothing can be squatting it — and aborts every request whose host
is not `127.0.0.1`. Playwright is resolved from `$PLAYWRIGHT_DIR`, else from
`js/node_modules/node_modules/playwright` under this checkout or under the
primary checkout (derived at runtime from `git rev-parse --git-common-dir`).
There is not one absolute machine or session path in this directory:

```sh
grep -rE "(/Volumes/|/Users/|/home/)" tooling/paper-excellence/rig/   # no hits
```

## What the rig asserts (and what it deliberately does not)

Five assertions per cell, all on **DOM content**, never on an HTTP status — a
squatted port once answered `200` with unrelated JSON, which is exactly the
false green this rig exists to refuse:

1. `main.bp-paper-article` exists,
2. it still carries `bp-paper-surface`,
3. at least one paragraph is inside it,
4. its computed `max-width` is not `none` (a dead `.bp-paper-shell` rule leaves
   the paper measuring at BODY width — the shape that silently makes every
   typography number wrong),
5. the written image file is a real image (see the JPEG trap below).

**Excluded from every assertion**, because the network is blocked:
`diagram`/mermaid blocks, `asciicast` blocks (both hydrate from
`cdn.jsdelivr.net`), and remote images. Typography and geometry are unaffected
by the block — that was measured — but those blocks do not draw, so the
baselines show them un-hydrated and nothing here claims otherwise.

### Two traps the code is shaped around

* **`render_html/2` is the wrong door.** It takes a Pd tree, not a paper's
  `blocks` list. Handed `%{"blocks" => …}` it returns a ~97 KB CSS-only shell
  with the prose missing — a vacuous green. The rig renders block by block
  through `render_block/2`, the same call the reader LiveView makes.
* **The wrapper is not in the layout.** `<main class="bp-paper-shell
  bp-paper-surface bp-paper-article">` lives in `bulldocs_live.ex`. The rig
  hand-adds it and then asserts the class list against that file, so LiveView
  drift reds the rig instead of quietly re-measuring the wrong element.
* **Neither is the per-block wrapper.** The block-backed reader does not
  concatenate block HTML into the article: it streams each top-level block as
  its own keyed item, `<div id data-block-id>` (`phx-update="stream"`). The rig
  reproduces that, and asserts the item's shape against the LiveView the same
  way. Margins collapse to identical numbers either way, which is why the bare
  concatenation looked harmless for as long as it did — but any rule that
  selects on document POSITION is true in one shape and dead in the other, and a
  rig photographing the wrong one cannot tell those apart. The section head's
  `> #paper-body > div:not([class]) > h2` leg is the first such rule.
* **A JPEG capture can write nothing at all.** Playwright's JPEG encoder emits
  a **zero-byte file, without throwing**, when a full-page capture exceeds
  JPEG's 65,535 px dimension cap — which a ~100-block paper at 2x can do
  (`hobby-hardening-capstone`, found 2026-08-12). The rig stats every file it
  writes and **fails hard** on anything under `MIN_SHOT_BYTES`. An `@1x`
  demotion retry used to sit in front of that fail; it was removed as untested
  code — see the `@1x` bullet under Deliberate limits.

## The theme pin

`render.exs` pins `data-bp-theme` to **`evergreen`** and asserts the pin equals
`Barkpark.Tenancy.default_theme/0`. `Layouts.bp_theme_attr/1` omits the
attribute when the theme is the default, so pinning the default reproduces the
default page byte-identically. A workspace on another theme (e.g. `fjord`)
drifts **colors only** — geometry and type are unaffected. If the product
default moves, the rig reds rather than silently re-baselining every shot.

## In CI — `.github/workflows/paper-rig.yml`

The rig runs in CI since `pe-w2-rig-ci-image-baselines`. Before that it was
wired into **nothing**: every assertion above was a laptop-only fact, and a
renderer or paper-CSS change reached `main` having been photographed by nobody.

| trigger | what runs |
|---|---|
| `push` to main / `pull_request` touching the renderer, `api/assets/paper-surface/**`, `bulldocs_live.ex` or `rig/**` | `fixture-list-check.sh`, then `gate.sh` on the default fixture — 8 cells, 5 DOM-content assertions each |
| `workflow_dispatch` with `check: true` | `gate.sh --panel --check` **inside the runner image** — the numeric oracle over the whole panel, diffed against the committed `baselines/*.report.json` |
| `workflow_dispatch` with `recapture: true`, or a `rig-recapture` LABEL on a pull request | `baseline.sh` over **every** committed fixture (its no-argument list is derived from `fixtures/*.json`, so this arm cannot fall behind the panel) **inside the runner image**, then `git diff --stat` and an upload of `baselines/` as an artifact |

The label route is not a convenience. `workflow_dispatch` is only dispatchable
once the workflow file is on the **default** branch, so the very capture that has
to happen before the first merge has no dispatch route at all; a label on the
pull request is the one trigger available to it.

Both trigger lists (`push.paths` and `pull_request.paths`) are byte-identical
on purpose: a glob on one side only is silent in both directions — on
`pull_request` only the gate goes dark at the merge, on `push` only it reds on
protected `main` where nobody can land the fix through.

The workflow is **advisory** and is deliberately absent from
`.github/required-checks.json`. It carries a workflow-level `paths:` filter, and
a filtered workflow emits no check run at all on a non-matching head — a
REQUIRED name from such a workflow reports `is expected.` forever and deadlocks
the pull request (honest-gates D18). Filtered + advisory is the consistent pair.

Playwright is installed globally and resolved through `PLAYWRIGHT_DIR`, which is
the first candidate `shoot.mjs` consults. Nothing under `js/` is installed for
that job: the rig needs a browser, not the SDK monorepo.

The PR arm does **not** pass `--check`. The committed `report.json` oracle is a
numeric diff, and until the baselines were re-captured in this image (see
below) a `--check` there would have compared a Linux run against macOS numbers
and reddened on font fallback rather than on a layout regression. It stays off
the PR arm even now that the baselines ARE Linux: `--check` re-shoots the whole
panel, and a host-dependent number is a thing to ASK about on demand, not a
thing every pull request must survive. The `check: true` dispatch input is that
question — `gate.sh --panel --check` in the same image the baselines came from,
which is the only host where a red there means a layout regression rather than
a font stack.

The PR arm does, however, run `fixture-list-check.sh` first (it is the first
thing `gate.sh` does). That one IS hermetic — no browser, no network, no
host-dependent number — so a pull request that lets `fetch-fixtures.sh`'s
default list fall behind `fixtures/*.json` reds a visible check.

### Which image produced the committed baselines

<!-- RECAPTURE-PROVENANCE -->

| | |
|---|---|
| image | `ubuntu-latest` = **`ImageOS=ubuntu24 ImageVersion=20260907.300.1`**, `PRETTY_NAME="Ubuntu 24.04.5 LTS"` |
| fonts on that image | **53** faces (`fc-list \| wc -l`) — no Iowan Old Style, no Source Serif 4 |
| captured by | `paper-rig.yml` run **34745476269** (`workflow_dispatch`, `recapture: true`) on `studio/rig-fixtures-refresh`, 2026-09-13 — the fixture refresh below. The run before it was **34642496728** on `studio/paper-rig-ci`, in the SAME image version, which is why nothing in this table moved except the run id |
| browser | Playwright **1.59.1** chromium, installed globally, resolved via `PLAYWRIGHT_DIR` |
| panel | 9 fixtures x light/dark x 1280/1920 = 36 JPEGs + 9 `report.json` |

**This is the whole point of the arm.** The previous panel was a macOS capture,
where the serif stack resolves to Iowan Old Style. Re-capturing the SAME
fixtures in the image above moved exactly the numbers the host controls and
nothing else — `heggemsnes-act` prose CPL `67.7 → 66.9`, `ingressRatio
`0.783 → 0.785`, caption width `400.4 → 400`, and the section-boundary `y`
offsets that follow from a different line box. Column width, band width, track
counts, paragraph counts and blocked-request counts did not move.

**The rule census moved on exactly one fixture, and this file said for a day
that it did not** (corrected 2026-09-13 against the committed diff of
`8dd49c0b4`, which is the oracle — the prose was not). `portabledoc-showcase`
went `rules.total 208 → 210` and `rules.byWeight.1 198 → 200`, identically on
all four shots; `heavyRules` did not move, so both new runs are hairlines. The
reason is the same line box as everything else in this paragraph: `census.mjs`
merges edges into visual runs at the "same y within a pixel" (§WHAT IS MERGED),
so two hairlines that shared a y with a neighbouring rule under Iowan Old Style
resolve to their own y in the Linux fallback and are counted separately. No
other fixture's census changed. That is a font-fallback delta too — but a
sentence claiming a key held is exactly where nobody looks again, so it is named
here rather than left as a blanket "did not move".

That is a font-fallback delta, measured rather than assumed — and it is why no
CPL or font-metric threshold may be pinned against a laptop capture.

`ingressRatio` is the one numeric arm the rig already asserts (`0.783 ± 0.01`).
The Linux value, **0.785**, sits inside that tolerance with ~0.008 of margin, so
the arm survives the host change untouched. No threshold is widened, narrowed or
added by the re-baseline.

Re-capture again with the `rig-recapture` label (or a `workflow_dispatch`), then
download the `rig-baselines-<run id>` artifact into `baselines/` and commit —
and update this table, because a panel whose image is unrecorded is a panel
nobody can reproduce.

## Baselines

The JPEGs in `baselines/` are **Git LFS** objects (`.gitattributes`,
task-8edf208dd6f16579); the `*.report.json` files stay plain text. To get the
pixels locally: `git lfs install && git lfs pull --include 'tooling/paper-excellence/rig/baselines/*'`.
`gate.sh`, with or without `--check`, reads only the reports, so it runs on
pointers. In CI only the re-capture arm checks out with LFS.

`baselines/` holds one panel per committed fixture — **45 files on 2026-09-12**,
and that number is derived, not decreed: `2 schemes x 2 widths x 9 fixtures = 36`
JPEGs plus one `report.json` each. Re-derive it rather than trusting this
sentence — `ls tooling/paper-excellence/rig/baselines | wc -l`, and
`bash tooling/paper-excellence/rig/fixture-list-check.sh` for the fixture count
it is a function of. Today the nine are: `agent-flight-recorder-charter`,
`design-probe`, `eight-minute-erasure`,
`heggemsnes-act`, `hobby-hardening-capstone`, `mechanical-spacing-doctrine`,
`paper-excellence-wave-2026-08-12`, `portabledoc-showcase`, `stat-partial-row`
— **full page**,
light and dark, at **1280 and 1920**, `deviceScaleFactor: 2`, JPEG q72, plus a
`*.report.json` per paper recording column width, **evidence-band width per
component, prose characters-per-line, document horizontal overflow, the air
+ rule at every section boundary, and the full rule census** (total, heavy,
per-weight histogram and every heavy rule with its owner), paragraph count, scale
and blocked-request count — and, per cell, the four **crown measurements**
(pe-w2-bl-device5-ratio-arm):

* **`ingressRatio`** — the canonical-text ingress/body CPL ratio, **asserted**
  at `0.783 ± 0.01` per cell (see the next section).
* **`toneSamples`** — the computed color, background and left-margin accent of
  every tone-classed callout/card variant present, per theme. This is the
  **marginal-color-as-verdict** device (crown D5/D21) measured rather than
  claimed: the verdict a callout or card carries IS the colour of its left
  margin, resolved through the existing `--bp-tone-*` / `--st-*` tokens — the
  device already ships on those tokens, **zero new tokens**, and this key is
  where a token remap or a dead tone class becomes a text diff.
* **`h2Px`** — the rendered font-size + weight of a prose h2 (36px/400 since the
  display-scale device, charter D29/D36 — was 27px/600; this key is where that
  move is a reviewable number).
* **`statTracks`** — the resolved grid track count of every `.bp-stats` strip
  (8 at 1920, 7 at 1280, 4 at 768, 1 at 360 today): the stat-density device's
  width signal. Absent elements record null-with-reason; a strip that is
  present but yields zero tracks **fails the run** — the measurement refusing
  to go vacuous.
* **`statRemainder`** — per `.bp-stats` strip: the resolved track count, the
  cell count, the number of EMPTY tracks in the last row (only a strip with two
  or more rows can have any — `auto-fit` collapses a track that is empty in
  every row, so a lone short row stretches to full width), and — when there
  are any — what `elementFromPoint` hits at the centre of the first empty track
  plus that element's computed background. The partial-last-row slab
  (task-0098ba55d2642545): the hairline grid used to be a rule-tinted container
  ground showing through 1px gaps, which painted every empty track as a solid
  slab. The seams are drawn per cell now and the container is transparent, so
  the probe **asserts** the hit is the strip's own container with a
  transparent background; a fixture that carries a partial row but yields no
  probe fails too (anti-vacuity). `stat-partial-row` is the committed fixture
  that has one at every panel width (11 cells — prime, so no track count
  divides it: 8+3 @1280, 9+2 @1920).

## The editorial measure band — 66-72 CPL (task-21b7dd42b946b64e)

The prose measure is asserted per cell in **characters per line**, and since the
Linux baselines landed the band is **66-72, inclusive at both ends** (it was
55-75 while the only numbers available were laptop numbers). Both ends are live
wherever the 660px column does NOT fill the viewport — every cell in the
committed panel. Where the column IS viewport-bound (360px), only the ceiling
applies: the phone sets the measure there, not the type (34.7 CPL).

The band is set against the committed Linux panel, not against a target:

| fixture | prose CPL (1280 / 1920) |
| --- | --- |
| `heggemsnes-act` | **66.9** — floor-binding, 0.9 spare |
| `design-probe` | 68.1 |
| `mechanical-spacing-doctrine` | 69.2 |
| `paper-excellence-wave-2026-08-12` | 70.6 |
| `portabledoc-showcase` | 70.7 / 71.1 |
| `hobby-hardening-capstone` | 70.8 |
| `eight-minute-erasure` | 71.1 |
| `stat-partial-row` | 71.8 |
| `agent-flight-recorder-charter` | **72.0** — ceiling-binding, **ZERO headroom** |

Proven in the image, not on a laptop: `paper-rig.yml` run
**34689409744** (`workflow_dispatch`, `check: true`, branch `studio/rig-cpl-band`)
ran `gate.sh --panel --check` under this band and closed
`panel: 9 fixtures committed, 9 attempted, 9 passed, 0 failed, 36 shots`, every
fixture's report-check reporting `0 differences`.

`agent-flight-recorder-charter` passes only because the comparison is `>`, not
`>=`. A 0.1 CPL font-metric shift in that fixture reds this arm. That cost is
accepted because the workflow is advisory and `--check` is dispatch-only; the
answer to a flap is to re-capture and RESTATE this table, never to widen the
ceiling.

**No allowlist.** The task asked for `portabledoc-showcase` to be allowlisted by
name as a below-band outlier. On this rig's instrument it measures 70.7/71.1 —
mid-band. The below-band claim is wave-1's different CPL instrument, which
disagrees with this one by up to 7.9 on the same paper
(`c318eed604:tooling/grip/ledger/ingress-ratio-arm-mutation-and-instrument-divergence-2026-08-17.md`).
An allowlist entry that can never match gates nothing while reading as coverage.

### Judging the band offline — `--band-check`

```bash
node tooling/paper-excellence/rig/shoot.mjs --band-check tooling/paper-excellence/rig/baselines/*.report.json
# → rig/shoot: band-check OK — 36 cell(s) in 9 report(s) inside the 66-72 editorial measure band
```

Same predicate as the live gate (`cplBandFailure`, one function, two callers —
two copies would drift and the offline arm would then prove nothing about the
gate a pull request runs). No browser, no renderer, no network: the band is the
one number here a reviewer edits by hand, and this is how a band edit is shown
to still be able to LOSE without a twenty-minute headless panel run. The
viewport width is read from the cell name's trailing `__<width>`; a cell name
without one is a hard failure, never a skip.

Mutation proof (2026-09-12, against temp copies; `baselines/` untouched):

| mutation | verdict |
| --- | --- |
| charter `proseCpl` 72.0 → 75.3 (the 720px-column defect's measured value) | exit 1, names `agent-flight-recorder-charter__light__1280` |
| charter `proseCpl` 72.0 → 72.4 | exit 1 — and 72.4 was **green** under the old 55-75, so the red belongs to the tightening |
| `heggemsnes-act` `proseCpl` 66.9 → 64.0 | exit 1 on the floor at a non-column-bound cell |
| unmutated copies of both | exit 0, "8 cell(s) … inside the band" |
| a cell renamed `…__light__wide` | exit 1 — "does not end in a viewport width" |

## The ingress-ratio arm

The opening ingress reads bigger than the body prose, and the relationship is
asserted as a **ratio of characters-per-line — the same canonical probe text
measured under both computed styles** (`INGRESS_RATIO = 0.783`, tolerance
`± 0.01`, per cell). Canonical text, never each element's own words: own-text
ratios are per-character sampling noise (0.759–0.821 healthy across the panel,
0.003 of margin at any threshold) while the canonical form reads 0.783 on every
fixture at every width with ~0.05 of margin per side.

The arm is **mutation-proven**: re-imposing the pre-#11626 `font-size: 1.28rem`
on `.bp-role-ingress` (the rem-frozen sizing that #11626 removed) moves every
cell to **0.880** and the run reds with
`canonical ingress/body CPL ratio measures 0.88, outside 0.783±0.01`. A fixture
that carries `.bp-role-ingress` but yields no sample is a **failure**, not a
skip — an arm that silently misses the element it was built for is the vacuous
green this rig exists to refuse.

A paper opens a section in one of **two shapes**, and both are measured:

* **heading** — a top-level level-2 heading. The section-head device sizes this
  one (92px of air over a 2px rule), and it is the only shape the gate asserts.
* **container** — a `section` BLOCK, which composes to a flex stack whose first
  child is a leading rule (`compose_section_stack/2`). Its eyebrow and h2 live
  *inside* the container, so no top-level selector reaches them and the device
  does not size it. Measured at **16px over a 1px rule** on `design-probe`.

The container shape is reported, never asserted — it is an open finding, and a
gate that held a committed fixture to a target nothing implements would be a
red with no fix behind it. `doubledRules` rides the same rule: it records
consecutive containers stacking a trailing and a leading rule (**32px apart** on
`design-probe`), which is a three-engine contract and not a stylesheet bug.

`inkOffCentre` was the third such finding and is now **asserted**. A
content-narrow table had a full-width perfectly-centred **box** whose **ink**
pinned to the band's left edge (290.6px of ink, 374.7px off the column axis on
`design-probe`) — a shape the box-centre assertion passes at 0. The band is a
ceiling now rather than an issue, so ink and box agree; the assertion exempts a
row whose ink is WIDER than its box, because that component is self-scrolling and
where its ink sits is a scroll position rather than a layout fact.

## The report check — the committed numbers as an oracle

```sh
bash tooling/paper-excellence/rig/gate.sh --check [fixture.json] [out-dir]
bash tooling/paper-excellence/rig/gate.sh --panel --check
node tooling/paper-excellence/rig/shoot.mjs --report-diff <baseline.report.json> <fresh.report.json>
```

`--check` re-captures under the **baseline env** (`SHOT_FORMAT=jpeg`,
`SHOT_QUALITY=72`, `SHOT_WIDTHS=1280,1920`) and diffs this run's `report.json`
against the committed `baselines/<slug>.report.json`, exiting nonzero on any
numeric drift. Until 2026-08-17 nothing did: the gate shot to a temp dir and
asserted, `baseline.sh` overwrote the repo, and the promise above that "a band
regression is a text diff in `report.json`" had no code behind it.

**Image byte counts are ignored, and only they.** The reports are otherwise
byte-reproducible on one host — all 7 fixtures re-shot on 2026-08-17 matched the
committed baselines across **4437** measured values with zero differences — but
one JPEG byte count differed ~1.5% across hosts while every measurement matched.
That is encoder noise, and bytes are already refused as an oracle above.
Everything else is a measurement: column width, evidence band per component,
prose CPL, section beats, doubled rules, the full rule census, paragraph count,
scale, blocked requests.

The check **can lose**, proven by mutation on a copy of
`baselines/design-probe.report.json`:

| copy | result |
|---|---|
| unperturbed | exit 0 — `247 measured values compared, 0 differences (4 image byte counts ignored)` |
| `shots[0].columnWidth` 660 → 661 | exit 1 — `1 measurement(s) drifted … shots[0].columnWidth: 660 → 661` |
| `shots[0].bytes` +99999 | exit 0 — encoder noise is not a layout fact |

A red here is a review item, not a re-baseline reflex: read the drifted numbers,
then `bash tooling/paper-excellence/rig/baseline.sh <slug>` **only** once the
change behind them is the intended one.

### The 2026-09-13 fixture refresh (task-abaff15e4d9e39a9)

`fetch-fixtures.sh` with no arguments refetched all **seven** published fixtures
(the two authored ones have no live paper — `fixture-list-check.sh` prints the
split). Four moved `source_rev` only; three carried real content drift, and the
panel was re-shot for it by run **34745476269**. Every `source_rev` in
`fixtures/` equals the live `_rev` on guerrilla at that head.

The whole moved set, by cause — **every one of them is fixture content; none is
a font or image delta**, because the recapture ran in the same
`ImageVersion=20260907.300.1` as the panel it replaced:

| moved report key | fixture | cause |
|---|---|---|
| `shots[0..3].rules.heavyRules[4].y` `3857.2 → 4179.4` (4 keys) | `heggemsnes-act` | content. The server now stamps `id` on nested `steps` children and the items are objects where the fixture held strings, so the step list draws taller and every boundary below it moves 322.2px |
| `shots[0..3].sectionBeats[0..10].skippedEmpty` `2 → 0` (44 keys) | `hobby-hardening-capstone` | content. The spacing-doctrine flip removed 28 empty `hhc-gap-*` paragraphs (97 → 69 blocks). They rendered as zero-height boxes the beat walk had to skip, so the skip count goes to zero and **no geometry moves at all** — its four JPEGs are byte-identical |
| *(none)* | `portabledoc-showcase` | `--report-diff` reports `1099 measured values compared, 0 differences`. It gained server-stamped `id`s on nested `card`/`columns` children, which do not draw. Its `light__1280` JPEG moved 310 bytes (2482711 → 2482401) — encoder noise, which the oracle already ignores |

`--report-diff` over the three: **4 + 44 + 0 = 48** drifted measurements out of
459 + 1087 + 1099 values compared. Eight of the 45 committed files moved.

**The measure band did not move.** `node shoot.mjs --band-check baselines/*.report.json`
→ `band-check OK — 36 cell(s) in 9 report(s) inside the 66-72 editorial measure
band`. Min **66.9** (`heggemsnes-act`) and max **72.0**
(`agent-flight-recorder-charter`) are unchanged, so the table above still reads
true and the ceiling still has zero headroom.

### The 2026-09-11 re-baseline (task-7b197c9b4bef6664)

The panel was last captured 2026-09-03 (`28ff345fe`) and the rig then died for a
week on the wrapper-parity tripwire (fixed by #17264), so nothing could
re-baseline. Every drifted class was reviewed against the commit that produced it
before the panel was re-shot; none was a reader defect:

| drifted measurement | cause |
|---|---|
| `rules.total` / `rules.byWeight.1` up on every fixture with stats or a table | **#15806** — `.bp-stat` gained a hairline border + radius (2 edges per tile) and `.bp-table` a full hairline frame; `tr:last-child .bp-table__td` lost its underline. On `design-probe`: 6 `bp-hr` + 3 table rules = 9 → 6 + 4 table + 8 stat = 18 |
| `statTracks` / `statRemainder[].tracks` 8 → 7 at 1280 only | **#15806** — `.bp-stats` gap 1px → 12px. `auto-fit minmax(140px,1fr)` over the 1180px band: ⌊1181/141⌋ = 8 → ⌊1192/152⌋ = 7. The 1360px band still yields 9 either way, which is why only the 1280 cells moved |
| `bandRows[].width` / `left` / `right` / `inkWidth` | **#15806** — the same table frame and stats gap; the stats strips lose 2px of ink to their cells' own borders (1180 → 1178) |
| `rules.heavyRules[].y` shifted a few px | downstream of the two above: every boundary below a re-sized table or stats strip moves with it |
| `sectionBeats[6]` on `eight-minute-erasure`: `container` 16px/1px → `heading` 92px/2px, `rules.heavy` 6 → 7 | **#15806** — compose drops a section container's leading rule pair when its first child is a heading, and the section-head device sizes that h2. The rig learned the shape in this change (see `STRUCTURAL_RULE_SELECTOR`) |
| `captionCpl` / `captionWidth` 453.5 → 400.4px | **#17088** — `figcaption` moved off ~200 bytes of inline system-ui italic onto the one `.bp-figcaption` rule (serif, roman). Different type, different measure |
| `blockedRequests` 3 → 1 on every cell | **#17235** — asciinema-player's CSS and JS are served from `/assets/` instead of `cdn.jsdelivr.net`. This is the PAGE asking for less off-host, not the rig blocking more: `shoot.mjs`'s rule is still "any host that is not 127.0.0.1" and has not changed |

`--panel` runs every `fixtures/*.json` in one command. Measured on 2026-08-17
(with the crown measurements in): all 7 pass, **56 shots / 1888 content
assertions** in the default four-width set, and **28 shots** under
`--panel --check`.

### `--panel` is a census, not a build gate (2026-09-11, task-ce0684110c7373f9)

Until 2026-09-11 the fixture loop ran under `set -e`: the FIRST failing fixture
aborted the whole command, every fixture behind it was never run, and — because
the only summary line came after the loop — a truncated run printed no summary
at all and read as complete. With a known-red fixture sorting mid-list, the back
half of the panel was structurally invisible and nothing said so.

`--panel` now keeps going. Every fixture runs, each gets one `PASS`/`FAIL`
verdict line, and the run closes with its own coverage:

```
rig/gate: --- panel census ---
rig/gate:   PASS  design-probe
rig/gate:   FAIL  hobby-hardening-capstone
rig/gate: panel: 9 fixtures committed, 9 attempted, 8 passed, 1 failed, 72 shots in …
```

The census prints from an `EXIT` trap, so even a hard abort names what it did
not reach (`N fixture(s) NOT REACHED — …`). The exit code is still nonzero when
anything failed — it is just deferred to the end. `--stop-on-first-failure`
restores the old fail-fast arm for callers who want a build gate.

The PASS line counts **this run's** shots, read from the `report.json` this run
wrote. `find`ing the out-dir counted every image ever left there, so a 7-fixture
loop over one out-dir reported `8/16/24/…` while each fixture wrote 8 — a number
that grows with the temp dir's history is not a measurement.

## The heavy-rule census

`census.mjs` counts the horizontal rules a reader can see, and it is the SAME
function on both sides of the comparison — the CLI runs it on the benchmark
artifact, `shoot.mjs` runs it on every rendered cell. A rule is a horizontal
border edge that is visible, inked and non-zero; a row of `th` cells merges into
the one underline a reader actually sees; vertical edges are excluded, because a
left edge is a margin accent (the artifact's own verdict device) and not a line
in the page's vertical rhythm.

```sh
# the artifact left the tree in #36780; read it from git first
git show 8d4b23550:tooling/paper-excellence/evidence/erasure.html > /tmp/erasure.html
node tooling/paper-excellence/rig/census.mjs \
  /tmp/erasure.html --structural ".sec-head, .declaration"
# → 59 rules, 8 HEAVY — 6 sec-head, 2 declaration frame
```

The artifact spends the heavy weight (2px) on 8 of 59 rules: its six section
openings and the two edges of its closing declaration frame. **That is the
hierarchy** — a thick line means a new argument starts here — and every heavy
rule a component draws costs the boundary its meaning. `shoot.mjs` attributes
every heavy rule to the element that drew it and fails on any that is not a
section head, so this is not a count that has to be re-blessed when a fixture
gains a section. Its twin lives in `design/check.mjs` Part M, which censuses the
stylesheet DECLARATIONS: the rendered arm is blind to a heavy rule on a class no
fixture happens to use, the declaration arm is blind to an inline style, and
neither subsumes the other.

`.bp-declaration` is deliberately **not** on the allowlist. No Barkpark block
emits the framed finale yet, and an allowlist entry that can never match reads as
coverage while gating nothing.

A section beat is measured from the last block that actually **paints**. The
Mechanical Spacing Doctrine authors vertical rhythm as empty paragraph blocks and
the engines emit nothing for them, so the stream carries a real but zero-height
`<div>` per gap. A zero-height box has no margins of its own and comes to rest
*inside* the collapsed margin run above the heading — measuring to it reported
69.6px of a 92px boundary on `hobby-hardening-capstone` until the walk skipped
back past it. The count skipped is recorded per boundary (`skippedEmpty`).

Deliberate limits, stated rather than hidden:

* **Format and widths are a weight decision.** The same panel is **166 MB** as
  full-page 2x PNG and **60 MB** in the committed shape. The 768 and 360 cells
  still run in the gate on every invocation; they are simply not carried in the
  repo. JPEG baselines are for human review and layout regression — quantization
  noise makes them unsuitable as an exact pixel-diff oracle.
* **1280 + 1920 replaced 1440** with `pe-w1-evidence-breakout`. The evidence
  band sits at its 1040px base from ~1120px of viewport up to 1600px and grows
  above that, so 1440 was the same picture as 1280 and no committed cell
  exercised the growth clause. The pair is the smallest panel carrying both ends
  of the band's range. It doubles the panel's weight, which is why the
  **numbers** moved into `report.json`: a band regression is a text diff there
  and needs no image comparison at all.
* **The JPEGs are carried once, the numbers are carried twice.** A new width has
  no counterpart on `main` to diff a picture against, so a change that
  introduces one commits the *measurements* first (captured on the unmodified
  tree) and the pictures with the change — the `report.json` diff is then a true
  before/after at identical paths, and the panel does not have to be stored
  twice to get one.
* **The `@1x` demotion branch is GONE** (removed with
  `pe-w2-bl-device5-ratio-arm`, 2026-08-17). It re-captured at 1x when a JPEG
  came back under `MIN_SHOT_BYTES`, and it **never fired**: zero `*@1x.*` files
  ever landed in `baselines/`, and `hobby-hardening-capstone` — the paper it was
  written for — photographs at **2x** in both formats (18.5 MB as PNG at 1920,
  and its committed JPEGs carry no suffix). Untested code is not a guard, so the
  code caught up with this README: the `MIN_SHOT_BYTES` stat check remains, and
  an under-size capture is now a plain hard red. If a paper ever genuinely
  clears the 65,535px cap, the rig fails loudly and the fix is a deliberate
  decision, not a silent scale change.
* **The legacy shots in `../evidence/shots/` are a different capture**:
  above-the-fold only, `deviceScaleFactor: 1`, 1440x1200, taken against
  guerrilla over the network. They are not comparable to these below the fold,
  and a panel that mixes them compares unlike captures.
* **Type metrics are host-dependent.** On macOS the paper's serif stack
  resolves to **Iowan Old Style**; `document.fonts.check('16px "Source Serif 4"')`
  is `false`. A Linux CI image has neither and falls further down the stack, so
  characters-per-line and font metrics differ by host. **Re-baseline inside the
  same image the gate runs in before pinning any numeric threshold.**
* Wikilinks, valuerefs, note-embeds and live-task blocks resolve through
  caller-supplied maps that the rig does not pin, so they render as fallbacks.

Refreshing a fixture is a content change and needs a re-baseline:

```sh
bash tooling/paper-excellence/rig/fetch-fixtures.sh <slug>
bash tooling/paper-excellence/rig/baseline.sh <slug>
```
