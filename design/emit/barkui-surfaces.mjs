// design/emit/barkui-surfaces.mjs — the BarkUI sheet's surface and depth values.
// Part of the BarkUI sheet (design/emit/barkui.mjs builds the rules from these).
//
// The BarkUI base has four surfaces a part can sit on, each a full set of the
// colour roles parts read, and five depth steps that move a surface's ground.
// This module works them out per skin and mode from the roles of the base
// surface (the sheet's existing name table), using the deriver's own OKLCH
// helpers. It changes no derived slot.
//
//   base     the skin's own roles, from the name table.
//   raised   a panel lifted off the ground: background is Studio's
//            studioChrome.surface-raised slot. Without a depth, a 1px outer
//            edge stands 1.25:1 off both the panel and the base ground.
//   sunken   a well below the ground. No slot sits below the ground in both
//            modes for every skin, so the ground is computed, hue and chroma
//            held: in light, base's background stepped down in OKLCH lightness
//            by 0.028 (the BarkUI base's step); in dark, walked down until it
//            stands 1.05:1 off base, stopping at OKLCH lightness 0.04 so the
//            depth steps below it still fit. The well is marked by an inset
//            1px rim in every skin and mode, the mirror of raised's shadow: its
//            own rim role, the hairline walked until it stands 1.25:1 off the
//            base ground and the raised ground, either of which a well can be
//            cut into (the hairline alone is 1.01:1 off base on two dark
//            skins). Its muted and selected fills start at base's lightness
//            offsets from the ground.
//   inverse  the other mode's base, role for role: a dark band on a light page
//            and a light band on a dark page, in the skin's own designed values.
//            (The BarkUI base uses the ink as the ground instead; the other
//            mode's palette is the same idea with roles that were designed.)
//
// Tones (success, warning, danger, info; each a fill, a -foreground on the
// fill and a -text) and destructive, per surface. Base and inverse use the
// mode's own designed tones. Raised and sunken keep base's tone where
// it passes on their ground; where it does not, the deriver's contrast walk
// (aaWalk: OKLCH lightness moved, hue and chroma held) moves it until
// destructive reads at 4.5:1 and the fill stands at 3:1 against the ground, and
// a walked fill takes the deriver's text-on-fill pick, onAccent (warm white or
// near ink), as its -foreground. Each -text reads at 4.5:1 on the ground.
//
// Each tone also has a soft fill, -soft, for soft controls (a destructive
// button, a soft badge) that draw the tone's -text on it: the tone's hue and
// chroma at a lightness 1.1:1 off the ground, on the side away from the label
// where the lightness range allows (else toward it) and where its hover and
// pressed fit. On every surface a -text that does not read at 4.5:1 on its
// -soft, or on its hover and pressed, is walked until it does (labels give way
// to their fill's states; design/emit/barkui-states.mjs).
//
// On every ground a tone's text keeps its tone: Studio's hue and most of its
// chroma.
//
// On each ground the muted fill and the soft fills sit on one side (sideOf):
// away from the label where every one of them fits there with both its steps,
// else on the label's side. The muted fill stays 1.025:1 to 1.35:1 off the
// ground as the screen paints it, in 8-bit sRGB. Muted text on it reads at
// 4.5:1 or better. A dark ground has no room below for the muted
// fill and both steps, so in dark mode muted sits above the page.
//
// The skin's own colour, its primary, marks the main action, focus and the
// highlighted row (the owner, 2026-12-04); the neutral skin's primary is its ink.
//   primary    the skin's primary slot on every surface (inverse: the other
//              mode's), with the ground's colour on it; withStates walks that
//              label to 4.5:1 on rest, hover and pressed.
//   ring-border  the focus ring's edge: the primary, walked in OKLCH lightness
//              (hue held) only where it must be, until it stands 3:1 off every
//              ground and depth of the mode's base, raised and sunken surfaces,
//              and 3:1 off the halo (the primary at its alpha) over each. Ink
//              passes untouched.
//   primary-ring  the focus ring's edge on a primary fill (a solid button, a
//              toggle that is on). The ring on a knit box is drawn inside it:
//              the edge against the page, then a 2px band of the ground, then
//              the fill. In the primary itself it would read as the fill's own
//              edge, with only the ground's band showing. So it is the
//              primary's hue and chroma at the OKLCH lightness that stands
//              3:1 off every ground ring-border does, and as far off the
//              primary fill and its hover and pressed steps as that allows,
//              the page and the fill weighed alike: 3:1 or more where any
//              lightness reaches it. Where none does, because the primary
//              stands too close to the ground, it is the most any lightness gives.
//   highlight  a highlighted row's fill: the muted fill's pressed step, at the
//              primary's OKLCH hue with up to SOFT_CHROMA of its chroma, so it
//              stands a step off the list as the grey one does and the
//              foreground reads at 4.5:1 on it. A grey primary (under NEUTRAL
//              chroma: ink) leaves it the grey muted-pressed itself.
//
// Depth is the BarkUI base's: each surface's ground moved in OKLCH lightness by
// n x 0.02 up / 0.022 down (light) or n x 0.045 up / 0.02 down (dark), hue and
// chroma held, for n in -2, -1, 1, 2, 3. In light mode a white ground cannot get
// lighter, so positive depth there equals the ground and the elevation comes
// from the depth shadow, as in the base. Near black, negative depths can
// already paint black before the last rung.
// The field frame (--ui-input) starts at Studio's dim neutral. It must read
// at 3:1 on every depth of its surface and on the muted fills that meet it
// inside read-only fields and secondary buttons.

