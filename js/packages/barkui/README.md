<!-- doc-tier: human | canonical-for: barkui-home | budget: 5000tok -->
# BarkUI

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/showroom-dark.png">
  <img alt="The button's section of the BarkUI showroom: every state, with its proof lights" src="docs/images/showroom-light.png">
</picture>

<sub>The showroom pictures are pending a retake (task-ab8cf7d42c1e9ca9).</sub>

**One look for every Barkpark app.** BarkUI is meant to draw the parts our apps are made of, from buttons to page trees, and every block of a PortableDoc document, in one set of skins. What stands today: the sheet of skins, the parts the showroom lists, and the showroom check that proves each one. What is not built yet reads as planned, with no dates. It lives in Barkpark for now as the private package `@barkpark/barkui`.

## Vision

Barkpark Studio, Barkdown, Barkever, BarkBot and the Barkpark desk each draw their own controls and name their own colours today. BarkUI is to give them one set, and an app will pick a skin. Each skin file names a ground, an ink and an accent colour for light and for dark; the deriver works out the rest, and where a worked-out colour has to stay as it was, the skin pins it in `overrides` with a reason for each pin. Each skin has one colour of its own, its primary: it draws the main action, the focus ring and the highlighted row. The default skin, neutral, is pure ink on paper, so there its primary is the ink.

UI SDK supplies the behaviour: focus, menus, trees, grids, drag. BarkUI supplies the look and follows UI SDK's own way of naming parts, states and colours ([0001](docs/decisions/0001-ui-sdk-names-are-the-contract.md)). The plan: PortableDoc keeps what a document is and BarkUI draws it ([0002](docs/decisions/0002-barkui-draws-portable-doc-defines.md)); a table in a document and a table in an app become one part ([0003](docs/decisions/0003-a-block-is-a-part.md)).

No app moves before the step written in [0004](docs/decisions/0004-ready-before-any-switch.md). Then apps will move a screen at a time, and a new look will be a change of skin.

## What we get

| Reward | Milestone |
|---|---|
| One colour source writes every skin under UI SDK's names | M2 |
| One page shows every part in every skin, light and dark, and what is proven for it | Ready |
| The editor's menus and Barkdown's page tree run on BarkUI parts | M3 |
| A table in a document and a table in an app are one part | M4 |
| Studio, Barkdown, Barkever, BarkBot and the Barkpark desk wear one look | M5 |
| New app designs that separate kits could not carry | M6 |

## News

The daily news run fills this block from merged work that touches BarkUI. Nothing here is written by hand.

