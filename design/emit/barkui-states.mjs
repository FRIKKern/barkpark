// design/emit/barkui-states.mjs — the BarkUI sheet's hover and pressed fills.
// Part of the BarkUI sheet (design/emit/barkui-surfaces.mjs adds these to every
// surface; design/emit/barkui.mjs writes them).
//
// No part and no renderer works out a state colour itself. For every fill a
// control can have, on every surface, the sheet writes <fill>-hover and
// <fill>-pressed. One rule for every case, every reading taken on the 8-bit
// colour a screen paints:
//
//   - Direction, by contrast with the ground: hover and pressed move the fill
//     away from its ground, pressed furthest. Only a fill at the end of the
//     lightness range (the ink primary fill) moves toward its
//     ground instead, and then it still stands 3:1 off the ground when pressed.
//     No state is closer to its ground than STATE_GROUND.
//   - Each step (rest to hover, hover to pressed) is visible: at least STEP:1
//     and at least STEP_L in OKLCH lightness. The step is fixed; the label
//     gives way (design/emit/barkui-surfaces.mjs walks it to 4.5:1 on all three).
//   - A state keeps its fill's colour: a soft fill's states keep its OKLCH hue
//     within 1 degree and at least SOFT_FLOOR chroma, with a stronger floor
//     for pressed (pressedSoftChromaFloor); a coloured primary
//     fill's keep its hue within 1 degree; a grey muted fill's, and a neutral
//     primary fill's (ink, under NEUTRAL chroma, whose hue is not stable once
//     painted to 8 bits), gain at most GREY_GAIN chroma.
//   - A soft fill's hover and pressed are steps toward the tone itself. A state
//     moving toward the lightness of the tone's solid fill follows the fraction
//     rule: its chroma moves the same fraction of the way toward the solid's
//     chroma (inside sRGB by lowering chroma, never by turning the hue). A state
//     moving away from the solid keeps its hue within 1 degree and the rest
//     fill's chroma.
//   - Pressed soft takes more chroma where the rule gives less than the pressed
//     floor: the floor plus PRESSED_CHROMA_MARGIN, as far as sRGB reaches. It
//     meets the floor with chroma at the first lightness that is a full step,
//     and steps further only where the gamut cannot hold that chroma. So hover
//     to pressed stays one step, like rest to hover, and the tone texts do not
//     have to darken for a deeper pressed fill.

import { contrast, oklchToSrgb, parseColor, srgbToOklch, toHslTriplet } from "../derive.mjs";

// A step a person sees. On dark greys 1.12:1 already takes more than 0.03 of
// lightness; a larger lightness step (0.04) would walk the danger and info texts
// on charple's dark raised panel to under 0.9 of their chroma.
export const STEP = 1.12;
export const STEP_L = 0.03;
export const STATE_GROUND = 1.1;
export const SOFT_FLOOR = 0.016;
// Minimum OKLCH chroma for a pressed soft fill, measured after 8-bit rounding.
// Near white the sRGB gamut narrows, so cap the floor at 38% of the remaining
// lightness to white. Evergreen's light fills clear this by the fraction rule;
// fjord's pale warning, danger and info take extra chroma to reach it.
export const pressedSoftChromaFloor = (L) => Math.min(0.045, 0.38 * (1 - L));
// The pressed walk asks for this much chroma above the floor, so that the
// painted colour clears it with room to spare after 8-bit rounding.
export const PRESSED_CHROMA_MARGIN = 0.003;
export const GREY_GAIN = 0.002;
// A fill under this OKLCH chroma is a grey: its hue is noise.
export const NEUTRAL = 0.02;
export const stateNames = (fill) => [`${fill}-hover`, `${fill}-pressed`];

/** The 8-bit sRGB colour a screen paints for `c`. */
export const paint = (c) => parseColor(c).map((v) => Math.round(Math.min(1, Math.max(0, v)) * 255) / 255);
// A colour with no saturation, or at white or black, has no hue. The deriver's
// hue there is noise from the conversion, so such a colour is written as the
// plain grey it is, hsl(0 0% L%): the same colour, without a stray hue in the text.
export const css = (rgb) => {
  const [h, sat, l] = toHslTriplet(rgb).split(" ");
  return sat === "0%" || l === "100%" || l === "0%" ? `hsl(0 0% ${l})` : `hsl(${h} ${sat} ${l})`;
};
const ok = (c) => srgbToOklch(paint(c));
const hueOff = (a, b) => { const d = Math.abs(a - b) % 360; return Math.min(d, 360 - d); };