import { aaWalk, contrast, oklchToSrgb, onAccent, parseColor, paintedContrast, paintedOklch, srgbToOklch } from "../derive.mjs";
import { css, NEUTRAL, paint, SOFT_FLOOR, STEP, STEP_L, stateNames, statesOf, stepsFor, walkToPaintedContrast } from "./barkui-states.mjs";

export const SURFACES = ["base", "raised", "sunken", "inverse"];
export const TONES = ["success", "warning", "danger", "info"];
const TONE_ROLES = TONES.flatMap((t) => [t, `${t}-foreground`, `${t}-text`, `${t}-soft`]);
// Every fill a control can have, with its label and its kind: the primary fill,
// the muted fill a secondary control takes, and each tone's soft fill (a
// destructive control is the danger tone's soft fill). Each gets -hover and
// -pressed (design/emit/barkui-states.mjs).
const STATE_FILLS = [["primary", "primary-foreground", "primary"], ["muted", "foreground", "muted"], ...TONES.map((t) => [`${t}-soft`, `${t}-text`, "soft"])];
export const SURFACE_ROLES = [
  "background", "foreground", "muted", "muted-foreground", "border", "input",
  "primary", "primary-foreground", "ring", "ring-border", "primary-ring", "selected", "highlight",
  ...TONE_ROLES, "destructive",
  ...STATE_FILLS.flatMap(([fill]) => stateNames(fill)),
];
export const DEPTHS = [-2, -1, 1, 2, 3];
export const depthKey = (n) => (n < 0 ? `m${-n}` : String(n));
// The name a part reads for a role: UI SDK's --ui-* or BarkUI's --bark-*.
const BARK_ROLES = new Set(["selected", "highlight", "primary-ring", ...TONE_ROLES, ...TONES.flatMap((t) => stateNames(`${t}-soft`))]);
export const pointedName = (role) => (BARK_ROLES.has(role) ? `--bark-${role}` : `--ui-${role}`);

const SUNKEN_LIGHT = 0.028;
const DARK_SUNKEN_STEP = 1.05; // a dark sunken ground off base; its rim does the rest
const EDGE_STEP = 1.25; // the raised edge and sunken rim off the base ground
const MUTED_MIN = 1.025; // a disabled fill off its ground, painted: still visible
const MUTED_MAX = 1.35; // and still quieter than a control
const SOFT_STEP = 1.1; // a tone's soft fill off its ground: visibly tinted
const SOFT_MIN_L = 0.15;
const SOFT_CHROMA = 0.06; // a soft fill's OKLCH chroma, where the gamut allows it
const DEPTH_STEP = { light: { up: 0.02, down: 0.022 }, dark: { up: 0.045, down: 0.02 } };
const DARK_FLOOR = 0.145;

const L = (v) => srgbToOklch(v).L;
// `ref`'s hue and chroma at lightness `l`.
function atL(ref, l) {
  const { C, h } = srgbToOklch(ref);
  return css(oklchToSrgb(Math.min(1, Math.max(0, l)), C, h));
}

