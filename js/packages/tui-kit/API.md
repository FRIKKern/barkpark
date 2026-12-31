# @barkpark/tui-kit: the API

The kit draws Barkpark's look in a terminal. It follows tui's own contract (`definePrimitive`), so a kit part reads like tui's `Listbox` or `Dialog`. It holds no app-specific code: no Barkpark data, no network calls, no app state. **Status** marks what exists today, and **planned** marks what the next PRs build.

## 1. One provider: `Kit`

```ts
runApp({ theme: kitTheme('fjord', 'dark'), view })                      // planned: tui's Theme, set once per app
Kit.Root(frame, { skin: 'fjord', scheme: 'dark', surface: 'base', corner: 'soft' }, () => view())
Kit.Surface(frame, { surface: 'raised', rect }, () => panel())          // a nested surface: paints its ground
```
- `skin` is one of neutral, evergreen, charple, ember, fjord, iris; `scheme` is light or dark; `surface` is base, raised, sunken or inverse; `corner` is soft, stitch, round or square. The app owns each value and passes it each frame. A `system` scheme is the app's call (planned helper: `systemScheme()`).
- **tui's own components:** tui sets its `Theme` once per app (`runApp({ theme })`), and a tui `Theme` has no ground or surface. So the app passes `kitTheme(skin, scheme)` to `runApp`, and `Kit.Root` checks that it matches. A switch of skin or scheme re-creates the theme. tui components inside a `Kit.Surface` take the kit's colours but do not paint that surface's ground.
- `useKit(frame)` returns the `KitTheme`: the palette as `--ui-*` and `--bark-*` names in camelCase as `#rrggbb`, plus the corner. It is named apart from tui's `Theme`.
- **Status:** `withKit(frame, view, body)` is today's provider (src/kit.ts). It scopes the theme to its body and draws the overlays after it. `Kit.Root` is planned to take its place. The module state `K` behind it is internal: the entry does not export it. `@barkpark/tui-kit/internal` exposes it and the paint helpers (`put`, `fill`, `box`) for apps that draw their own cells until the app blocks land; that subpath may change without notice.

## 2. A part is a primitive

Every part is `definePrimitive` output: `Part.Root(frame, props, body)` plus named slots, and a one-call shorthand.

