<!-- doc-tier: human | canonical-for: barkui-decision-quiet-profile | budget: 900tok -->
# 0010 The quiet profile

Date: 2026-12-24 · Status: proposed

```
standard   ┌┄┄┄┄┄┄┐ ┌┄┄┄┄┄┄┐  ▓[ Web ]  Email  Terminal▓   knit box, track, fill
quiet        Undo     Redo      (Web)    Email  Terminal    words, one thin frame
```

## Context

Agility's writing page and Barkpark's paper page each drew the same calm look over BarkUI by hand: words as buttons, a thin frame round what is chosen, smooth corners. Two copies drift, and a third app was about to make another.

## Decision

- **One switch.** `data-profile="quiet"` on `<html>`, or on any element, sets the whole look. An app sets that and nothing else. What it holds is listed in [USING.md](../../USING.md).
- **The standard is untouched.** Every rule asks for an attribute first; with none, no rule of it matches any part, and each part's times and weight come out as they were. `tests/quiet.test.mjs` holds both. The knit corner stays the standard ([0009](0009-knit-corner.md)).
- **It lives in `css/base.css`, after the layers and in none.** Apps load the parts in two ways: in their layer (`barkui.css`), or sheet by sheet with no layer. A rule outside the layers holds in both. No `part.css` knows of a profile, so the browser check reads the standard look, as it did.
- **Its pieces stand alone.** The smooth corner, the paper, a ghost switch, a ghost menu trigger, the weight, the gaps and the four motion names each work without the profile.
- **The frame is for switches.** A segmented control and a toggle that is on. A row in a list keeps its fill (the owner, 2026-12-04).
- **What is chosen shows by shape,** not by shade: a frame or none. In forced colours the frame is a 2px `Highlight` edge, and a toggle that is on is filled.
- **Tools on top of another page get a sheet of their own,** `barkui-tools.css`, made by `build/tools-sheet.mjs` from the same sheets. Nothing in it reaches outside `[data-barkui]`, and a page's plain rules don't reach in.
- **In a menu a fill is where the hand is, and a tick is the row that is chosen.** Two greys side by side say two things in one voice, and a quiet one can't be told from the list in the dark. No bar on an edge (the owner, 2026-12-04).

## What it costs

- The browser check does not drive the parts in this profile. The fast test computes every state in every skin, scheme and surface, and holds 4.5:1 and 3:1.
- The nearest `data-corner` wins through `@scope`. A browser without it shows the knit corner.
- A profile has no way back inside itself: an element in a quiet page cannot ask for the standard look, only for another corner or `data-paper="plain"`. No app has asked.

## Considered

- **A `quiet` variant on each part.** Rejected as the only way: an app would set it in twenty places and miss one. It exists where one part alone needs it.
- **A skin.** Rejected: a skin is colours, and this look holds in all six.