function depths(ground, mode) {
  const out = {};
  for (const n of DEPTHS) {
    const d = n > 0 ? n * DEPTH_STEP[mode].up : n * DEPTH_STEP[mode].down;
    const from = mode === "dark" && d > 0 ? Math.max(L(ground), DARK_FLOOR - 0.01) : L(ground);
    out[depthKey(n)] = atL(ground, from + d);
  }
  return out;
}

// `ground` walked at its hue and chroma, `dir` (+1 lighter, -1 darker), until it
// stands `target`:1 off itself, or to the end of the lightness range.
function stepOff(ground, dir, target, minL = 0) {
  const { L: l, C, h } = srgbToOklch(ground);
  return css(aaWalk(l, C, h, ground, { target: target + 0.005, step: dir * 0.002, maxIter: 600, minL, maxL: 1 }).rgb);
}

// The side text reads best on `ground`: +1 lighter, -1 darker.
const textSide = (ground) => (contrast("#ffffff", ground) >= contrast("#000000", ground) ? 1 : -1);

// `color` itself if it reads at `target` on `ground`; else the deriver's
// contrast walk at its hue and chroma, toward `prefer` (+1 lighter, -1 darker)
// first, by default away from the ground's lightness. The walk aims a little
// past the target so the written hsl() keeps it.
function walkTo(color, ground, target, prefer) {
  if (Array.isArray(ground)) {
    // Several grounds: walk against each in turn until all pass.
    for (let i = 0; i < 4 && !ground.every((g) => paintedContrast(color, g) >= target); i++)
      for (const g of ground) color = walkTo(color, g, target, prefer);
    return color;
  }
  if (paintedContrast(color, ground) >= target) return color;
  const { L: l, C, h } = srgbToOklch(color);
  const first = prefer ?? (l >= L(ground) ? 1 : -1);
  let best, bestRatio = 0;
  for (const dir of [first, -first]) {
    const r = aaWalk(l, C, h, ground, { target: target + 0.05, step: dir * 0.005, maxIter: 400, minL: 0, maxL: 1 });
    const candidate = css(r.rgb), ratio = paintedContrast(candidate, ground);
    if (ratio >= target) return candidate;
    if (ratio > bestRatio) {
      best = candidate;
      bestRatio = ratio;
    }
  }
  return best;
}

// The tone roles and destructive of base `b`, made to read on `ground`. Text
// (each -text, destructive) walks toward the side text reads best on; a fill
// walks to the other side where it can reach 3:1 there.
function tonesOn(b, ground) {
  const side = textSide(ground);
  const out = { destructive: walkTo(b.destructive, ground, 4.5, side) };
  for (const t of TONES) {
    const fill = walkTo(b[t], ground, 3, -side);
    let fg = fill === b[t] ? b[`${t}-foreground`] : css(parseColor(onAccent(fill).color));
    // A walked fill's text-on-fill pick that reads under 4.5:1 on it is walked
    // away from the fill until it does; the fill keeps its place on the ground.
    if (fill !== b[t] && contrast(fg, fill) < 4.5) fg = walkTo(fg, fill, 4.5);
    out[t] = fill;
    out[`${t}-foreground`] = fg;
    out[`${t}-text`] = walkTo(b[`${t}-text`], ground, 4.5, side);
  }
  return out;
}

// The side of its ground the soft fills and the muted fill sit on, chosen per
// ground so that every such button on one ground presses the same way: the side
// away from the label if every one of them fits there (its rest fill and both
// steps, hover and pressed); otherwise all of them sit on the label's side.
// Sides are by the painted luminance, as contrast measures them; a candidate
// that paints the same as its ground is on neither side. So on a dark ground,
// where the muted fill has no room below, every one of them sits above.
export const sideOfGround = (c, ground) => Math.sign(contrast(paint(c), "#000000") - contrast(paint(ground), "#000000"));
// `fills` maps a role to [kind, candidates]; returns the role -> colour the ground's side picks.
function sideOf(ground, label, fills) {
  const labelSide = sideOfGround(label, ground);
  const pick = (side) => Object.fromEntries(Object.entries(fills).map(([role, [, cs]]) => [role, cs.find((c) => c && sideOfGround(c, ground) === side)]));
  const far = pick(-labelSide), near = pick(labelSide);
  const fits = Object.entries(fills).every(([role, [kind, , solid]]) => far[role] && stepsFor(kind, far[role], ground, solid));
  const out = fits ? far : near;
  for (const [role, c] of Object.entries(out)) if (!c) throw new Error(`barkui: ${role} has no fill on the label's side of its ground`);
  return out;
}

