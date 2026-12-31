<!-- doc-tier: human | canonical-for: barkui-decision-drawn-corner | budget: 900tok -->
# 0011 The knit corner, drawn

Date: 2026-12-31 · Status: accepted

```
cut (0009)      drawn
    ######          ######
    #               #
  ##              ###       the pixel at each inner bend is back
  #               #
##              ###
#               #
```

## Context

[0009](0009-knit-corner.md) cuts the box with a `clip-path`. The cut takes the border with it, and the line is sewn on again in pieces: a pixel is missing at each inner bend, which shows as spots. The cut also takes a focus ring drawn outside, so the ring lay inside the box.

## Decision

The shape, the token and the switch of 0009 stand. How the box gets the shape changes, for three parts: the button, the text field and the menu's row. The other ten are cut as before, until each is moved.

- **Drawn, not cut.** `css/base.css` draws the line as one strip for each of the shape's twenty sides, and the fill as rectangles inside it. Nothing is painted in the corner, so what lies behind the box shows there, a picture too.
- **The part says its fill once more,** as `--bark-corner-bg` beside its `background-color`, as it already says its edge in `--bark-corner-edge`. The plain border and background keep their colours, for the check to read, and are not painted.
- **The focus ring stands outside,** as [0006](0006-one-focus-ring.md) draws it on every part that is not knit: 2px of the ground, then 2px of `--ui-ring-border`, or of `--bark-danger-text` on a field with an error. It has the box's own steps. The box keeps its line inside it. A solid button needs no ring colour of its own, since the ring no longer touches its fill.
- **A press in the corner hits the box.** A cut corner took none.
- **The check** reads a drawn box from its computed layers, cell by cell. A gap in the line, a painted corner, a missing step, no ring, a ring that is cut and a ring that does not follow the step are each red by name.
- **Forced colours** are as in 0009: the plain box, and a `Highlight` outline round it.

## What it costs

- An app's own `background` on one of the three no longer paints it. The names the part reads do (`--bark-button-bg` and its like).
- The ring needs 4px round the box. A box that hides what runs over it cuts the ring, as on every other part.
- The gap in the ring is the ground's colour. Over a picture the corner's three small squares show the picture inside that gap.

## Considered

- **Plain rounding, 6px.** The least code, and not the shape 0009 chose. It stays a choice, `data-corner="smooth"`.
- **The ring inside, as a thick line.** Kept first; harder to see than a ring with air round the box.
- **A mask.** Rejected: its steps are pale at 1.25 pixels to the px, and it cuts a ring too.
