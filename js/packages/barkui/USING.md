<!-- doc-tier: human | canonical-for: barkui-using | budget: 3200tok -->
# How to use BarkUI

For an app that serves plain files, with no build step. One folder, linked as it is.

```
barkui/                   put the whole folder in your app's static files
├── tokens.css            ◄─ 1  every skin, surface and depth
├── fonts.css             ◄─ 2  the faces; loads fonts/ itself
├── barkui.css            ◄─ 3  base styles and every part
├── glyphs.css            ◄─ 4  pixel glyphs as masks (only if you draw them)
├── glyphs.mjs            ◄─    the same glyphs for scripts
├── barkui-tools.css      ◄─    instead of 1 and 3, for tools on top of another page
├── fonts/  marks/  licences/
├── check.py              ◄─    run it in your app's tests
├── USING.md  CHANGELOG.md
└── manifest.json         the version, the load order, each file's size and sha256
```

## Get the folder

- **From a release:** download `barkui-<version>.zip` from the `barkui-v<version>` release of FRIKKern/barkpark and unzip it into a folder of its own, such as `static/barkui/`.
- **From the source:** `pnpm --filter @barkpark/barkui build:dist` writes it to `js/packages/barkui/dist/v1/`; add `--zip` for the zip beside it.
  With uncommitted changes, `--zip` adds the archive's SHA-256 to its name (`barkui-<package-version>-<commit>-dirty-<sha256>.zip`) and keeps earlier zips beside it.

The version is the package version and the Barkpark commit it was built from, such as `0.0.0-bc1942da70`.

## Load it

Link the sheets in the numbered order, before any sheet of your own. Keep the folder whole: `fonts.css` finds `fonts/` beside it. The look needs no script.

```html
<link rel="stylesheet" href="/barkui/tokens.css">
<link rel="stylesheet" href="/barkui/fonts.css">
<link rel="stylesheet" href="/barkui/barkui.css">
<link rel="stylesheet" href="/barkui/glyphs.css">
<link rel="stylesheet" href="/app.css">
```

## Pick a skin and a scheme

Set these on `<html>`, or on any element to change just that part of the page. The nearest one wins.

