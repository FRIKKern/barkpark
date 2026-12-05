<!-- doc-tier: human | canonical-for: barkui-decision-knit-corner | budget: 700tok -->
# 0009 The knit corner

Date: 2026-12-05 · Status: accepted

## Context

Barkpark's art is knitted: square stitches on a grid. A box with a round corner is the one shape in BarkUI that no knitting chart can draw. The house look rounds a corner in steps of stitches instead.

## Decision

- **One token, one switch.** `--bark-corner` is how far a box's corner steps in, in 2px stitches. `data-corner` on `<html>`, or on any element, sets it: `square` (0), `stitch` (2px), `soft` (4px, the default) or `round` (6px). The nearest one wins.
- **Where it goes.** The boxes a person presses or types in: the button, the text boxes, the select's trigger, the segmented control's chip and the toolbar and menubar controls. `css/base.css` cuts them with one `clip-path` polygon in its `bark-corner` layer, and sets their radius to 0. A part names its edge colour once more as `--bark-corner-edge`, and the cut is stitched along in it, so the edge stays unbroken round the step.
- **Focus.** A clip cuts whatever is drawn outside the box, so the ring of [0006](0006-one-focus-ring.md) would be cut away. On a knit box the same ring is drawn inside it: the 2px edge in `--ui-ring-border` on the box's own edge, then the 2px gap in `--ui-background`, its corners stitched along the cut. The edge still meets the ground outside, so the check holds it at 3:1 there, as it does every ring. The pale halo has no room inside and is left out.
- **The check.** A clip whose every point lies in one of the box's four corner squares, `--bark-corner` on a side, met in turn around the box, is the knit shape, and the words inside it count as seen. Any other clip is a cut. A knit box with the outside ring, or any clipped box with it, is red by name.
- **Forced colours** turn the clip and the inner ring off, so the plain box and its outline show.

## What would change it

A part whose words come within 6px of its edge, or a ground that is not flat (a picture behind a knit box would show through the cut, as it should, but a stitched edge cannot follow it).

## Considered

- **A ring outside, with `outline-offset`.** Rejected: the clip cuts an outline as it cuts a shadow.
- **Paint the cut corners in the ground.** Rejected: it lies on any surface but the one it was painted for.
