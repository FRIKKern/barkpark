<!-- doc-tier: human | canonical-for: barkui-decision-knit-corner | budget: 900tok -->
# 0009 The knit corner

Date: 2026-12-05 · Status: accepted; the button, the text field and the menu's row are drawn and not cut since [0011](0011-drawn-corner.md)

## Context

Barkpark's art is knitted: square stitches on a grid. A box with a round corner is the one shape in BarkUI that no knitting chart can draw. The house look rounds a corner in steps of stitches instead.

## Decision

- **One token, one switch.** `--bark-corner` is how far a box's corner steps in, in 2px stitches. `data-corner` on `<html>`, or on any element, sets it: `square` (0), `stitch` (2px), `soft` (4px, the default) or `round` (6px, the look6 art's own round: one step with longer arms). The nearest one wins. The switch also sets `--bark-corner-step`, the stitch, beside it.
- **Where it goes.** The boxes a person presses or types in: the button, the text boxes, the select's trigger, the segmented control's chip, the toolbar and menubar controls and the menus' items. Not the number input, whose box and step buttons join square, nor the combobox's button, which keeps the text field's round edge beside the box until it has a knit look of its own. `css/base.css` cuts them with one `clip-path` polygon in its `bark-corner` layer, and sets their radius to 0. A part names its edge colour once more as `--bark-corner-edge`, and the cut is stitched along in it, so the edge stays unbroken round the step.
- **Focus.** A clip cuts whatever is drawn outside the box, so the ring of [0006](0006-one-focus-ring.md) would be cut away, and a shadow inside is a rectangle the step does not follow (the owner saw a square ring over the knit edge, 2026-12-06). So the ring is the box's own edge, thickened: on focus the border turns `--bark-ring-edge` (`--ui-ring-border`, or `--bark-danger-text` on an invalid box, which stays red with focus), and the background draws a 2px band of it along every side and step of the cut, then a 2px band of `--ui-background` inside it, the gap. Each band is one strip per side of the clip polygon, placed from the same `--bark-corner` and `--bark-corner-step`, so the ring's outside is the cut in every corner mode and nothing of the box's rest edge shows beside it. `tests/knit.test.mjs` draws the strips and the polygon pixel by pixel and holds them to that shape; the check holds the edge at 3:1 against the gap and the ground the box sits on.
- **The check.** A clip whose every point lies in one of the box's four corner squares, `--bark-corner` on a side (at most a quarter of the box's shorter side), met in turn around the box, is the knit shape, and the words inside it count as seen. Any other clip is a cut. A knit box with a shadow ring, an outline, or an edge left beside its ring, or any clipped box with the outside ring, is red by name.
- **Forced colours** turn the clip and the inner ring off, so the plain box shows, with a `Highlight` outline round it on focus.
- **A corner that is not knit.** `data-corner="smooth"` takes the cut and the stitches off and rounds the box by 6px, with the ring of [0006](0006-one-focus-ring.md) outside it. It is a choice for a calm page ([0010](0010-quiet-profile.md)); the knit corner stays the standard.
- **The cut is real.** A cut corner takes no press, and anything a knit box draws outside itself is cut too.

## What would change it

A part whose words come within 6px of its edge, or a ground that is not flat (a picture behind a knit box would show through the cut, as it should, but a stitched edge cannot follow it).

## Considered

- **A ring outside, with `outline-offset`.** Rejected: the clip cuts an outline as it cuts a shadow.
- **Paint the cut corners in the ground.** Rejected: it lies on any surface but the one it was painted for.
