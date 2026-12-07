// design/emit/barkui.mjs — the BarkUI sheet: today's skins under UI SDK's variable names.
// Part of design/emit.mjs, which registers it as a whole generated file.
//
// BarkUI, the shared UI foundation, reads UI SDK's `--ui-*` colour names plus a
// few `--bark-*` names of its own. This module writes every BarkUI skin
// (barkuiSkins below: neutral, BarkUI's own default in design/barkui-skins/,
// then each theme in design/themes/) under those names from the same derived
// slots the other surfaces read. Each skin writes every colour once as
// `light-dark(<light>, <dark>)`; each arm is the exact string the Studio region
// writes for that slot and mode (for neutral, which has no Studio region, the
// string Studio's emitter would write from its palette), so the two cannot drift.
// That is the Studio region's `hsl(<channels>)` for every name but the three the
// skin's primary draws: --ui-primary and --ui-ring-border, the primary slot's
// `hsl(<channels>)` (the edge walked where it must be), and --ui-ring, the focus
// halo, the same channels at HALO_ALPHA, `hsl(<primary channels> / 0.15)`.
// Nothing reads the sheet yet; it changes no page.
//
// The names
//   UI SDK's colours (the names its stylesheet reads):
//     --ui-background, --ui-foreground, --ui-muted, --ui-muted-foreground,
//     --ui-border, --ui-input, --ui-ring, --ui-ring-border, --ui-primary,
//     --ui-primary-foreground, --ui-destructive
//   BarkUI's own:
//     --bark-selected   a selected fill, one step past muted
//     --bark-highlight  a highlighted row's fill: the muted fill's pressed step
//                       at the primary's hue (barkui-surfaces.mjs)
//   Tones, one set per tone in success, warning, danger, info:
//     --bark-<tone>             the tone itself (a dot, an icon, a solid fill)
//     --bark-<tone>-foreground  text on a solid --bark-<tone> fill
//     --bark-<tone>-text        the tone as text on the ground or on its -soft fill
//     --bark-<tone>-soft        a soft fill for a control labelled in -text
//   The scheme follows UI SDK: `X-foreground` is what is drawn on an `X` fill.
//   Barkpark's own role names (ok, warn) become success and warning.
//
// The surface and depth axes (the BarkUI base's names and semantics)
//   Four surfaces, base, raised, sunken and inverse, each carry every
//   role above, as --bark-<surface>-<role> (--ui-destructive as
//   --bark-<surface>-destructive);
//   each also has five depth grounds, --bark-<surface>-depth-<m2|m1|1|2|3>.
//   design/emit/barkui-surfaces.mjs says where each value comes from. Base is
//   the name table below.
//
// The rules
//   Each skin is one rule, `[data-skin="<name>"], [data-bp-theme="<name>"]`
//   (a skin of BarkUI's own, such as neutral, is no Studio theme and takes
//   `[data-skin="<name>"]` alone), that writes every --bark-<surface>-* value once as
//   `light-dark(<light>, <dark>)`. The base arms are the Studio region's strings
//   for that slot in each mode. The build refuses an arm that is not an hsl()
//   colour, naming the skin, surface, role and mode. The default skin, neutral,
//   also takes `:root`, so a page with no skin attribute draws it.
//   The axis rules point the names parts read at one surface:
//     :root, [data-skin], [data-bp-theme], [data-surface="base"] -> base
//     [data-surface="raised" | "sunken" | "inverse"]  -> that surface
//     [data-depth="-2" | "-1" | "1" | "2" | "3"] -> --ui-background moves to that
//       depth of the current surface
//   A surface nests inside skin, scheme and another surface. A skin element
//   starts its subtree on its own base surface, as in the BarkUI base. Paint
//   rules in :where() give data-skin, surface and depth elements their ground,
//   text and edge colour (not data-bp-theme, which Studio pages carry today and
//   paint themselves). A raised surface without depth has a 1px outer edge in
//   --bark-raised-edge, a sunken surface has an inset 1px rim in
//   --bark-sunken-rim, and depth 1 to 3 has --ui-shadow. App rules can override
//   these zero-specificity defaults.
//   The scheme is a separate axis that only sets `color-scheme`:
//     :root, [data-color-scheme="system"]               -> light dark (the system setting)
//     [data-color-scheme="light"], [data-theme="light"] -> light
//     [data-color-scheme="dark"], [data-theme="dark"]   -> dark
//   `color-scheme` inherits and light-dark() resolves where a colour is used, so
//   a scheme on any ancestor reaches every skin below it, and a skin on any
//   element works under any scheme, with either naming or a mix. The scheme
//   rules come last so an explicit scheme on the root beats the root's default.
//   When one element carries both scheme attributes and they disagree, dark wins,
//   because the dark rule comes after the light one.

import { readdirSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { loadThemes, themePalette } from "./source.mjs";
import { alpha, hsl, STATUS_ROLES } from "./vocab.mjs";
import { depthKey, DEPTHS, pointedName, SURFACE_ROLES, SURFACES, surfaceValues } from "./barkui-surfaces.mjs";

// BarkUI's skins: its own, in design/barkui-skins/, then Barkpark's themes
// (design/themes/, loadThemes()). A skin of BarkUI's own has a theme's shape, so
// themePalette() reads it unchanged, but it is no Barkpark theme: no Studio,
// Cloud, Go or Elixir artifact reads it, and the sheet names it by data-skin
// alone. BarkUI's default is neutral, ink on paper with no accent; Barkpark's own
// default theme (DEFAULT_THEME) stays evergreen. The default comes first, so it is
// the sheet's first skin rule and the one :root carries, and every list read off
// the sheet (the showroom's skin switch, the pictures, the check's first skin)
// starts with it.
export const BARKUI_DEFAULT_SKIN = "neutral";
export const BARKUI_SKINS_DIR = join(dirname(dirname(fileURLToPath(import.meta.url))), "barkui-skins");

export function barkuiSkins(themes = loadThemes()) {
  const own = readdirSync(BARKUI_SKINS_DIR)
    .filter((f) => f.endsWith(".json"))
    .sort()
    .map((f) => {
      const spec = JSON.parse(readFileSync(join(BARKUI_SKINS_DIR, f), "utf8"));
      return { name: spec.name || f.replace(/\.json$/, ""), spec, barkuiOnly: true };
    });
  for (const { name } of own)
    if (themes.some((t) => t.name === name)) throw new Error(`barkui: design/barkui-skins/ and design/themes/ both hold a skin named ${name}`);
  const all = [...own, ...themes];
  const at = all.findIndex((t) => t.name === BARKUI_DEFAULT_SKIN);
  if (at < 0) throw new Error(`barkui: the default skin ${BARKUI_DEFAULT_SKIN} is in neither design/barkui-skins/ nor design/themes/`);
  return [all[at], ...all.slice(0, at), ...all.slice(at + 1)];
}

const TONE_NAMES = { ok: "success", warn: "warning", danger: "danger", info: "info" };

// The focus halo's alpha, one for both modes: each skin's primary at it stays
// pale off every ground and depth of every skin, beside the edge. (At the dark
// soft-tint alpha, 0.2, dark grounds read up to 1.85:1: no longer pale.)
const HALO_ALPHA = 0.15;

// [BarkUI name, source slot under tokens.color, alpha?]. A slot is a dotted
// path; the value at `<slot>.<mode>` is an HSL channel string. An alpha writes
// it at that alpha in both modes.
export const BARKUI_NAMES = [
  ["--ui-background", "bg"],
  ["--ui-foreground", "text"],
  ["--ui-muted", "muted-surface"],
  ["--ui-muted-foreground", "muted-text"],
  ["--ui-border", "border"],
  // The edge of anything a person operates (outlined button, text field,
  // select, checkbox), so it must stand at 3:1 on the ground (WCAG 1.4.11);
  // --ui-border stays the hairline for dividers and panel outlines. Studio's
  // field edge is the hairline (1.01 to 1.34:1), so the edge takes the nearest
  // slot that clears 3:1 on the base, raised and sunken grounds of every skin:
  // fg-dim, Studio's dim neutral (3.84 to 5.28:1), still far quieter than text.
  ["--ui-input", "studioChrome.fg-dim"],
  // One colour per skin, its primary slot (the skin file's own colour; the
  // neutral skin's is its ink), draws the main action, the focus ring and the
  // highlighted row (the owner's decision, 2026-12-04). The main action is the
  // primary with the ground's colour on it; barkui-surfaces.mjs walks that label
  // to 4.5:1 on rest, hover and pressed where it must.
  ["--ui-primary", "primary"],
  ["--ui-primary-foreground", "bg"],
  // base.css draws the ring offset, a 2px gap in the ground between the control
  // and a 2px edge in --ui-ring-border, so the edge reads against the ground and
  // the gap sets it off a primary control as it sets the control off the page.
  // The edge is the primary, walked to 3:1 on every ground where it must be
  // (barkui-surfaces.mjs). --ui-ring is the pale halo UI SDK draws outside the
  // edge: the primary at HALO_ALPHA, which widens the ring without standing in
  // for it.
  ["--ui-ring", "primary", HALO_ALPHA],
  ["--ui-ring-border", "primary"],
  ["--ui-destructive", "status.danger"],
  // No 1:1 slot. Studio's bg-accent is the neutral fill one step past
  // muted-surface that it uses for hover and selected rows.
  ["--bark-selected", "studioChrome.bg-accent"],
  ...STATUS_ROLES.flatMap((role) => [
    [`--bark-${TONE_NAMES[role]}`, `status.${role}`],
    [`--bark-${TONE_NAMES[role]}-foreground`, `onStatus.${role}-fg`],
    [`--bark-${TONE_NAMES[role]}-text`, `onTint.${role}-text`],
  ]),
];

function slotValue(color, slot, mode, a) {
  let node = color;
  for (const key of slot.split(".")) node = node?.[key];
  const v = node?.[mode];
  if (typeof v !== "string" || !/^[\d.]+ [\d.]+% [\d.]+%$/.test(v))
    throw new Error(`barkui: color.${slot}.${mode} is ${JSON.stringify(v)}, not HSL channels`);
  return a === undefined ? hsl(v) : `hsl(${v} / ${alpha(a)})`;
}

// A Barkpark theme under both namings; a skin of BarkUI's own under data-skin alone.
const SKINS = (name, barkuiOnly) => (barkuiOnly ? [`[data-skin="${name}"]`] : [`[data-skin="${name}"]`, `[data-bp-theme="${name}"]`]);

const ROLE_BY_NAME = new Map(SURFACE_ROLES.map((r) => [pointedName(r), r]));
for (const [n] of BARKUI_NAMES)
  if (!ROLE_BY_NAME.has(n)) throw new Error(`barkui: ${n} is in the name table but is no surface role`);
// The one colour form the sheet writes: hsl(H S% L%), optionally with an alpha.
const COLOUR = /^hsl\([\d.]+ [\d.]+% [\d.]+%(?: \/ [\d.]+)?\)$/;

/**
 * One skin's BarkUI surfaces: { mode: { surface: { role: css } } }, the values
 * the sheet writes. Studio reads its selected-row fills from here
 * (design/emit/studio.mjs), so the two cannot drift.
 */
export function skinSurfaces(name, spec) {
  const color = themePalette(spec).color;
  const perMode = (f) => ({ light: f("light"), dark: f("dark") });
  const base = perMode((mode) => Object.fromEntries(BARKUI_NAMES.map(([n, slot, a]) => [ROLE_BY_NAME.get(n), slotValue(color, slot, mode, a)])));
  try {
    return surfaceValues(base, perMode((m) => slotValue(color, "studioChrome.surface-raised", m)));
  } catch (e) {
    throw new Error(e.message.replace(/^barkui: /, `barkui: ${name}/`));
  }
}

function skinRule({ name, spec, barkuiOnly }, isDefault) {
  const selectors = [...(isDefault ? [":root"] : []), ...SKINS(name, barkuiOnly)];
  const v = skinSurfaces(name, spec);
  const pair = (s, key, pick) => {
    const arm = (mode) => {
      const c = pick(v[mode]);
      if (typeof c !== "string" || !COLOUR.test(c))
        throw new Error(`barkui: skin ${name}, surface ${s}, ${key}, ${mode}: ${JSON.stringify(c)} is not an hsl() colour`);
      return c;
    };
    return `  --bark-${s}-${key}: light-dark(${arm("light")}, ${arm("dark")});`;
  };
  const body = [
    ...SURFACES.flatMap((s) => [
      ...SURFACE_ROLES.map((r) => pair(s, r, (m) => m[s][r])),
      ...DEPTHS.map(depthKey).map((k) => pair(s, `depth-${k}`, (m) => m[s].depth[k])),
    ]),
    pair("raised", "edge", (m) => m.raised.edge),
    pair("sunken", "rim", (m) => m.sunken.rim),
  ];
  return `${selectors.join(",\n")} {\n${body.join("\n")}\n}`;
}

// The axes. One rule per surface points the names parts read at that surface;
// base is also the default on the root and on every skin element, so a skin set
// inside a surface starts its subtree on its own base, as in the BarkUI base.
// Each depth rule moves only the background, to the current surface's step.
// The paint rules give a data-skin, surface or depth element its ground, text
// and edge colour; they sit in :where() so any rule an app writes wins over them.
// data-bp-theme gets the variables but no paint: Studio pages carry it today
// and paint their own ground.
function axisRules() {
  const point = (s) => [
    ...SURFACE_ROLES.map((r) => `  ${pointedName(r)}: var(--bark-${s}-${r});`),
    ...DEPTHS.map(depthKey).map((k) => `  --bark-depth-${k}: var(--bark-${s}-depth-${k});`),
  ].join("\n");
  return [
    `:root,\n[data-skin],\n[data-bp-theme],\n[data-surface="base"] {\n${point("base")}\n}`,
    ...SURFACES.slice(1).map((s) => `[data-surface="${s}"] {\n${point(s)}\n}`),
    ...DEPTHS.map((n) => `[data-depth="${n}"] {\n  --ui-background: var(--bark-depth-${depthKey(n)});\n}`),
    ":where([data-skin], [data-surface], [data-depth]) {\n  background-color: var(--ui-background);\n  color: var(--ui-foreground);\n  border-color: var(--ui-border);\n}",
    ':where([data-surface="raised"]:not([data-depth])) {\n  box-shadow: 0 0 0 1px var(--bark-raised-edge);\n}',
    ':where([data-surface="sunken"]) {\n  box-shadow: inset 0 0 0 1px var(--bark-sunken-rim);\n}',
    ':where([data-depth="1"], [data-depth="2"], [data-depth="3"]) {\n  box-shadow: var(--ui-shadow);\n}',
    // A sunken well with a depth keeps its rim (in dark its only marker) under
    // the depth shadow; with no --ui-shadow on the page the rim still draws.
    ':where([data-surface="sunken"][data-depth="1"], [data-surface="sunken"][data-depth="2"], [data-surface="sunken"][data-depth="3"]) {\n  box-shadow: inset 0 0 0 1px var(--bark-sunken-rim), var(--ui-shadow, 0 0 #0000);\n}',
  ];
}

const SCHEME_RULES = [
  ':root,\n[data-color-scheme="system"] {\n  color-scheme: light dark;\n}',
  '[data-color-scheme="light"],\n[data-theme="light"] {\n  color-scheme: light;\n}',
  '[data-color-scheme="dark"],\n[data-theme="dark"] {\n  color-scheme: dark;\n}',
];

// The whole file. The first skin is the default (barkuiSkins() puts neutral
// first): its rule also takes :root and comes before every other skin's, so a
// skin attribute wins on equal specificity.
export function barkuiSheet(themes = barkuiSkins()) {
  return [
    "/* GENERATED by design/emit.mjs from design/barkui-skins/*.json and design/themes/*.json (design/emit/barkui.mjs).",
    "   Do not edit; regenerate: node design/emit.mjs --write",
    "   Every skin under BarkUI's variable names (UI SDK's --ui-* plus --bark-*), each colour a light-dark() pair. */",
    ...themes.map((skin, i) => skinRule(skin, i === 0)),
    ...axisRules(),
    ...SCHEME_RULES,
    "",
  ].join("\n");
}
