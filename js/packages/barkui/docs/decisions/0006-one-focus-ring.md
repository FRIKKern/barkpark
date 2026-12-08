<!-- doc-tier: human | canonical-for: barkui-decision-focus-ring | budget: 600tok -->
# 0006 One focus ring, in the base styles

Date: 2026-11-18 · Status: accepted

| Light | Dark |
|---|---|
| ![Primary and secondary buttons focused by Tab, light](../images/focus-light.png) | ![Primary and secondary buttons focused by Tab, dark](../images/focus-dark.png) |

<sub>The showroom pictures are pending a retake (task-ab8cf7d42c1e9ca9).</sub>

## Context

When each part draws its own focus ring, rings differ from part to part and a part that forgets one is unusable by keyboard.

## Decision

`css/base.css` draws one ring for every part, in the last layer so no part's own shadow can cover it: a 2px gap in `--ui-background`, then a 2px edge in `--ui-ring-border`: one shape, following the box's own outline. No halo and no outline: a second shape round the first reads as two rings (owner, 2026-12-06). The ring is the skin's primary, the colour its main action is drawn in (ink in the neutral skin), walked in lightness, its hue held, only where it would stand under 3:1 off the ground. The gap keeps the edge off a filled control, so the ring shows around a primary button too; the edge reads against the ground. In forced-colours mode a 2px `Highlight` outline marks focus instead, since no shadow or gradient draws there.

A part never draws its own; the lint refuses a focus rule or an outline in `part.css`. The check holds the ring's edge at 3:1 or more on every Tab stop on the base surface, in every skin and scheme; the sheet test holds the ring at 3:1 off the ground and off the halo on every surface and depth.

## What would change it

A part where the ring cannot show around the box, such as a cell inside a grid; that part would get a second shape of the same ring, named in this record. The first is the knit corner's ([0009](0009-knit-corner.md)): a box its clip cuts takes the same edge and gap drawn inside it, along the cut, so the ring has the box's own stepped silhouette.

## Considered

- **UI SDK's own focus style.** Rejected: it is one 4px outline in `--ui-ring`. BarkUI's `--ui-ring` is a pale halo, so that outline alone would barely stand off the ground.
- **Ink in every skin, or one blue for every skin.** Ink in every skin was the rule from 2026-12-02; the owner turned it back on 2026-12-04, so a skin's colour marks its main action and its focus again. Neutral keeps ink.
