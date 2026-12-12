# @barkpark/tui-kit: parity with BarkUI

What the TUI port matches of each BarkUI part, what it matches only partly, and what a terminal cannot do, with the reason. The web side is `js/packages/barkui` as of main 5ff01b4, and its showroom (`pnpm run build` there, then `dist/showroom/index.html`). The TUI side is tui 0.2.1 (`definePrimitive`) on Node 24.

**Matched** means the same state, behaviour or rule, drawn in cells. **Partly** means the same intent, drawn coarser or with a gap named here. **Impossible** means a cell cannot hold it.

`node check.ts` proves the matched claims: every part at 80x24, 120x40 and 200x60, scrolled and tabbed through with no half box on screen; all 6 skins × light and dark × 4 surfaces; the contrast rules; and each part pressed by real keys (`check-keys.ts`). It writes `proof.json`, which turns on the showroom's lights. The last run turned every light on for all 23 parts.

## What every part shares

| Area | Status | Notes |
|---|---|---|
| Skins: neutral, evergreen, charple, ember, fjord, iris | Matched | `gen.mjs` reads every colour out of `api/priv/barkui/tokens.css`. Neutral is pure ink. The other skins colour only the primary, the ring and the highlighted row, as the sheet does. |
| Scheme light / dark | Matched | The sheet's `light-dark()` pairs. |
| Scheme system | Partly | A terminal does not report its theme. The port reads `COLORFGBG` and falls back to dark, and the top bar says which one it chose: `system (dark)`. |
| Surfaces base, raised, sunken, inverse | Matched | The `--bark-<surface>-*` sets. The sunken rim (an inset 1px shadow) is not drawn. |
| Contrast rules | Matched | Checked on every skin × scheme × surface: ring edge ≥ 3:1 on the ground; input edge ≥ 3:1; words, muted words and danger words ≥ 4.5:1; primary words ≥ 4.5:1 on the primary. Ring cells on screen are also checked at 3:1. |
| Knit corner: soft, stitch, round, square | Partly | Glyphs come from design/barkui-tui.json, the cell spec shared with the Go kit. Each cell is 2×2 quadrants. A filled box steps its corners in half-blocks (square `▗▄▖`, the others cut a quadrant or two). A box with a thin edge notches soft and stitch corners: the corner cell is empty and the edges stop one cell short. Round keeps its long-armed step and square its `┌`. |
| Knit boxes and their height | Partly | A box you press or type in is three rows: a half-row cap, the words, a half-row cap. Every button size is three rows, so sm, md and lg differ in width only (a cell row cannot be 28, 36 and 44px). |
| Fill plus edge in one box | Partly | A cell holds only two colours. A box with both a fill and its own edge (destructive, a hovered secondary, a read-only field) paints its fill on the words' row only, inside the edge. |
| Focus ring on knit boxes (0006, 0009) | Matched | Focus takes the box's own silhouette: the same corners, drawn solid (`━` `┃`) in `--ui-ring-border`. Over a fill, the half row between the line and the words is the ground, which is the 2px gap. A box whose edge must stay red keeps it, and the ring stands inside as side stitches. |
| Focus ring on other parts | Partly | Every part takes the same mark, the silhouette of the corner style drawn solid around it. The pale halo is left out. |
| Hover | Matched | Pinned (`data-pin`) states draw as on the web. Live hover follows the mouse (`mouse: true`). |
| Pressed | Partly | Pinned pressed matches. Live: Enter or Space shows the pressed look for 160 ms. A terminal sends no key-up, so a press cannot be held. |
| Disabled | Matched | Muted fill and words, or UI SDK's half fade (blended, since a cell has no opacity). Disabled controls take no focus. |
| Highlighted rows | Matched | A quiet `--bark-highlight` fill only, never an edge bar. A disabled row the keys stopped on takes no fill, so its words are underlined to show where the keys are. |
| Motion | Partly | The spinner turns in quarter steps. The tabs and segmented indicators jump instead of sliding, and the 120 ms colour fades are instant. |
| Shadows | Partly | One darkened cell to the right and below an overlay, drawn only on blank cells. No blur. |
| Fonts | Impossible | Geist and type sizes do not exist in a cell grid. Weight 500 becomes bold or plain. |
| Showroom layout | Matched | The list of parts on the left; the top bar's five switches with the same values; each part's name, family and `<element>` (as a code chip), summary, Not covered list, lights, stage of rows with quiet labels, and the Markup line. At 80 columns the switches show only their chosen value. Phone width is 48 columns. |
| Proof lights | Partly | The same five-light idea, lit from this port's own check (keys, skins, schemes, three screen sizes, contrast) instead of the browser check. |

## Parts

