<!-- doc-tier: human | canonical-for: barkui-home | budget: 5000tok -->
# BarkUI

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/showroom-dark.png">
  <img alt="The button's section of the BarkUI showroom: every state, with its proof lights" src="docs/images/showroom-light.png">
</picture>

<sub>The pictures on this page still show the evergreen skin, from before neutral became the default; they are pending a retake (task-4cb4eb035ac1d799).</sub>

**One look for every Barkpark app.** BarkUI is meant to draw the parts our apps are made of, from buttons to page trees, and every block of a PortableDoc document, in one set of skins. What stands today: the sheet of skins, the parts the showroom lists, and the showroom check that proves each one. What is not built yet reads as planned, with no dates. It lives in Barkpark for now as the private package `@barkpark/barkui`.

## Vision

Barkpark Studio, Barkdown, Barkever, BarkBot and the Barkpark desk each draw their own controls and name their own colours today. BarkUI is to give them one set, and an app will pick a skin. Each skin file names a ground, an ink and an accent colour for light and for dark; the deriver works out the rest, and where a worked-out colour has to stay as it was, the skin pins it in `overrides` with a reason for each pin. BarkUI draws no accent colour: its main action and its focus ring are the skin's ink, and colour marks only a state.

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
**Tuesday 1 December.** The command list, the editor's command palette, the menubar and the tooltip joined the BarkUI showroom, each with its keyboard rows red on a planted break. The check now captures a stage taller than the phone view with an open list over it in pieces of the view, where before it gave up. It reads 2 parts at a time, and the menubar, which timed out at 360 s on main, read in 197 to 233 s. [The full day](../../../docs/news/2026-12-01.md)
- **Showroom:** the command list filters as you type; the menubar is one Tab stop moved by the arrows; the tooltip names each format button with its shortcut ([#31704](https://github.com/FRIKKern/barkpark/pull/31704), [#31691](https://github.com/FRIKKern/barkpark/pull/31691), [#30683](https://github.com/FRIKKern/barkpark/pull/30683))
- **Check:** a tall phone stage with an open list is shot in pieces of the view; 2 parts at a time, no part over two thirds of its limit ([#31868](https://github.com/FRIKKern/barkpark/pull/31868), [#33365](https://github.com/FRIKKern/barkpark/pull/33365))

**Monday 30 November.** The toolbar, the editor's format bar, and the popover, the editor's link box, joined the BarkUI showroom, each with its keyboard rows red on a planted break. The tabs and the segmented control now show UI SDK's own sliding indicator. The check measures a stage where it stands after the page's first full-page shot, and its style guard lets through the sheets UI SDK writes itself. [The full day](../../../docs/news/2026-11-30.md)
- **Showroom:** the toolbar and the popover, read in every skin, scheme and at phone width; the tabs' and segmented control's indicator slides to the chosen item ([#30686](https://github.com/FRIKKern/barkpark/pull/30686), [#30545](https://github.com/FRIKKern/barkpark/pull/30545), [#29024](https://github.com/FRIKKern/barkpark/pull/29024))
- **Check:** a stage moved by the first full-page shot is shot where it stands; UI SDK's own hidden and popover sheets pass, a rule written into them fails by name ([#30938](https://github.com/FRIKKern/barkpark/pull/30938), [#30939](https://github.com/FRIKKern/barkpark/pull/30939))
<!-- news:end -->

## Where things stand

The showroom is the one home for which parts exist and what is proven for each: `pnpm run build`, then open `dist/showroom/index.html`. How far each milestone has come is on the [roadmap](docs/ROADMAP.md#where-things-stand). The block below is written by `node build/status.mjs`; [QUALITY.md](QUALITY.md#docs) says when it runs and what guards it.

<!-- status:start -->
| What | Read from the files |
|---|---|
| Skins in the sheet | 6: neutral, evergreen, charple, ember, fjord, iris |
| Surfaces a part can sit on | 4: base, raised, sunken, inverse |
| Colour names in the sheet | 15 `--ui-*` (UI SDK's), 211 `--bark-*` (BarkUI's own) |
| UI SDK | `@ui-sdk/core` and `@ui-sdk/web` 0.1.0-beta.10, pinned to that exact version |

Read from the sheet and package.json; last changed on 2026-12-02.
<!-- stamp: adc3d76d671c0d2d -->
<!-- status:end -->

| ember, dark | fjord, light |
|---|---|
| ![The button in the ember skin, dark](docs/images/showroom-ember-dark.png) | ![The button in the fjord skin, light](docs/images/showroom-fjord-light.png) |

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
parts/       one folder per part; the build, the check and the tests find parts here
tests/       the fast tests
docs/        roadmap, the part folder and the check, decisions, pictures
```

Outside this folder: the colour source in `design/` and the sheet it writes, `api/priv/barkui/tokens.css`.

## Run it

Node 22 and pnpm, from the repo root.

```sh
cd js && pnpm install && cd packages/barkui
pnpm run build             # dist/showroom/index.html; opens from disk, no server
pnpm run check             # press every part in headless Chromium and light the page
pnpm test                  # the fast tests
node build/pictures.mjs    # retake every picture these pages show (after build and check)
gh workflow run barkui-readme-capture.yml --ref <branch>   # the same on a hosted runner; commit its artifact
node build/status.mjs      # refresh the block above from the sheet and package.json
node build/board.mjs <goal-task-id>   # refresh the roadmap's block from the board (needs bp)
node ../../../design/emit.mjs --write   # rewrite the sheet after a skin changes
```

Up to 40 parts, a new part is its folder and a changeset. What a part folder needs, what each light reads and how the check runs in CI: [docs/PARTS.md](docs/PARTS.md).

## When BarkUI leaves home

BarkUI grows up inside Barkpark for now. What holds it here, what would make it leave and what would move are in [0007](docs/decisions/0007-incubated-in-barkpark.md).