<!-- news:start -->
**Wednesday 9 December.** BarkUI buttons, password toggles and number steppers keep labels and icons readable as light and dark schemes change. One showroom page now combines the browser results for every component, and checks name overlap or timeouts when a demo fails. [The full day](../../../docs/news/2026-12-09.md)
- **Readable controls:** Switch labels and fills together, keep pressed fills visibly tinted, and measure painted colors. ([#36182](https://github.com/FRIKKern/barkpark/pull/36182), [#36266](https://github.com/FRIKKern/barkpark/pull/36266), [#36283](https://github.com/FRIKKern/barkpark/pull/36283), [#36184](https://github.com/FRIKKern/barkpark/pull/36184), [#36217](https://github.com/FRIKKern/barkpark/pull/36217), [#36188](https://github.com/FRIKKern/barkpark/pull/36188))
- **One showroom report:** See every component on one proof page and identify paint from neighboring stages. ([#36258](https://github.com/FRIKKern/barkpark/pull/36258), [#36170](https://github.com/FRIKKern/barkpark/pull/36170), [#36291](https://github.com/FRIKKern/barkpark/pull/36291))
- **Browser checks:** Check slider orientation and scroll behavior, put deadlines on stalled pages, and trim work on unrelated changes. ([#36219](https://github.com/FRIKKern/barkpark/pull/36219), [#36166](https://github.com/FRIKKern/barkpark/pull/36166), [#36295](https://github.com/FRIKKern/barkpark/pull/36295), [#36320](https://github.com/FRIKKern/barkpark/pull/36320), [#36316](https://github.com/FRIKKern/barkpark/pull/36316))

**Tuesday 8 December.** 14 merges touched BarkUI. Status chips choose light or dark text to reach 4.5:1, and the component checks measure checkbox and radio marks against a 3:1 floor. Desk tools share navigation that carries the active workspace, dataset and view. [The full day](../../../docs/news/2026-12-08.md)
- **Contrast and controls:** Measure the marks on filled controls and compare the live checkbox with its checked example. ([#33263](https://github.com/FRIKKern/barkpark/pull/33263), [#36168](https://github.com/FRIKKern/barkpark/pull/36168), [#36169](https://github.com/FRIKKern/barkpark/pull/36169), [#36167](https://github.com/FRIKKern/barkpark/pull/36167))
- **Navigation and defaults:** Switch among Desk tools without losing scope. A base sheet gives Barkifacts defaults for text, tables, forms and code. ([#36239](https://github.com/FRIKKern/barkpark/pull/36239), [#36230](https://github.com/FRIKKern/barkpark/pull/36230))
- **Component checks:** Run checks against the whole showroom and capture fractional screenshot crops from the full page. ([#36172](https://github.com/FRIKKern/barkpark/pull/36172), [#36220](https://github.com/FRIKKern/barkpark/pull/36220), [#36218](https://github.com/FRIKKern/barkpark/pull/36218))
<!-- news:end -->

## Where things stand

The showroom is the one home for which parts exist and what is proven for each: `pnpm run build`, then open `dist/showroom/index.html`. How far each milestone has come is on the [roadmap](docs/ROADMAP.md#where-things-stand). The block below is written by `node build/status.mjs`; [QUALITY.md](QUALITY.md#docs) says when it runs and what guards it.

<!-- status:start -->
| What | Read from the files |
|---|---|
| Skins in the sheet | 6: neutral, evergreen, charple, ember, fjord, iris |
| Surfaces a part can sit on | 4: base, raised, sunken, inverse |
| Colour names in the sheet | 15 `--ui-*` (UI SDK's), 217 `--bark-*` (BarkUI's own) |
| UI SDK | `@ui-sdk/core` and `@ui-sdk/web` 0.1.0-beta.10, pinned to that exact version |

Read from the sheet and pnpm-workspace.yaml. Last changed on 2026-12-10.
<!-- stamp: 01c02585d5891153 -->
<!-- status:end -->

| ember, dark | fjord, light |
|---|---|
| ![The button in the ember skin, dark](docs/images/showroom-ember-dark.png) | ![The button in the fjord skin, light](docs/images/showroom-fjord-light.png) |

[Pressed soft fills in every skin, scheme and surface](docs/images/pressed-soft.png). To retake the swatches from the built sheet, run `pnpm run shots docs/images --pressed-soft` after building the showroom.

## Where things live (one fact, one home)

| What | Where |
|---|---|
| Why, the plan, the order of work, the contests and trials | Barkpark Paper `/papers/barkui-plan` |
| Milestones, and how far each has come | [`docs/ROADMAP.md`](docs/ROADMAP.md) |
| Decisions | [`docs/decisions/`](docs/decisions/), one page each |
| What the lights mean; when a part counts as ready | [`QUALITY.md`](QUALITY.md) |
| What a part folder holds and what the check does with it | [`docs/PARTS.md`](docs/PARTS.md) |
| Which parts exist and what is proven for each | The showroom, built from [`parts/`](parts/) |
| The colour source: each skin's colours and pins | [`design/themes/`](../../../design/themes/), derived by [`design/derive.mjs`](../../../design/derive.mjs) |
| The name table: today's colour slots to `--ui-*` and `--bark-*` | [`design/emit/barkui.mjs`](../../../design/emit/barkui.mjs), with its surfaces and states beside it |
| The sheet (generated; never edited) | [`api/priv/barkui/tokens.css`](../../../api/priv/barkui/tokens.css) |
| Base styles and the one focus ring | [`css/base.css`](css/base.css) |
| The checks | [`check/`](check/) in a browser, [`tests/`](tests/) without one; in CI the fast tests by `.github/workflows/js-tests.yml`, the browser check by `.github/workflows/barkui.yml`, one job per group of parts |
| The blocks on these pages | [`build/status.mjs`](build/status.mjs) from the files; [`build/board.mjs`](build/board.mjs) from the task board |
| The pictures on these pages | [`build/pictures.mjs`](build/pictures.mjs), on a hosted runner by `.github/workflows/barkui-readme-capture.yml`, run by hand |
| Status, who does what | The BarkUI goal on Barkpark's task board |

## Layout

```
build/       the showroom page, part discovery, the page blocks, the pictures
check/       the browser check, its selftest, the surfaces shot
css/         base styles: the page ground, type and the one focus ring
fonts/       the faces, self-hosted with their licences: Geist, Geist Mono, Source Serif 4
parts/       one folder per part; the build, the check and the tests find parts here
sdk/         the four behavior families and the UI SDK asset readers
tests/       the fast tests
docs/        roadmap, the part folder and the check, decisions, pictures
```

Outside this folder: the colour source in `design/` and the sheet it writes, `api/priv/barkui/tokens.css`.

## Run it

Node 22 and pnpm, from the repo root.

```sh
cd js && pnpm install && cd packages/barkui
pnpm run build             # dist/showroom/index.html; opens from disk, no server
pnpm run check             # press every part in headless Chromium, group by group, and light the page
pnpm test                  # the fast tests
node build/pictures.mjs    # retake every picture these pages show (after build and check)
gh workflow run barkui-readme-capture.yml --ref <branch>   # the same on a hosted runner; commit its artifact
node build/status.mjs      # refresh the block above from the sheet and workspace pin
node build/board.mjs <goal-task-id>   # refresh the roadmap's block from the board (needs bp)
node ../../../design/emit.mjs --write   # rewrite the sheet after a skin changes
```

Up to 40 parts, a new part is its folder and a changeset when it uses a registered behavior. What a part folder needs, what each light reads and how the check runs in CI: [docs/PARTS.md](docs/PARTS.md).

## React

Button, text field, select, dialog, menu and tabs are available from
`@barkpark/barkui/react`. The components render UI SDK's light-DOM elements.
Compose them with the same slots and native controls shown in each part's
`example.html`. React 19 passes refs and native custom-event handlers such as
`onaction` to those elements.

Build BarkUI before importing its generated styles in an app:

```tsx
import '@barkpark/barkui/tokens.css'
import '@barkpark/barkui/styles.css'
import { Button } from '@barkpark/barkui/react'

export function SaveDraft({ save }: { save: () => void }) {
  return (
    <Button onaction={save}>
      <button type="button" data-slot="button" data-variant="solid">Save draft</button>
    </Button>
  )
}
```

The showroom opens on the React face of these six parts. Use **Face** to
switch to Web in the same view. Both faces use the same markup examples,
styles and proof lights.

## When BarkUI leaves home

BarkUI grows up inside Barkpark for now. What holds it here, what would make it leave and what would move are in [0007](docs/decisions/0007-incubated-in-barkpark.md).