// The muted fill on `ground`, one candidate on each side: the given fill and
// its mirror across the ground, each kept if it paints 1.025:1 to 1.35:1 off the
// ground on its side, else walked in OKLCH lightness until it does. The fill's
// hue and as much of its chroma as sRGB can show are kept.
function mutedSides(muted, ground) {
  const { L: l, C, h } = srgbToOklch(muted);
  const groundL = L(ground);
  const groundRgb = paint(ground);
  const mutedSide = sideOfGround(muted, ground) || (l < groundL ? -1 : 1);
  const painted = (color) => contrast(paint(color), groundRgb);
  const onSide = (candidate, side) => {
    const fits = (color) => {
      const ratio = painted(color);
      return ratio >= MUTED_MIN && ratio <= MUTED_MAX && sideOfGround(color, ground) === side;
    };
    if (fits(candidate)) return candidate;
    const step = (painted(candidate) > MUTED_MAX ? -side : side) * 0.001;
    for (let x = L(candidate) + step; x >= 0 && x <= 1; x += step) {
      const color = css(oklchToSrgb(x, C, h));
      if (fits(color)) return color;
    }
    return null;
  };
  return [onSide(muted, mutedSide), onSide(atL(muted, 2 * groundL - l), -mutedSide)];
}

// A tone's soft fill on `ground`, one candidate on each side: the tone's own
// OKLCH hue at chroma SOFT_CHROMA (less where the gamut ends), at the lightness
// that stands SOFT_STEP:1 off the ground and keeps the tone when painted.
// sideOf picks the side.
export function softSides(fill, ground) {
  const { h } = srgbToOklch(fill), solid = paintedOklch(fill);
  const at = (dir) => {
    for (let l = L(ground) + dir * 0.002; l >= 0 && l <= 1; l += dir * 0.002) {
      const rgb = oklchToSrgb(l, SOFT_CHROMA, h);
      if (contrast(rgb, ground) < SOFT_STEP + 0.005) continue;
      const candidate = css(rgb), o = paintedOklch(candidate);
      if (o.L < SOFT_MIN_L || o.C < SOFT_FLOOR || hueOff(o.h, solid.h) > 1) continue;
      if (sideOfGround(candidate, ground) === dir && paintedContrast(candidate, ground) >= SOFT_STEP) return candidate;
    }
    return null;
  };
  return [at(-1), at(1)];
}

// The highlighted row's fill on surface `s` (its states worked out): the grey
// muted-pressed at the primary's hue, with the most chroma up to SOFT_CHROMA
// that keeps a step off the ground, the foreground at 4.5:1 and, as painted to
// 8 bits, the primary's hue within 1 degree (the lightness may move up to 0.008
// to find a painted colour that holds it). A grey primary leaves the grey.
const hueOff = (a, b) => { const d = Math.abs(a - b) % 360; return Math.min(d, 360 - d); };
function highlightOf(s) {
  const grey = s["muted-pressed"], p = srgbToOklch(paint(s.primary));
  if (p.C < NEUTRAL) return grey;
  const g = srgbToOklch(paint(grey)), ground = paint(s.background), fg = paint(s.foreground), gl = srgbToOklch(ground).L;
  for (let C = Math.min(p.C, SOFT_CHROMA); C > 0.01; C -= 0.002)
    for (const dl of [0, 0.002, -0.002, 0.004, -0.004, 0.006, -0.006, 0.008, -0.008]) {
      const c = paint(oklchToSrgb(g.L + dl, C, p.h)), o = srgbToOklch(c);
      if (hueOff(o.h, p.h) <= 1 && contrast(c, ground) >= STEP && Math.abs(o.L - gl) >= STEP_L && contrast(fg, c) >= 4.5) return css(c);
    }
  // A primary too faint to tint by (no chroma that holds the rules above) keeps the grey.
  return grey;
}