```ts
Button.Root(frame, props, (root) => Button.Control(root, rect))
button(frame, rect, props)      // the same, one call
buttonSize(props): Size         // the cells it wants, for layout (planned name: Button.measure)
```
- **Names** are BarkUI's (ADR 0001): `Button`, `Checkbox`, `Select`, `TextField`, … all 27. Slots carry UI SDK's names (`Trigger`, `Content`, `Item`, `Control`).
- **Props** are typed per part. Shared props: `id`, `label` (for agents), `disabled`, `invalid`, `readOnly`, `required`. Today `id` is required on every part. Planned: it becomes optional, needed only when two of a part sit in one frame, as in tui.
- **State** (planned; today the parts take callbacks, and their caller keeps the value) is tui's `controllable`. Each value has `value` / `defaultValue` / `onValueChange(value, details)`, and the same for `checked`, `open` and `highlighted`. Leave the controlled prop out and the part keeps its own state. `details` is tui's `ChangeDetails`: `reason`, `source` (keyboard, mouse, paste, agent), `key`, `cancel()`.
- **Pinned states** are for docs and tests only. Today it is `pin: "hover active focus-visible"` (space-separated, the web's `data-pin` words) with `inert: true`, which makes the part unfocusable. Planned: `pin: { hover?, active?, focus? }`, which always implies inert.
- **Agents:** every part gives tui/agent a description (state, items, actions).

## 3. Focus and keys

- A focusable slot registers with tui: Tab and Shift+Tab move through slots in draw order, and a `trap` (a dialog) keeps focus inside it.
- Each part owns BarkUI's keys and nothing else. Buttons press on Enter or Space; Space is checked as `key.base === "space"`. Lists take the arrows, Home/End, PageUp/PageDown and typeahead, and pass over or stop on disabled items as BarkUI says. Escape closes an open layer and is *consumed*. A key a part does not use falls through to the app's `keys`.
- Focus is one mark, the box's own knit silhouette drawn solid in the ring colour (§3b): over a knit box's own edge, and around any other part (decisions 0006, 0009).
- `onFocusChange` is not offered. Read focus with `part.focused`, as tui does.

## 3b. Using an app: the keyboard and mouse contract

Every app on the kit gives a person this. The kit's parts and blocks carry it, so an app gets it for free. The owner set it on 2026-12-06, after the first Studio TUI was "incredibly hard to use". Each item says whether it is **built** or **planned** (with Kit.Root and the blocks).
- **Focus is always visible** (built). There is one focused element, always drawn. Its mark is the box's own knit silhouette from `design/barkui-tui.json`: the same corners, with each line drawn in its heavy form (`━` `┃` `┏`…) in `--ui-ring-border`.
  - Soft and stitch corners are a notch: the corner cell stays empty and the edges stop one cell short.
  - Round keeps its quadrant step, which has no heavy form, so only its runs are heavy. Square keeps `┏`.
  - A part that is not a knit box takes the same mark around it.
  - One-row boxes (toolbar, segmented, menubar) keep a half-cell band; they have no row for the outline.
  - Planned: in a list, the focused row is bold on the quiet highlight; the focused pane's title is ink and bold, the others quiet.
- **Keys.** Built: each part's own keys (arrows, Home/End, Enter, Space, typeahead), Tab and Shift+Tab in draw order, and Esc closing an open layer. Planned: the rest of the contract.
  - Esc goes back one step and never quits.
  - Typing in a list filters it.
  - Ctrl+K opens the command palette.
  - `?` (F1 in a text field) shows every key for the current place.
  - `q` quits from the top level only.
- **Footer** (planned). Built from the focused part's declared keys, by priority. It never cuts a hint mid-word: it drops the least important first and always keeps `? keys`. One `KeyHint[]` table feeds the footer and the `?` sheet.
- **Mouse on every part.** Built: a click focuses and activates every part. In a text field or textarea, a click puts the cursor at the clicked cell and line. Planned:
  - the wheel scrolls lists and forms;
  - a click on a list row selects it;
  - a click outside a menu, popover or dialog closes it;
  - pane titles, ⋯ and ✕ are click targets that are not Tab stops;
  - a pane edge resizes by drag, once tui supports drag.
- **No dead ends** (planned). Every screen has a way back, and the footer names it. Edits autosave with "Saving…" then "Saved". A destructive action confirms.
- **Proof.** Built: the focus silhouette for every corner, on edged and filled boxes; click-to-place-cursor, including a scrolled value; typing inside `withKit`. Planned: a keyboard walk and a mouse walk for every part, and a hit-test that every rendered control has a mouse target.

## 4. Layout

Parts draw into a `Rect` the app gives them; the kit never measures the screen itself.
- `xSize(props)` (today: `buttonSize`, `selectSize`, …) returns the cells a part wants. Planned: `X.measure(props)`.
- `stack(rect, items, { gap })` and `flow(rect, items, { gap })` place measured parts: in a column, or wrapping like a flex row. A part is drawn whole or not at all, so a scrolled page never shows half a box.
- `scrollIntoView(focusedRect)` is the app's call: the kit tells the app where the focused part is (`placeOf(frame, focusId)`).

## 5. App blocks (no app code)

| Block | What it is |
|---|---|
| `AppFrame` | A numbered rail (1–9 jump to a section), a header, the content area, and a fixed footer of keys built from `KeyHint[]`, so keys are always visible. |
| `Columns`, `Pane` | Split a rect by sizes; a pane has a title, an optional knit seam and its own surface. |
| `VirtualList`, `DataTable` | Windowed rows (100k+) with list navigation, typeahead, selection and a scrollbar; the table adds column sizing and sorting. |
| `Field` | Label, hint and error around any input part. |
| `CommandPalette` | A filtered, grouped command list over the app; the app passes the commands. |
| `Toasts` | `toast(frame, { title, tone, ms })`, stacked bottom-right, shown for a set time, dismissed by Escape. |
| `EmptyState` | The existing part supplies the text, state glyph and optional action. The app card will add the dog mark. |
| `DogMark`, `Knit` | The product dogs as cell art with the one rose tongue stitch, and the knit textures (seam, spinner, stitch rule). |

## 6. Tokens

- **Today:** `gen.mjs` reads `api/priv/barkui/tokens.css` (the 6 skins × 4 surfaces × light/dark) and `js/packages/barkui/parts/*/part.json` (the parts' words). It writes `src/data/tokens.json` and `src/data/parts.json`; `src/data/tokens.ts` and `parts.ts` are the typed doors. Nothing in the data is typed by hand.
- **Planned:** it will also read `design/tokens.json` and the cell spec `design/barkui-tui.json` (#35830). Skin names will become a literal union.
- **Drift:** `gen.mjs --check` fails when regenerating would change a committed file. js-tests runs it uncached, and changes to `api/priv/barkui/**` trigger the job.
- **Contrast** is held on every skin, scheme and surface at the palette level: the ring edge at 3:1 or more, input edges at 3:1, words at 4.5:1. Every ring cell drawn on screen is checked at 3:1 in all 6 skins, light and dark.

## 7. Quality contract

- **Today:** every part is tested with tui's `createTestApp`, through the showroom:
  - at 80x24, 120x40 and 200x60, scrolled and tabbed, with no knit box or panel drawn cut by an edge;
  - in every skin, scheme and surface;
  - for contrast;
  - with its keys, pressed with real `press` and `type`.
- **Planned:** a mouse click per part, and tests against the public API without the showroom. The proofs will also become exported helpers (`expectWhole(app)`, `contrastFaults(app, theme)`), so apps can check their own screens.
- **Versioning:** `tui` is pinned exactly. Its `definePrimitive`, `controllable` and `Theme` are `@experimental`, so a tui bump goes in a PR of its own that runs the kit's tests. Consumers use `workspace:*`. `exports` points at `.ts` source, which needs Node 24 or a bundler; the kit needs Node 24, as tui does.
