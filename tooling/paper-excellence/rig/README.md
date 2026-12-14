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
to **absolute** paths before it `cd`s into `api/`, because `render.exs`
`File.read!`s the path verbatim from there.

| file | what it does |
|---|---|
| `render.exs` | renders a fixture through the real `PortableDoc.Render` + the real bulldocs layout |
| `shoot.mjs` | serves the rendered page on loopback and photographs it, asserting DOM content |
| `census.mjs` | the heavy-rule census — one measurement function, run on the artifact AND on a rendered paper |
| `gate.sh` | render + shoot a committed fixture (`heggemsnes-act` by default, `--panel` for all); nonzero on any content failure |
| `baseline.sh` | the same path, writing into `baselines/` so a refresh is a reviewable diff; its no-argument slug list is derived from `fixtures/*.json` |
| `fetch-fixtures.sh` | pulls paper blocks from Barkpark via `bp` and rewrites `fixtures/*.json`; its no-argument list is every fixture carrying a `source_rev` (published), never one carrying `_source` (authored, `bp doc get` would 404). `--list` prints that set without the network |
| `fixture-list-check.sh` | run by `gate.sh` on every run, hermetically: every fixture carries exactly one of `source_rev` / `_source`, and `fetch-fixtures.sh --list` equals a second derivation of the published set written in node |
| `fixtures/` | each fixture is **published** (stamped with its `source_rev`) or **authored** (`_source`, no live paper); `fixture-list-check.sh` prints the split |
| `baselines/` | the committed panel (see §Baselines) |

The fetch list is derived, not typed, because a typed list silently skipped new
fixtures twice; `fixture-list-check.sh` reds if it is ever typed back.

## How it stays hermetic

`render.exs` runs under `cd api && MIX_ENV=test mix run --no-start`: only
`:phoenix`, a PubSub and the endpoint start (`server: false`), never the Repo.

`shoot.mjs` serves the page from a temp dir on **port 0** and aborts every
request whose host is not `127.0.0.1`. Playwright comes from `$PLAYWRIGHT_DIR`,
else `js/node_modules/node_modules/playwright` in this or the primary checkout.
No absolute machine path appears in this directory.

## What the rig asserts (and what it does not)

Five assertions per cell, all on **DOM content**, never on an HTTP status — a
squatted port can answer `200` with unrelated JSON:

1. `main.bp-paper-article` exists,
2. it still carries `bp-paper-surface`,
3. at least one paragraph is inside it,
4. its computed `max-width` is not `none` (a dead `.bp-paper-shell` rule leaves
   the paper at body width and makes every typography number wrong),
5. the written image file is a real image (see the JPEG trap below).

**Excluded from every assertion**, because the network is blocked:
`diagram`/mermaid and `asciicast` blocks (both hydrate from a CDN) and remote
images. Typography and geometry are unaffected; those blocks simply do not draw.

### Traps the code is shaped around

* **`render_html/2` is the wrong door**: handed a `blocks` list it returns a
  CSS-only shell with no prose. The rig uses `render_block/2`, as the reader does.