// The focus edge for one mode: `edge` itself where it stands RING_AIM:1 off
// every ground and off the halo over it, else walked in OKLCH lightness, hue and
// chroma held (eased only to stay in gamut), by the smallest step either way
// that does and whose painted hue stays within 1 degree of the edge's (a grey
// stays grey). The halo is `halo` (an hsl() with an alpha) over each ground.
// RING_AIM is a little past 3:1, so a browser's own blending keeps 3:1.
const RING_AIM = 3.03;
function ringOf(edge, halo, grounds) {
  const m = /^hsl\(([\d.]+ [\d.]+% [\d.]+%) \/ ([\d.]+)\)$/.exec(halo);
  if (!m) throw new Error(`barkui: the focus halo ${halo} is not an hsl() at an alpha`);
  const h = paint(`hsl(${m[1]})`), a = Number(m[2]);
  const pairs = grounds.map((g) => { const gr = paint(g); return [gr, paint(h.map((c, i) => c * a + gr[i] * (1 - a)))]; });
  const o = srgbToOklch(paint(edge));
  const keepsHue = (c) => { const x = srgbToOklch(c); return o.C < NEUTRAL ? x.C < NEUTRAL : hueOff(x.h, o.h) <= 1; };
  const holds = (c) => pairs.every(([g, over]) => contrast(c, g) >= RING_AIM && contrast(c, over) >= RING_AIM);
  if (holds(paint(edge))) return edge;
  for (let d = 0.001; d <= 1; d += 0.001)
    for (const dir of [-1, 1]) {
      const l = o.L + dir * d;
      if (l < 0 || l > 1) continue;
      const c = paint(oklchToSrgb(l, o.C, o.h));
      if (holds(c) && keepsHue(c)) return css(c);
    }
  throw new Error(`barkui: no lightness of ${edge} stands 3:1 off every ground and its halo`);
}

// The focus edge on a primary fill: the primary's hue and chroma at the OKLCH
// lightness that stands RING_AIM:1 off every ground and, among those, best off
// the weaker of the grounds and `fills` (the primary and its two steps on every
// surface), so it reads apart from both. Contrast rests on luminance alone, so
// the scan over lightness finds the most any colour gives.
function primaryRingOf(primary, grounds, fills) {
  const o = srgbToOklch(paint(primary));
  const g = grounds.map(paint), f = fills.map(paint);
  let best, score = 0;
  for (let i = 0; i <= 1000; i++) {
    const c = paint(oklchToSrgb(i / 1000, o.C, o.h));
    const onGround = Math.min(...g.map((x) => contrast(c, x)));
    if (onGround < RING_AIM) continue;
    const both = Math.min(onGround, ...f.map((x) => contrast(c, x)));
    if (both > score) [best, score] = [c, both];
  }
  if (!best) throw new Error(`barkui: no lightness of ${primary} stands 3:1 off every ground`);
  return css(best);
}

// A surface with hover and pressed for every control fill. The step is fixed;
// the label gives way: it is walked away from its fill until it reads 4.5:1 on
// rest, hover and pressed, one label for all three.
function withStates(s, at) {
  const out = { ...s };
  for (const [fill, , kind] of STATE_FILLS)
    [out[`${fill}-hover`], out[`${fill}-pressed`]] = statesOf(kind, s[fill], s.background, `${at}: ${fill}`, kind === "soft" ? s[fill.replace(/-soft$/, "")] : undefined);
  for (const [fill, label] of STATE_FILLS) {
    // a label that reads on the ground (a tone's text) keeps reading there too
    const on = [fill, `${fill}-hover`, `${fill}-pressed`].map((n) => out[n]);
    if (contrast(out[label], s.background) >= 4.5) on.push(s.background);
    out[label] = walkLabel(out[label], on, L(out[label]) >= L(out[fill]) ? 1 : -1);
  }
  out.highlight = highlightOf(out);
  return out;
}
// A label walked to 4.5:1 on every colour in `on`. Where the walk's colour, as
// painted, turns a tone's text more than half a degree off its hue, the label is
// instead walked in painted steps that keep the hue.
function walkLabel(label, on, dir) {
  const walked = walkTo(label, on, 4.5, dir), { L: l, C, h } = srgbToOklch(label), o = srgbToOklch(paint(walked));
  const off = (a) => { const d = Math.abs(a - h) % 360; return Math.min(d, 360 - d); };
  if (walked === label || o.C < 0.02 || off(o.h) <= 0.5) return walked;
  for (let x = l + dir * 0.001; x >= 0 && x <= 1; x += dir * 0.001) {
    const c = paint(oklchToSrgb(x, C, h));
    if (on.every((g) => contrast(c, paint(g)) >= 4.55) && off(srgbToOklch(c).h) <= 0.5) return css(c);
  }
  return walked;
}
// Give the muted fill and soft fills the same side of the ground. Walk muted
// text on its fill. On a computed surface, also walk tone text on its soft
// fill and the ground.
function withSofts(s, walk) {
  const fills = { muted: ["muted", mutedSides(s.muted, s.background)] };
  for (const t of TONES) fills[`${t}-soft`] = ["soft", softSides(s[t], s.background), s[t]];
  const out = { ...s, ...sideOf(s.background, s.foreground, fills) };
  const mutedText = walkTo(s["muted-foreground"], out.muted, 4.5);
  out["muted-foreground"] = contrast(paint(mutedText), paint(out.muted)) >= 4.5
    ? mutedText
    : walkTo(mutedText, out.muted, 4.6);
  if (walk) for (const t of TONES)
    out[`${t}-text`] = walkTo(s[`${t}-text`], [s.background, out[`${t}-soft`]], 4.5, L(s[`${t}-text`]) >= L(s.background) ? 1 : -1);
  return out;
}

