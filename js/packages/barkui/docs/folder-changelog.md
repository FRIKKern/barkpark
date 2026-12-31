# BarkUI folder: changes

The folder for apps with no build step, written by `js/packages/barkui/build/dist.mjs`. Each layout lists what it
holds; `manifest.json` names the exact version, which is the package version and the Barkpark commit.

## v1, after 0.0.1

Apart from the first point, nothing an app has today looks different until it asks.

- **The knit corner is drawn on a button, a text field and a menu row:** the line is whole round the step, and the focus ring stands outside the box, in the same steps. A press in the corner now hits. A `background` of your own on one of the three no longer paints it; set the names the part reads.
- **The calm look:** `data-profile="quiet"`, one switch (USING.md, "The calm look").
- **`barkui-tools.css`:** the same parts for tools that stand on top of another page, with nothing outside `[data-barkui]` (USING.md). The other files hold what they held.
- **In `barkui-tools.css` alone:** `data-variant="outline"` and `data-size="touch"` on a button, no line under a button that is a link, and `data-barkui="off"`, where the look stops (USING.md). A link, `span` or `div` with `data-slot="button"` no longer takes margin, width, max-width, float, opacity, shadow or transform from the page's plain rules, as a `<button>` never did: write those inline.
- **A smooth corner:** `data-corner="smooth"`, 6px, on every part, its focus ring outside the box.
- **Names an app may read:** `--bark-motion-hand`, `-state`, `-slide`, `-home`, `--bark-button-weight`, `--bark-word-gap`, `--bark-group-gap`. The parts' own times read them; the values are the ones they had.
- **New attributes:** `data-weight="strong"`, `data-paper="warm"` or `"plain"`, and `data-variant="ghost"` on a `segmented-control` and a `menu-trigger`.

## v1

The first layout.

| File | What it is |
|---|---|
| `tokens.css` | Every skin, surface and depth, as Barkpark's `api/priv/barkui/tokens.css` |
| `fonts.css`, `fonts/` | Geist, Geist Mono and Source Serif 4, self-hosted |
| `barkui.css` | UI SDK's sheet, BarkUI's base styles and every part, without the showroom's `data-pin` states |
| `glyphs.css` | The pixel glyphs as masks, `--bark-glyph-*`; UI SDK's `--ui-icon-*` names as aliases for now |
| `glyphs.mjs` | The same glyphs for scripts: `mark`, `numerals`, `maskUri` |
| `marks/` | The Barkpark dog: `dog.svg` in its own ink, `dog-current.svg` in the text colour |
| `licences/` | The faces' OFL, UI SDK's and BarkUI's Apache 2.0 |
| `USING.md`, `check.py` | How to load it, and the check an app runs |