| Attribute | Values | Default |
|---|---|---|
| `data-skin` | `neutral`, `evergreen`, `charple`, `ember`, `fjord`, `iris` | `neutral` |
| `data-color-scheme` | `light`, `dark`, `system` | follows the device |
| `data-surface` | `base`, `raised`, `sunken`, `inverse` | `base` |
| `data-depth` | `-2`, `-1`, `1`, `2`, `3` | none |
| `data-corner` | `soft`, `stitch`, `round`, `square` (knit), `smooth` (6px, uncut) | `soft` |
| `data-look` | `clean`: calm and exact, drawn after [BarkOS](https://github.com/FRIKKern/barkos); `retro`: a distinct knit look with stepped boxes and framed choices. Pages that used `retro` to restore the default inside `clean` now get these controls instead. On a square page other parts, including select, stay square inside retro. The six retro parts use a 4px cut unless a corner is set on the look or closer to the part. Both looks cover six parts so far (button, segmented control, text field, menu, popover, toolbar), 44px to press under a finger, and one may stand inside the other. The `--bark-retro-*` names belong to the sheet. Read them with `var()` and use `data-surface` on your card or panel to choose its ground. Not to be combined with `data-profile="quiet"` | none, which is today's look |
| `data-profile` | `quiet`: the calm look, below | none |
| `data-paper` | `warm`, `plain` | none; `warm` in the quiet profile |

## The calm look

`<html data-profile="quiet">`, and nothing else. A page of text with a few words to press.

| What | In the quiet profile |
|---|---|
| Buttons, menu, popover and dialog triggers, the format bar | Words: no box at rest, a quiet fill under the pointer, muted when off |
| A switch (`segmented-control`), a toggle that is on | A thin frame round what is chosen, no track, no fill |
| `data-variant="solid"` | Stays filled. Use one at a time |
| Rows in a list, fields | A chosen row keeps its fill, a field its edge |
| Corners, letters | Smooth, 6px; the system's sans, weight 400 |
| The page | Warm paper in light, the skin's own in dark. Only the neutral skin; `data-paper="plain"` turns it off |

- **The next step, or a name:** `data-weight="strong"` on the button, weight 600.
- **Spacing:** put the words of a group side by side with no gap: each holds half of `--bark-word-gap` (20px, letter to letter). Between groups, `gap: calc(var(--bark-group-gap) - var(--bark-word-gap))` makes 40px.
- **One part alone:** `data-variant="ghost"` on a button, a `segmented-control` or a `menu-trigger`.
- **On the edge of a page:** `margin-inline-start: calc(var(--bark-word-gap) / -2)` puts the first letter, not the unseen box, on the line.

## Tools that stand on top of another page

A bar, a box or a menu in the same document as a page that isn't yours. Load `barkui-tools.css` alone, not `tokens.css` or `barkui.css`, and put `data-barkui` on the root of each tool, never on the page. The root may be a box round several parts, or one part alone.

```html
<link rel="stylesheet" href="/barkui/barkui-tools.css">
<div data-barkui data-profile="quiet" data-surface="base" data-color-scheme="light">
  <button data-slot="button" type="button">Undo</button>
  <button data-slot="toggle" type="button" aria-pressed="true">Italic</button>
</div>
```

- **The page is untouched:** no rule reaches an element outside `[data-barkui]`, nothing stands on `:root`, no movement is stopped but the tools' own.
- **The page's plain rules don't reach the look:** `button { … }`, `.btn { … }` and `* { … }` lose on everything BarkUI sets. A rule with `!important` or an `#id` of its own can still win, and so can one that sets what BarkUI doesn't. Only a shadow root shuts all of it out.
- **Your own rules lose too, on the same elements.** Lay out with a wrapper of your own, or write the place as inline style, as a script does: `style="position: fixed; top: …"`.
- **No script needed for the states:** `:hover`, `:active`, `:disabled`, `aria-disabled`, `aria-pressed`, `aria-checked`, `aria-selected`, `aria-expanded` and `aria-invalid` draw what UI SDK's attributes draw. A row in a menu that is chosen now has `aria-checked="true"` or `aria-current="true"`, and gets a tick at its end; the grey fill is where the hand is.
- **A box:** `data-slot="popover-content"` is ground, edge, corner, shadow and air. You place it.
- **A button on a link:** `<a data-slot="button">` looks as a button does, with no line under its words. The page's plain rules for margin, width, max-width, float, opacity, shadow and transform lose on any element with `data-slot="button"`, a link, `span` or `div` too, as they do on a `<button>`: write those inline.
- **A quiet button with an edge:** `data-variant="outline"`, for two answers side by side. No fill, a field's edge.
- **A button for a finger:** `data-size="touch"`, 44px high with 10px at each side, so three short ones fit across a phone. `outline` and `touch` are in `barkui-tools.css` only, not in `barkui.css`.
- **Where the look stops:** `data-barkui="off"` on an element inside a tool, such as a preview of the page. No rule reaches it or anything in it, not even a `data-barkui` further in. What is inherited still comes through: colour, letters, `color-scheme` and every `--ui-*` and `--bark-*` name. Set the page's own on that element.
- **A button that waits:** `aria-disabled="true"` without `disabled` looks off and still takes the press.
- **Light or dark** follows the machine; `data-color-scheme` on the root decides it. `data-surface="inverse"` is the other way round.
- **Letters** are the system's own in the quiet profile. Without it, load `fonts.css` as well for Geist.

## Motion by name

Read a name instead of writing a time, in any profile: `transition: translate var(--bark-motion-slide)`.

| Name | Holds | For |
|---|---|---|
| `--bark-motion-hand` | `0ms` | What the hand holds. Never delayed |
| `--bark-motion-state` | `120ms ease-out` | A colour under the pointer, a tool that fades |
| `--bark-motion-slide` | `200ms ease-out`, quiet: `200ms ease` | What makes room; the frame on its way |
| `--bark-motion-home` | `250ms ease` | A dropped thing going to its place |

Each is `0ms` when the reader asks for less motion.

## Draw the parts

BarkUI has no class names. An element says what it is with `data-slot`, and its state with `data-` attributes.

| You want | Write |
|---|---|
| A button | `<button data-slot="button">`; add `data-variant="solid"`, `"ghost"` or `"destructive"`, and `data-size="sm"` or `"lg"` |
| A text box | `<input data-slot="input">` or `<textarea data-slot="textarea">` |
| A labelled field | a `data-slot="field"` box holding `field-label`, the input, then `field-description` or `field-error` |
| A state | `data-disabled`, `data-readonly`, `data-invalid`, `data-checked`, `data-open`, `data-selected`, `data-highlighted`, `data-pending` |

Each part's full markup is its `example.html` under `js/packages/barkui/parts/` in Barkpark, and the showroom shows it in every skin.

The sheet draws a part in the state its attributes name. Parts that open, move or pick, such as a dialog, a menu or tabs, need a script to set those attributes: UI SDK's web elements (`@ui-sdk/web`) or your own.

## Draw the glyphs and the dog

- **In CSS:** a mask, `mask: var(--bark-glyph-check8) center / contain no-repeat; background: currentColor;`. Every mark has one, its name in lower case with dashes (`chevRight` is `--bark-glyph-chev-right`); the numerals are `--bark-glyph-num-0` to `-9`, `-comma`, `-period` and `-percent`.
- **In a script:** `import { mark, numerals, maskUri } from '/barkui/glyphs.mjs'`. `mark('check')` gives an SVG, `numerals('42')` pixel figures with the text for screen readers, `maskUri('check8')` the mask.
- **A new glyph** is drawn in Barkpark, in `js/packages/barkui/glyphs/pixel.mjs`, the one source of both files. Never add one to your copy.
- **UI SDK's icon names** `--ui-icon-check`, `-chevron`, `-x`, `-plus`, `-minus`, `-eye` and `-eye-off` point at the pixel marks while `glyphs.css` is loaded. They are aliases for now: read `--bark-glyph-*` in new code.
- **The dog:** `marks/dog.svg` draws in its own ink, light and dark; `marks/dog-current.svg` in the text colour.

## What you may change

| May | May not |
|---|---|
| Lay out your pages: grids, gaps, widths | Set any `--bark-*` or `--ui-*` name |
| Style your own elements with BarkUI's colours by reading them: `color: var(--ui-foreground)` | Declare Geist, Geist Mono or Source Serif 4 yourself |
| Name your own values `--app-*` | Recolour a part, or change its corners or focus ring |
| Pick a skin, scheme, surface, corner, profile or paper | Edit a file in the folder, or keep a copy elsewhere |

Want a look no skin gives? Ask in Barkpark: the skins live in `design/themes/`.

## Switch from your own copies

| You have now | Use instead |
|---|---|
| a copy of `tokens.css` | `tokens.css` |
| a showroom build as `barkui.css` | `barkui.css` (it has no `data-pin` states) |
| `Geist*.woff2` and their licence | `fonts/` and `licences/` |
| your own `@font-face` rules | `fonts.css` |
| `glyphs.mjs` | `glyphs.mjs`, same exports |
| `--ui-icon-*` set in your sheets | `glyphs.css` |
| a copy of the dog | `marks/` |
| `themes.css`, `overhaul.css` (the overhaul proposal) | nothing: pick a skin from the table above |

Delete the old files, link the new ones in the order above, then run the check.

## Check your app

Add this to your app's tests:

```sh
python3 static/barkui/check.py --app static --app templates
```

It fails when a file in the folder was changed or added, or when your app sets a BarkUI name, declares a BarkUI face, keeps a file named as a BarkUI sheet, or keeps a copy of any BarkUI file.

## A whole page

```html
<!doctype html>
<html lang="en" data-skin="fjord">
<head>
  <meta charset="utf-8">
  <link rel="stylesheet" href="/barkui/tokens.css">
  <link rel="stylesheet" href="/barkui/fonts.css">
  <link rel="stylesheet" href="/barkui/barkui.css">
  <link rel="stylesheet" href="/app.css">
</head>
<body>
  <section data-surface="raised">
    <div data-slot="field">
      <label data-slot="field-label" for="title">Title</label>
      <input id="title" data-slot="input">
    </div>
    <button data-slot="button" data-variant="solid" type="button">Save</button>
  </section>
</body>
</html>
```