/**
 * Every surface's roles and depth grounds for one skin.
 * `base[mode]` is { role: css } from the name table; `raisedGround[mode]` is
 * the studioChrome.surface-raised value. Returns
 * { mode: { surface: { ...roles, depth: { k: css } } } }.
 */
export function surfaceValues(base, raisedGround) {
  const one = (mode) => {
    const b = base[mode];
    const offset = (role) => L(b[role]) - L(b.background);
    const sunkGround = mode === "light"
      ? atL(b.background, L(b.background) - SUNKEN_LIGHT)
      : stepOff(b.background, -1, DARK_SUNKEN_STEP, -DEPTHS[0] * DEPTH_STEP.dark.down);
    const sunkMuted = atL(b.muted, L(sunkGround) + offset("muted"));
    const rg = raisedGround[mode];
    const sunken = {
      ...b,
      background: sunkGround,
      muted: sunkMuted,
      "muted-foreground": walkTo(b["muted-foreground"], sunkMuted, 4.5),
      // The inset rim that marks the well: the hairline, walked off the grounds
      // a well is cut into, base and raised, until it stands EDGE_STEP:1 off
      // both (with room for 8-bit rounding, as raised's edge).
      rim: walkTo(b.border, [b.background, rg], EDGE_STEP + 0.01, textSide(b.background)),
      selected: atL(b.selected, L(sunkGround) + offset("selected")),
      ...tonesOn(b, sunkGround),
    };
    // Raised keeps base's muted offset from its own ground, as sunken does.
    const rMuted = atL(b.muted, L(rg) + offset("muted"));
    const raised = {
      ...b, background: rg, muted: rMuted, "muted-foreground": walkTo(b["muted-foreground"], rMuted, 4.5),
      ...tonesOn(b, rg),
      // Leave room for 8-bit rounding when the edge and grounds are painted.
      edge: walkTo(b.border, [b.background, rg], EDGE_STEP + 0.01, textSide(b.background)),
    };
    const out = { base: withSofts(b, false), raised: withSofts(raised, true), sunken: withSofts(sunken, true) };
    for (const [name, surface] of Object.entries(out)) {
      const s = withStates(surface, `${mode}/${name}`);
      const depth = depths(s.background, mode);
      const input = walkToPaintedContrast(s.input, [s.background, ...Object.values(depth), s.muted, s["muted-hover"], s["muted-pressed"]], 3);
      out[name] = { ...s, depth, input };
    }
    const grounds = Object.values(out).flatMap((x) => [x.background, ...Object.values(x.depth)]);
    const ring = ringOf(b["ring-border"], b.ring, grounds);
    for (const x of Object.values(out)) x["ring-border"] = ring;
    const primaryRing = primaryRingOf(b.primary, grounds, Object.values(out).flatMap((x) => [x.primary, x["primary-hover"], x["primary-pressed"]]));
    for (const x of Object.values(out)) x["primary-ring"] = primaryRing;
    return out;
  };
  const light = one("light"), dark = one("dark");
  light.inverse = dark.base;
  dark.inverse = light.base;
  return { light, dark };
}