| Part | Matched | Partly | Impossible in a terminal, and why |
|---|---|---|---|
| autocomplete | Box states: text, focus, invalid, invalid with focus, read-only, disabled. Typing opens matching addresses, with "No page matches" when none match. The arrows move the highlight while focus stays in the box; Enter takes the highlighted address; Escape closes and keeps the typed text. | The list flips above the box when there is no room below. | — (inline completion is not covered on the web either) |
| button | Primary, secondary, quiet, destructive; disabled (takes no focus); pending refuses a second press, with a spinner; rest, hover, pressed and focus pins; Enter and Space. | sm, md and lg are the same height and differ in width. The icons are glyphs (`✓ + ⋯`). | — |
| checkbox | Unchecked, checked, mixed; read-only keeps its value; disabled; invalid with its error; hover, pressed and focus pins on each; Space. | The box is `[ ]` or a filled `▐✓▌`, not a 16px rounded square. | — |
| combobox | Down or the button opens the list; typing narrows it, with "No section matches" when nothing does; Enter chooses (marked with a dot); Escape closes; a disabled combobox is passed over; hover, focus, empty, read-only and invalid boxes. | The button keeps UI SDK's radius (drawn as arcs), since it is not knit (0009). | — |
| command | Filtering by what is typed; "No command matches"; two groups and a separator; the arrows pass over the disabled Image; Enter runs a command and the line updates; the rest, highlighted, disabled and pending rows. | The pending command shows a spinner glyph. | Item icons and match marks (not covered on the web either). |
| dialog | Focus trap; Escape, the ✕ button or an answer closes it, with focus back on the trigger; trigger pins; hover pins inside. | No dimmed backdrop: tinting a cell would lose the words under it. The dialog casts a one-cell shadow instead. | — |
| menu | Enter, Space or Down opens at the first item; the arrows stop on the disabled Move, where Enter chooses nothing; Enter chooses and the line updates; Escape closes with focus back on the trigger; trigger pins (the open trigger draws open); item pins with the ring. | In the open list, the item the keys reached shows by its fill. A full ring needs the rows above and below, and marks at the row ends would read as the edge bar the owner ruled out. | — |
| menubar | One Tab stop; Left and Right move; Down or Enter opens; Right or Left in an open menu opens the next or previous one; Escape returns to the trigger; the disabled Share takes focus and opens nothing; trigger pins. | The triggers are one row, so their knit corners cannot show. | Switching menus by pointing (not covered on the web either). |
| number-input | Up and Down step and stop at either end; Page Up and Page Down step by ten; step buttons disable at a bound; the box and step buttons join square; read-only, disabled, invalid; value and step-button pins; the value is centred. | — | Scrubbing by dragging the label, and pointer lock: a terminal reports cells, not pixels, and has no pointer lock. |
| password-input | Hidden as dots, shown; the show/hide button (focusable, Enter or Space); read-only, disabled, invalid, each hidden and shown; every box and button pin. | The eye icon is a glyph (◉ shown, ⊘ hidden). | — (Caps Lock is not covered on the web either) |
| popover | Enter or Space opens with focus in Address; Tab moves to ✕; Escape or ✕ closes with focus back on the trigger; focus leaving closes it; not modal; trigger and close-button pins. | It opens above its trigger when there is no room below. Shift+Tab from Address goes to the page, not to the trigger. | — |
| radio | One Tab stop; the arrows move the choice and pass the disabled Same day; read-only keeps its value; disabled; required and invalid with the error; every pin. | An invalid checked radio is red throughout: one glyph cannot hold a red ring and an ink dot. Options sit every second row so each ring has room. | — |
| segmented-control | The arrows move the choice and skip the disabled Month; read-only; disabled; the indicator is a knit box on the track with the ring inside; every pin. | The indicator jumps instead of sliding. | — |
| select | Placeholder or value with its chevron; Enter, Space or the arrows open at the chosen option; the arrows pass the disabled Owner; Enter chooses (marked with a dot); Escape closes; typeahead; a disabled select is passed over; the edge takes the ring colour while open. | Focus stays on the trigger while the list is open. The web moves focus to the option. | — |
| slider | Arrows ±1; Page Up and Page Down ±10; Home and End; read-only; disabled at the lowest; thumb pins for hover, pressed, focus and their mixes. | The thumb is one `●` cell, and the rail is a heavy line. | Steps finer than a cell can be keyed but not shown, and you cannot drag finer than a cell. |
| switch | Off and on; read-only; disabled; required and invalid with the error; every pin; Space and Enter. | The track is a few cells wide and the thumb jumps. | — |
| tabs | Across and down; a disabled tab takes focus but is never selected; Left/Right (Up/Down for the side tabs), Home and End; rest, hover and focus pins; the indicator sits on the edge line. | The indicator jumps instead of sliding. The outside ring covers the line under the focused tab. | — |
| text-field | Label, hint, error; placeholder, required, read-only, disabled, invalid; rest, hover and focus pins; shell-style editing with the terminal's cursor; a click puts the cursor at the clicked cell. | A filled box paints its fill on the words' row only. | — |
| textarea | Every state of text-field; Enter starts a new line; lines past the box scroll; a click puts the cursor at the clicked line and cell. | — | The resize handle and auto-resize (not covered on the web either). |
| toggle | Off and on; Space turns it on and Enter off again; the disabled toggles, off and on, leave the Tab order; every pin. | A press shows for a moment, as :active does under a held key. | — |
| toolbar | One Tab stop; the arrows, Home and End move and stop on the disabled Clear; Space and Enter toggle; the disabled toolbar; every pin. | On a narrow stage the controls tighten their padding. Pinned controls wrap one by one. | — |
| tooltip | Shown at once when its button has focus or the pointer is on it; Escape hides it and keeps focus; "Bold ⌘B" (the shortcut written for the platform). | The label keeps inside the page's column, so it may not sit centred on its button. | — (the arrow is not covered on the web either) |
| trigger-menu | Typing / opens the block kinds at the caret, in two groups; typing on narrows them, with an empty line when nothing matches; the arrows stop on the disabled Video, where Enter does nothing; Enter inserts and removes the typed text; Escape keeps it; focus stays in the Note; text-box pins. | The screen-reader status line is not drawn. The pinned boxes wrap along the row instead of stacking in a column, which would be taller than 80x24. | — |

## Biggest gaps

1. **1px edges and the knit step.** Thin edges are box-drawing lines, and the stitched step is a quadrant knot. A cell cannot draw a 1px stepped path.
2. **Box height.** sm, md and lg are the same height and differ in width.
3. **The ring's halo and gap** are left out, on every part.
4. **Motion and press-and-hold:** no sliding indicators and no held :active (a terminal sends no key-up).
5. **Pointer precision:** no scrub drag, no sub-cell slider steps, and live hover only where the terminal reports the mouse.
