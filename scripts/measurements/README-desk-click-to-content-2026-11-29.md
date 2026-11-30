# Desk click-to-content, before and after S1 (2026-11-29)

Task `task-9ab81c8272e0aa6b`, plan `/papers/desk-schema-skeleton` (section "Desk feels instant", S1).

## What is measured

`desk-click-to-content.mjs` times a desk row click from its `click` event to the first animation
frame where the clicked document's pane holds the editor (`data-pane-editing`) and no bones.

- **cold**: a new browser per click (no HTTP cache, new socket), on a document no earlier click opened.
- **warm**: one page re-opens documents it opened before.
- **-hover**: the pointer rests 300 ms on the row before the click.

Local test-env server (`MIX_ENV=test`, port 4741), headless Chrome at 1400 × 860, 30 seeded
`spd_post` documents. Two runs of 10 clicks per series. Other headless Chromes were running on the
machine. Data: `desk-click-to-content-main-2026-11-29.json` (before) and
`desk-click-to-content-s1-2026-11-29.json` (after, on #29492).

## Numbers (median / p90, ms; one row per run)

| Series | main 8c15f6617f | S1 |
|---|---|---|
| cold | 85 / 105, 109 / 241 | 100 / 299, 90 / 117 |
| cold-hover | 69 / 93, 81 / 110 | 68 / 107, 59 / 116 |
| warm | 67 / 123, 49 / 61 | 38 / 104, 38 / 83 |
| warm-hover | 55 / 85, 50 / 82 | 39 / 76, 42 / 63 |

The warm medians dropped from 49–67 ms to 38 ms. The cold clicks did not change within the noise.
The first click of a new page is dominated by other first-load costs.

On the server, the editor load runs 9 queries instead of 15, and 2 `documents` reads instead of 5
(`desk_editor_build_test.exs`).

## What this does not say

- These numbers have no network round trip. The spd-w18 baseline
  (`README-spd-w18-desk-click-cold10-2026-09-22.md`) is a different quantity: press to URL patch,
  on guerrilla. A guerrilla run of this script waits on the owner's ruling on a prod sign-in.
- Ten clicks per series on a shared machine: a p90 is the 9th of 10 values, and moves by tens of
  milliseconds between runs.