/** Whether state `c` keeps the colour of `rest`, for a fill of `kind`. */
export function keepsColour(kind, rest, c) {
  const r = ok(rest), o = ok(c);
  if (kind === "soft") return hueOff(o.h, r.h) <= 1 && o.C >= SOFT_FLOOR && o.C >= r.C;
  if (kind === "muted" || (kind === "primary" && r.C < NEUTRAL)) return o.C <= r.C + GREY_GAIN;
  return hueOff(o.h, r.h) <= 1;
}

// The chroma a state at lightness `l` takes: the rest fill's, moved toward the
// solid's by the fraction of the way its lightness moved toward the solid's.
function chromaAt(r, solid, l) {
  if (!solid) return r.C;
  const s = ok(solid), frac = (l - r.L) / (s.L - r.L);
  return frac > 0 ? Math.max(r.C, r.C + Math.min(1, frac) * (s.C - r.C)) : r.C;
}

// Two steps from `rest` in direction `dir` (+1 lighter, -1 darker), painted, or
// null where they do not fit. `solid` is a soft fill's tone.
function twoSteps(kind, rest, ground, dir, solid) {
  const r = ok(rest);
  const out = [];
  let from = paint(rest);
  for (let k = 0; k < 2; k++) {
    const pressedSoft = kind === "soft" && k === 1;
    const fromL = srgbToOklch(from).L;
    let step = null;
    for (let x = fromL + dir * 0.0005; x >= 0 && x <= 1; x += dir * 0.0005) {
      // A pressed soft fill takes the floor's chroma at this lightness first,
      // so it only steps further in lightness where the gamut cannot hold it.
      const want = pressedSoft
        ? Math.max(chromaAt(r, solid, x), pressedSoftChromaFloor(x) + PRESSED_CHROMA_MARGIN)
        : chromaAt(r, solid, x);
      const c = paint(oklchToSrgb(x, want, r.h));
      const { L, C } = srgbToOklch(c);
      if (contrast(c, from) < STEP || Math.abs(L - fromL) < STEP_L) continue;
      if (pressedSoft && C < pressedSoftChromaFloor(L) + PRESSED_CHROMA_MARGIN / 3) continue;
      if (keepsColour(kind, rest, c)) { step = c; break; }
    }
    if (!step || contrast(step, ground) < STATE_GROUND) return null;
    out.push(step);
    from = step;
  }
  return out;
}

/** Hover and pressed for `rest` on `ground`, as written colours, or null where they do not fit. */
export function stepsFor(kind, rest, ground, solid) {
  const away = contrast(paint(rest), "#000000") >= contrast(paint(ground), "#000000") ? 1 : -1;
  let steps = twoSteps(kind, rest, ground, away, solid);
  if (!steps && contrast(paint(rest), paint(ground)) >= 3) {
    const back = twoSteps(kind, rest, ground, -away, solid);
    if (back && contrast(back[1], paint(ground)) >= 3) steps = back;
  }
  return steps && steps.map(css);
}

// A coloured focus edge must stand RING_FLOOR:1 on every surface it can sit on
// (WCAG 1.4.11; the owner's rule, 2026-12-03).
export const RING_FLOOR = 3;

/**
 * The focus ring for an accent: the accent itself where its weakest contrast
 * over `grounds` already reaches `floor`, else the accent walked in OKLCH
 * lightness, keeping its hue (oklchToSrgb eases chroma only to stay in gamut),
 * by the smallest step either way that brings every ground to `floor`, read on
 * the painted colour. An ink accent already clears the floor, so ink comes back
 * unchanged, byte for byte. `accent` and the return are HSL channels
 * ("H S% L%"); `grounds` are HSL channels or any colour parseColor reads.
 */
export function ringFor(accent, grounds, floor = RING_FLOOR) {
  const asCss = (c) => (/^[\d.]+ [\d.]+% [\d.]+%$/.test(c) ? `hsl(${c})` : c);
  const painted = grounds.map((g) => paint(asCss(g)));
  const weakest = (c) => Math.min(...painted.map((g) => contrast(paint(c), g)));
  if (weakest(asCss(accent)) >= floor) return accent;
  const o = ok(asCss(accent));
  for (let d = 0.0005; d <= 1; d += 0.0005)
    for (const dir of [-1, 1]) {
      const l = o.L + dir * d;
      if (l < 0 || l > 1) continue;
      const ch = toHslTriplet(paint(oklchToSrgb(l, o.C, o.h)));
      if (weakest(`hsl(${ch})`) >= floor) return ch;
    }
  throw new Error(`barkui: no lightness of ${accent} stands ${floor}:1 on every ground`);
}

/** stepsFor, throwing and naming the case where no step fits. */
export function statesOf(kind, rest, ground, at, solid) {
  const steps = stepsFor(kind, rest, ground, solid);
  if (!steps) throw new Error(`barkui: ${at}: no room for two steps of ${STEP}:1 and ${STEP_L} lightness`);
  return steps;
}