* **The wrapper and stream items are not in the layout.** The rig adds the
  `<main class="bp-paper-shell bp-paper-surface bp-paper-article">` wrapper and
  the per-block `<div id data-block-id>` stream items, and asserts both against
  `bulldocs_live.ex`, so LiveView drift reds here. Position selectors (the
  section head's `> #paper-body > div:not([class]) > h2`) depend on that shape.
* **A JPEG capture can write nothing.** Playwright writes a **zero-byte file,
  without throwing**, past JPEG's 65,535 px cap, so the rig fails hard under
  `MIN_SHOT_BYTES`.

## The theme pin

`render.exs` pins `data-bp-theme` to **`evergreen`** and asserts the pin equals
`Barkpark.Tenancy.default_theme/0`. The layout omits the attribute for the
default theme, so the pin reproduces the default page byte for byte. If the
product default moves, the rig reds instead of silently re-baselining.

## In CI — `.github/workflows/paper-rig.yml`

| trigger | what runs |
|---|---|
| `push` to main / `pull_request` touching the renderer, `api/assets/paper-surface/**`, `bulldocs_live.ex` or `rig/**` | `fixture-list-check.sh`, then `gate.sh` on the default fixture |
| `workflow_dispatch` with `check: true` | `gate.sh --panel --check` **inside the runner image**, diffed against `baselines/*.report.json` |
| `workflow_dispatch` with `recapture: true`, or a `rig-recapture` label on a pull request | `baseline.sh` over every fixture inside the runner image, then `git diff --stat` and an upload of `baselines/` as an artifact |

* **The label route** exists because `workflow_dispatch` only works once the
  workflow is on the default branch.
* **Both path lists are identical**: a glob on one side only goes dark at merge
  or reds on protected `main`.
* **Advisory, not required.** A `paths:`-filtered workflow emits no check run on
  a non-matching head, so a required name from it would wait forever.
* **The PR arm does not pass `--check`**: it re-shoots the whole panel on
  host-dependent numbers, a question to ask on demand in the baseline image.

## Baselines

The JPEGs in `baselines/` are **Git LFS** objects (`.gitattributes`); the
`*.report.json` files stay plain text. To get the pixels:
`git lfs install && git lfs pull --include 'tooling/paper-excellence/rig/baselines/*'`.
`gate.sh`, with or without `--check`, reads only the reports, so it runs on
pointers. In CI only the re-capture arm checks out with LFS.

The panel is one set per fixture: **full page**, light and dark, at **1280 and
1920**, `deviceScaleFactor: 2`, JPEG q72, so `2 x 2 x fixtures` JPEGs plus one
`report.json` each (`ls baselines | wc -l`; do not trust a typed count). Each
report records column width, evidence-band width per component, prose CPL,
document overflow, the air + rule at every section boundary, the full rule
census (total, heavy, per-weight histogram, every heavy rule with its owner),
paragraph count, scale, blocked requests, and per cell:

* **`ingressRatio`** — asserted (see §The ingress-ratio arm).
* **`toneSamples`** — colour, background and left-margin accent of every
  tone-classed callout/card, per theme, so a token remap is a text diff.
* **`h2Px`** — font size and weight of a prose h2.
* **`statTracks`** — grid track count of every `.bp-stats` strip; zero tracks
  on a present strip fails the run.
* **`statRemainder`** — empty tracks in a strip's last row, and an asserted
  probe that the gap shows the strip's transparent container, not a painted
  slab (`stat-partial-row` has a partial row at every width).

### Which image produced the committed baselines

<!-- RECAPTURE-PROVENANCE -->

| | |
|---|---|
| image | `ubuntu-latest` = **`ImageOS=ubuntu24 ImageVersion=20260907.300.1`**, `PRETTY_NAME="Ubuntu 24.04.5 LTS"` |
| fonts on that image | **53** faces (`fc-list \| wc -l`) — no Iowan Old Style, no Source Serif 4 |
| captured by | `paper-rig.yml` run **34745476269** (`workflow_dispatch`, `recapture: true`) |
| browser | Playwright **1.59.1** chromium, installed globally, resolved via `PLAYWRIGHT_DIR` |

The workflow's "Record the runner image" step prints the first row. After a
re-capture, commit the `rig-baselines-<run id>` artifact into `baselines/` and
update this table: a panel with an unrecorded image cannot be reproduced.

## The editorial measure band — 66-72 CPL

Prose measure is asserted per cell in characters per line, **66-72 inclusive**.
Both ends apply wherever the 660px column does not fill the viewport (every
committed cell); where it does (360px) only the ceiling applies. The band is set
against the committed Linux panel: `heggemsnes-act` sits on the floor (66.9) and
`agent-flight-recorder-charter` on the ceiling (72.0, zero headroom, passing
only because the comparison is `>`). A flap there is answered by re-capturing,
never by widening the band.

`shoot.mjs --band-check baselines/*.report.json` judges the band offline (no
browser or network) with the gate's own `cplBandFailure`. The width comes from
the cell name's trailing `__<width>`; a name without one fails.

## The ingress-ratio arm

The ingress is asserted as a **ratio of characters per line for the same
canonical probe text** under the ingress and body styles (`INGRESS_RATIO =
0.783 ± 0.01`, per cell). Each element's own words would be sampling noise; the
canonical form reads the same on every fixture and width. Re-imposing a frozen
`font-size: 1.28rem` on `.bp-role-ingress` moves every cell to 0.880 and reds. A
fixture that carries `.bp-role-ingress` but yields no sample fails.

A section opens as a top-level **heading** (92px of air over a 2px rule,
asserted) or as a `section` **container** (`compose_section_stack/2`, reported
only, since the section-head device does not reach inside it; `doubledRules`
records stacked trailing + leading rules).

`inkOffCentre` is asserted: a table's ink must sit on the column axis, not just
its box. A row whose ink is wider than its box is exempt (it scrolls).

## The report check — the committed numbers as an oracle

```sh
bash tooling/paper-excellence/rig/gate.sh --check [fixture.json] [out-dir]
node tooling/paper-excellence/rig/shoot.mjs --report-diff <baseline.report.json> <fresh.report.json>
```

`--check` re-captures under the baseline env (`SHOT_FORMAT=jpeg`,
`SHOT_QUALITY=72`, `SHOT_WIDTHS=1280,1920`) and diffs `report.json` against the
committed one, exiting nonzero on any drift. This is what makes "a band
regression is a text diff in `report.json`" true.

**Image byte counts are ignored, and only they.** Reports are byte-reproducible
on one host, but a JPEG byte count moves slightly across hosts while every
measurement matches — encoder noise. Everything else is a measurement.

A red is a review item: re-baseline only once the change behind it is intended.

### `--panel` is a census, not a build gate

`--panel` keeps going past a failing fixture, prints one `PASS`/`FAIL` line
each and a coverage line from an `EXIT` trap (so an abort names what it missed),
and exits nonzero if anything failed. `--stop-on-first-failure` is fail-fast.

## The heavy-rule census

`census.mjs` counts the horizontal rules a reader can see, with the SAME
function on both sides: the CLI runs it on a benchmark artifact, `shoot.mjs` on
every rendered cell. A rule is a visible, inked, non-zero horizontal border
edge; a row of `th` cells merges into one underline; vertical edges are excluded
(a left edge is a margin accent, not page rhythm).

```sh
node tooling/paper-excellence/rig/census.mjs <artifact.html> --structural ".sec-head, .declaration"
```

The heavy (2px) weight belongs to section openings only: a thick line means a
new argument starts. `shoot.mjs` fails on any heavy rule not drawn by a section
head. Its twin, `design/check.mjs` Part M, censuses stylesheet declarations;
each arm sees what the other cannot.

A section beat is measured from the last block that **paints**. Empty paragraph
blocks (vertical rhythm in the Mechanical Spacing Doctrine) leave zero-height
`<div>`s that sit inside the collapsed margin above a heading, so the walk skips
them and records the count as `skippedEmpty`.

## Deliberate limits

* **Format and widths are a weight decision** (~166 MB as 2x PNG, ~60 MB as
  committed). The 768 and 360 cells run in the gate but are not committed.
  JPEGs are for human review, not a pixel-diff oracle.
* **1280 + 1920** is the smallest pair carrying both ends of the evidence band
  (flat from ~1120px to 1600px, growing above).
* **A new width commits its measurements first**, then its pictures with the
  change, so the `report.json` diff is a true before/after.
* **No scale fallback.** An under-size capture is a hard red; if a paper ever
  clears the 65,535px cap, the fix is a deliberate decision, not a silent 1x
  retry.
* **Older fold-only shots are not comparable.** Earlier evidence shots were
  above the fold at 1x against a live server; this panel is full page at 2x.
* **Type metrics are host-dependent.** On macOS the serif stack resolves to
  Iowan Old Style; a Linux image has neither that nor Source Serif 4, so CPL and
  font metrics differ by host. **Re-baseline inside the image the gate runs in
  before pinning any numeric threshold.**
* Wikilinks, valuerefs, note-embeds and live-task blocks resolve through
  caller-supplied maps the rig does not pin, so they render as fallbacks.

Refreshing a fixture is a content change and needs a re-baseline:

```sh
bash tooling/paper-excellence/rig/fetch-fixtures.sh <slug>
bash tooling/paper-excellence/rig/baseline.sh <slug>
```
