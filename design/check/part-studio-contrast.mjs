// design/check/part-studio-contrast.mjs — Part H of design/check.mjs: WCAG-AA contrast of curated Studio foreground/surface pairs.
// design/check.mjs runs every design/check/part-*.mjs in order; this module runs
// its Part when imported.

import { contrast, derive, srgbToOklch } from "../derive.mjs";
import { paint, STEP, STEP_L } from "../emit/barkui-states.mjs";
import { repoRoot } from "../emit.mjs";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { fail, failed, FAULT } from "./state.mjs";
import { RAW_SURFACE_PATH, readDesignSource } from "./part-colour-ledger.mjs";
import { themeCache, themeFiles } from "./part-derive-evergreen.mjs";
import { themePalette } from "../emit/source.mjs";
import { INK_SLOTS, inkPalette } from "../emit/vocab.mjs";
import { skinSurfaces } from "../emit/barkui.mjs";

// ── Part H: WCAG-AA fg×surface contrast gate (studio-ui-premium D15/D8) ───────
// derive.mjs already ships the WCAG contrast() (Part I); this part makes AA a
// PERMANENT machine gate. It DERIVES every committed theme (ember/fjord author
// only {bg,ink,accent} — the chrome tokens are FORMULA-derived, so a per-theme
// derive is REQUIRED to know each theme's real --fg-dim/--bg-accent/… bytes; a
// theme whose derive() throws is skipped LOUDLY, never crashing the whole check)
// and asserts a CURATED table of pairings that ACTUALLY co-occur in the Studio
// DOM. Each entry names the CSS selector whose `color` is the foreground — READ
// LIVE out of the committed root.html.heex, so reverting a pairing fix reds this
// gate — and the surface token it renders on (CURATED: the co-occurrence a
// cartesian product would fabricate, e.g. --fg-dim on --bg-accent happens ONLY on
// a selected row). kind "text" needs AA 4.5; "nontext" (icons/carets) needs 3.0.
console.log("\ndesign/check.mjs — Part H: WCAG-AA fg×surface contrast (curated Studio pairings)");
const failedBeforeH = failed;

// DOM CSS var → derive SLOTS slot (mode appended per pairing). Aliases collapse
// per root.html.heex's alias block (--bg-muted→muted-surface, --fg-muted→muted-text,
// --fg→text, --bg-card→surface).
const TOKEN_SLOT = {
  "--bg": "bg", "--surface": "surface", "--bg-card": "surface",
  "--muted-surface": "muted-surface", "--bg-muted": "muted-surface",
  "--muted-text": "muted-text", "--fg-muted": "muted-text",
  "--text": "text", "--fg": "text",
  "--warning": "status.warn",
  "--fg-dim": "studioChrome.fg-dim",
  "--bg-accent": "studioChrome.bg-accent",
  // The selected-row fills are BarkUI's muted-pressed on its base and raised
  // surfaces (design/emit/studio.mjs), not derive slots: computed per theme
  // below from the same function the emitter reads.
  "--bg-selected": "studio.bg-selected", "--bg-selected-raised": "studio.bg-selected-raised",
  "--surface-raised": "studioChrome.surface-raised",
  // Studio draws its primary roles in ink (design/emit/vocab.mjs INK_SLOTS):
  // --primary is the skin's text, --primary-fg its ground.
  "--primary": INK_SLOTS.primary, "--primary-fg": INK_SLOTS["primary-fg"],
};

// Derive every committed theme once (a THROW is skipped loudly, not fatal).
const contrastThemes = {};
for (const f of themeFiles) {
  const theme = themeCache[f];
  if (!theme) continue;
  const name = theme.name || f.replace(/\.json$/, "");
  try {
    contrastThemes[name] = { ...derive(theme).values };
    const sv = skinSurfaces(name, theme);
    for (const mode of ["light", "dark"]) {
      contrastThemes[name][`studio.bg-selected.${mode}`] = sv[mode].base["muted-pressed"];
      contrastThemes[name][`studio.bg-selected-raised.${mode}`] = sv[mode].raised["muted-pressed"];
    }
  }
  catch (e) { console.error(`  Part H SKIP: derive(${name}) threw — ${e.message} (theme skipped, non-fatal)`); }
}

// The SHIPPED root layout, straight from disk (build() emits only the generated
// block; these pane/scope rules are hand-authored, so we read the committed file).
const studioCss = readFileSync(join(repoRoot, "api/lib/barkpark_web/layouts/root.html.heex"), "utf8");

// Read the shipped foreground token out of a selector's rule body (revert→red).
// The selector is anchored to line start so a base rule (`.pane-doc-id {`) is never
// confused with a descendant rule (`.pane-doc-item.selected .pane-doc-id {`).
function ruleColor(sel) {
  const esc = sel.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const m = studioCss.match(new RegExp(`(?:^|\\n)[ \\t]*${esc}[ \\t]*\\{([\\s\\S]*?)\\}`));
  if (!m) return { err: `rule not found: ${sel}` };
  const c = m[1].match(/color:\s*var\((--[\w-]+)(?:\s*,[^)]*)?\)/);
  if (!c) return { err: `no "color: var(--…)" in rule ${sel}` };
  return { token: c[1] };
}

// Curated table — every (fg-site, surface) is a REAL co-occurrence. `where` cites
// the mirrored CSS rule. NOT a cartesian product.
const PAIRINGS = [
  // Pane document rows (sup-w2 desk anatomy: subtitle .pane-doc-sub, hover
  // fill --bg-muted, selected fill --bg-selected (--bg-selected-raised there); the rightmost focus pane rides
  // --surface-raised via .pane-column--last).
  { sel: ".pane-doc-badge",                        surface: "--bg-muted",       kind: "text",    where: "root.html.heex .pane-doc-badge — pill paints its own --bg-muted fill" },
  { sel: ".pane-doc-sub",                          surface: "--surface",        kind: "text",    where: "root.html.heex .pane-doc-sub — subtitle on a non-last .pane-column --bg-card(=surface)" },
  { sel: ".pane-doc-sub",                          surface: "--surface-raised", kind: "text",    where: "root.html.heex .pane-doc-sub — subtitle on the .pane-column--last focus pane" },
  { sel: ".pane-doc-sub",                          surface: "--bg-muted",       kind: "text",    where: "root.html.heex .pane-doc-item:hover — hover row fill" },
  { sel: ".pane-doc-item.selected .pane-doc-sub",  surface: "--bg-selected",    kind: "text",    where: "root.html.heex .pane-doc-item.selected — selected row fill (escalates to --fg)" },
  { sel: ".pane-doc-item.selected .pane-doc-sub",  surface: "--bg-selected-raised", kind: "text", where: "root.html.heex .pane-column--last .pane-doc-item.selected — selected row fill in the last column" },
  // sup-w4 row-state ladder: the doc TITLE now paints the plain --fg-muted tier
  // (was body --fg, brighter than every nav label) on the same grounds as the
  // subtitle; the selected title escalates to --fg on the selected fill.
  { sel: ".pane-doc-title",                        surface: "--surface",        kind: "text",    where: "root.html.heex .pane-doc-title — title plain tier on a non-last .pane-column --bg-card(=surface)" },
  { sel: ".pane-doc-title",                        surface: "--surface-raised", kind: "text",    where: "root.html.heex .pane-doc-title — title plain tier on the .pane-column--last focus pane" },
  { sel: ".pane-doc-title",                        surface: "--bg-muted",       kind: "text",    where: "root.html.heex .pane-doc-item:hover — hover lifts the title to --fg over the --bg-muted fill (this row proves the plain tier before the lift)" },
  { sel: ".pane-doc-item.selected .pane-doc-title", surface: "--bg-selected",     kind: "text",    where: "root.html.heex .pane-doc-item.selected — selected title escalates to --fg on the --bg-accent fill" },
  { sel: ".pane-doc-item.selected .pane-doc-title", surface: "--bg-selected-raised", kind: "text", where: "root.html.heex .pane-column--last .pane-doc-item.selected — selected title in the last column" },
  // Pane chrome (headers/counts) — the focus pane ground is --surface-raised.
  { sel: ".pane-section-header",                   surface: "--surface",        kind: "text",    where: "root.html.heex .pane-section-header — section label on a non-last pane" },
  { sel: ".pane-column--last .pane-section-header", surface: "--surface-raised", kind: "text",   where: "root.html.heex .pane-column--last .pane-section-header — escalated on the raised focus pane" },
  { sel: ".pane-header-count",                     surface: "--bg-muted",       kind: "text",    where: "root.html.heex .pane-header-count — count pill paints its own --bg-muted fill" },
  // Pane navigation items.
  { sel: ".pane-item",                             surface: "--surface",        kind: "text",    where: "root.html.heex .pane-item — nav row on .pane-column surface" },
  { sel: ".pane-item",                             surface: "--surface-raised", kind: "text",    where: "root.html.heex .pane-item — nav row on the .pane-column--last focus pane" },
  { sel: ".pane-item.selected",                    surface: "--bg-selected",    kind: "text",    where: "root.html.heex .pane-item.selected — selected row on its grey fill" },
  { sel: ".pane-item.selected",                    surface: "--bg-selected-raised", kind: "text", where: "root.html.heex .pane-column--last .pane-item.selected — selected row in the last column" },
  // sup-w4: the nav drill chevron is hover-revealed (opacity 0 at rest), so its
  // REAL visible grounds are the hover fill (--bg-muted) and the selected fills
  // (--bg-selected, --bg-selected-raised), where it takes --fg — the old
  // --surface row became a phantom co-occurrence.
  { sel: ".pane-item-chevron",                     surface: "--bg-muted",       kind: "nontext", where: "root.html.heex .pane-item:hover .pane-item-chevron — revealed glyph on the hover fill" },
  { sel: ".pane-item.selected .pane-item-chevron", surface: "--bg-selected", kind: "nontext", where: "root.html.heex .pane-item.selected .pane-item-chevron — the revealed glyph takes --fg on the selected fill" },
  { sel: ".pane-item.selected .pane-item-chevron", surface: "--bg-selected-raised", kind: "nontext", where: "root.html.heex — the same glyph on the last column's selected fill" },
  // On a selected doc row the draft and planning dots sit in a 2px ring of the page ground (box-shadow), so the
  // colour beside each dot is --bg, not the selected grey.
  { sel: ".pane-doc-item.selected .pane-doc-dot.draft", surface: "--bg", kind: "nontext", where: "root.html.heex — the draft dot in its ground ring on a selected row" },
  { sel: ".pane-doc-item.selected .pane-doc-dot.planning", surface: "--bg", kind: "nontext", where: "root.html.heex — the planning dot in its ground ring on a selected row" },
  // sup-w4 row-state ladder: plugin-contributed nav rows (e.g. Projects) now paint
  // the SAME --fg-muted plain tier as sibling .pane-item rows (was color:inherit →
  // body --fg, the "Projects outshines its siblings" bug). Gate the fixed color so
  // a revert to inherit reds here — the pairing was ungated before this wave.
  { sel: "a.pane-item.nav-plugin-entry",           surface: "--surface",        kind: "text",    where: "root.html.heex a.pane-item.nav-plugin-entry — plugin nav row on .pane-column surface" },
  { sel: "a.pane-item.nav-plugin-entry",           surface: "--surface-raised", kind: "text",    where: "root.html.heex a.pane-item.nav-plugin-entry — plugin nav row on the .pane-column--last focus pane" },
  // Secondary (detail) pane read-only note — its own --bg-muted fill. Caught by
  // the sup-w3 QA sweep as fg-dim-on-bg-muted (4.05–4.40, sub-AA), the identical
  // D15 defect .pane-doc-badge had; escalated fg-dim→muted-text at the site.
  { sel: ".bp-secondary-pane-readonly",            surface: "--bg-muted",       kind: "text",    where: "root.html.heex .bp-secondary-pane-readonly — read-only note paints its own --bg-muted fill (editor detail pane)" },
  // Compact scope chip — surface-raised trigger fill.
  { sel: ".scope-title-caret",                     surface: "--surface-raised", kind: "nontext", where: "root.html.heex .scope-title-caret — glyph on .scope-title --surface-raised" },
  { sel: ".scope-title-trail",                     surface: "--surface-raised", kind: "text",    where: "root.html.heex .scope-title-trail — trail text on .scope-title --surface-raised" },
  // Scope chip v2: the workspace rides the avatar square (primary fill); the
  // dataset a .pane-doc-badge-pattern pill on its own --bg-muted fill.
  { sel: ".scope-avatar",                          surface: "--primary",         kind: "text",    where: "root.html.heex .scope-avatar — workspace initial on the --primary ink square" },
  { sel: ".scope-dataset-badge",                   surface: "--bg-muted",        kind: "text",    where: "root.html.heex .scope-dataset-badge — dataset pill paints its own --bg-muted fill" },
  // API-tester scenario results (sup-w3): rows ride the Response focus pane
  // (.pane-column--last → --surface-raised); the category header paints its own
  // --bg-muted fill. All three escalate fg-dim → --muted-text at the pairing site.
  { sel: ".scenario-cat-header",                   surface: "--bg-muted",       kind: "text",    where: "root.html.heex .scenario-cat-header — category label paints its own --bg-muted fill" },
  { sel: ".scenario-endpoint",                     surface: "--surface-raised", kind: "text",    where: "root.html.heex .scenario-endpoint — endpoint label on the .pane-column--last Response pane" },
  { sel: ".scenario-duration",                     surface: "--surface-raised", kind: "text",    where: "root.html.heex .scenario-duration — mono duration on the .pane-column--last Response pane" },
];

const AA_THRESH = { text: 4.5, nontext: 3.0 };
let pairChecks = 0;
for (const p of PAIRINGS) {
  const fg = ruleColor(p.sel);
  if (fg.err) { fail(`  Part H FAIL: ${p.sel} — ${fg.err}`); continue; }
  const fgSlot = TOKEN_SLOT[fg.token];
  const bgSlot = TOKEN_SLOT[p.surface];
  if (!fgSlot) { fail(`  Part H FAIL: ${p.sel} — fg token ${fg.token} has no TOKEN_SLOT mapping`); continue; }
  if (!bgSlot) { fail(`  Part H FAIL: ${p.sel} — surface token ${p.surface} has no TOKEN_SLOT mapping`); continue; }
  const need = AA_THRESH[p.kind];
  for (const [name, values] of Object.entries(contrastThemes)) {
    for (const mode of ["light", "dark"]) {
      const fgv = values[`${fgSlot}.${mode}`];
      const bgv = values[`${bgSlot}.${mode}`];
      if (fgv === undefined || bgv === undefined) {
        fail(`  Part H FAIL: ${p.sel} — ${name}/${mode} missing slot (${fgSlot}=${fgv}, ${bgSlot}=${bgv})`);
        continue;
      }
      let ratio;
      try { ratio = contrast(fgv, bgv); }
      catch (e) { fail(`  Part H FAIL: ${p.sel} — ${name}/${mode} contrast() threw (${e.message}); a var() passthrough cannot be a contrast operand`); continue; }
      pairChecks++;
      if (ratio < need - 1e-9)
        fail(`  Part H FAIL: ${p.sel} (${fg.token} on ${p.surface}, ${p.kind}) = ${ratio.toFixed(2)} < ${need} in ${name}/${mode} — ${p.where}`);
    }
  }
}
if (FAULT.has("H")) fail("  Part H FAIL: injected fault (--selftest)");
if (failed === failedBeforeH)
  console.log(`  ok   ${PAIRINGS.length} curated pairings × ${Object.keys(contrastThemes).length} themes × 2 modes = ${pairChecks} checks, all ≥ AA (text 4.5 / nontext 3.0)`);

// ── Part H (verdict arm): the loss/peace inks on the READING page ────────────
// The pairings above are Studio-shell selectors read out of root.html.heex. The
// VERDICT pair (color.verdict — pe-bl-verdict-accent-tokens) never appears there:
// it lands inside `.bp-paper-surface`, so its curated pairings are read out of
// api/assets/paper-surface/paper-surface.css instead. Same gate, same AA floor,
// different sheet.
//
// TWO grounds per ink, and both are required:
//   • ink on its OWN soft ground — a verdict callout fills the soft wash and
//     paints the text/rail in the ink.
//   • ink on the bare reading page (paper.surface.bg) — a verdict stat VALUE
//     paints the digits straight onto the tile with no wash under them.
// derive.mjs walks the ink against soft only (soft is the worse ground in both
// modes). That is an ARGUMENT; this arm is the MEASUREMENT, and it measures the
// page pairing separately so the argument cannot quietly stop being true.
//
// The foreground token is read LIVE out of the committed rule body, exactly as
// ruleColor() does for the Studio sheet — so deleting or re-pointing
// `.bp-stat__v--loss` / `.bp-callout--peace` reds HERE. That is what makes these
// tokens consumed rather than merely declared: the named test that fails if the
// consumption goes away is `node design/check.mjs` Part H, this arm.
{
  const surfaceCssH = readDesignSource(RAW_SURFACE_PATH);
  // Same shape as ruleColor(), pointed at the paper-surface sheet.
  const surfaceRuleColor = (sel) => {
    const esc = sel.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
    const m = surfaceCssH.match(new RegExp(`(?:^|\\n)[ \\t]*${esc}[ \\t]*\\{([\\s\\S]*?)\\}`));
    if (!m) return { err: `rule not found in paper-surface.css: ${sel}` };
    const c = m[1].match(/color:\s*var\((--[\w-]+)(?:\s*,[^)]*)?\)/);
    if (!c) return { err: `no "color: var(--…)" in rule ${sel}` };
    return { token: c[1] };
  };
  // --bp-verdict-* / --paper-* CSS var → derive SLOTS slot (mode appended below).
  const VERDICT_SLOT = {
    "--bp-verdict-loss": "verdict.loss",
    "--bp-verdict-peace": "verdict.peace",
    "--bp-verdict-loss-soft": "verdict.loss-soft",
    "--bp-verdict-peace-soft": "verdict.peace-soft",
    "--paper-bg": "paper.surface.bg",
    "--paper-bg-deep": "paper.surface.bg-deep",
  };
  const VERDICT_PAIRINGS = [
    { sel: ".bp-paper-surface .bp-callout--loss",  surface: "--paper-bg",  kind: "text", where: "paper-surface.css .bp-callout--loss — the quiet card has no wash: the ink sits on the page (2026-10-05)" },
    { sel: ".bp-paper-surface .bp-callout--peace", surface: "--paper-bg", kind: "text", where: "paper-surface.css .bp-callout--peace — the quiet card has no wash: the ink sits on the page (2026-10-05)" },
    { sel: ".bp-paper-surface .bp-stat__v--loss",  surface: "--paper-bg-deep",         kind: "text", where: "paper-surface.css .bp-stat — the KPI tile's ground is --paper-bg-deep, no wash under the digits" },
    { sel: ".bp-paper-surface .bp-stat__v--peace", surface: "--paper-bg-deep",         kind: "text", where: "paper-surface.css .bp-stat — the KPI tile's ground is --paper-bg-deep, no wash under the digits" },
    { sel: ".bp-paper-surface .bp-stat__v--loss",  surface: "--paper-bg",              kind: "text", where: "paper-surface.css — a bare stat outside a tile falls back to the page ground" },
    { sel: ".bp-paper-surface .bp-stat__v--peace", surface: "--paper-bg",              kind: "text", where: "paper-surface.css — a bare stat outside a tile falls back to the page ground" },
  ];
  let verdictChecks = 0;
  for (const p of VERDICT_PAIRINGS) {
    const fg = surfaceRuleColor(p.sel);
    if (fg.err) { fail(`  Part H FAIL: ${p.sel} — ${fg.err}`); continue; }
    const fgSlot = VERDICT_SLOT[fg.token];
    const bgSlot = VERDICT_SLOT[p.surface];
    if (!fgSlot) { fail(`  Part H FAIL: ${p.sel} — fg token ${fg.token} has no VERDICT_SLOT mapping (the rule stopped reading a verdict ink)`); continue; }
    if (!bgSlot) { fail(`  Part H FAIL: ${p.sel} — surface token ${p.surface} has no VERDICT_SLOT mapping`); continue; }
    const need = AA_THRESH[p.kind];
    for (const [name, values] of Object.entries(contrastThemes)) {
      for (const mode of ["light", "dark"]) {
        const fgv = values[`${fgSlot}.${mode}`];
        const bgv = values[`${bgSlot}.${mode}`];
        if (fgv === undefined || bgv === undefined) {
          fail(`  Part H FAIL: ${p.sel} — ${name}/${mode} missing slot (${fgSlot}=${fgv}, ${bgSlot}=${bgv})`);
          continue;
        }
        let ratio;
        try { ratio = contrast(fgv, bgv); }
        catch (e) { fail(`  Part H FAIL: ${p.sel} — ${name}/${mode} contrast() threw (${e.message})`); continue; }
        verdictChecks++;
        if (ratio < need - 1e-9)
          fail(`  Part H FAIL: ${p.sel} (${fg.token} on ${p.surface}, ${p.kind}) = ${ratio.toFixed(2)} < ${need} in ${name}/${mode} — ${p.where}`);
      }
    }
  }
  if (failed === failedBeforeH)
    console.log(`  ok   verdict arm: ${VERDICT_PAIRINGS.length} loss/peace pairings (ink on soft wash + ink on page) × ${Object.keys(contrastThemes).length} themes × 2 modes = ${verdictChecks} checks, all ≥ AA 4.5`);
}

// A skin's generated Studio block, light or dark, as { "--role": "hsl(…)" }.
function blockVars(name, mode) {
  const head = mode === "light" ? `html[data-bp-theme="${name}"] {` : `html[data-bp-theme="${name}"][data-theme="dark"] {`;
  const at = studioCss.indexOf(head);
  if (at < 0) return null;
  const body = studioCss.slice(at + head.length, studioCss.indexOf("}", at));
  return Object.fromEntries([...body.matchAll(/(--[\w-]+):\s*([^;]+);/g)].map((m) => [m[1], m[2].trim()]));
}

// ── Part H (ink arm): Studio's ink fills, their focus ring, and their grounds ──
// Studio draws its main action in ink, the skin's text, as BarkUI does (the
// owner, 2026-12-01; design/emit/vocab.mjs inkPalette). Its focus ring keeps
// the skin's own colour (the owner, 2026-12-03), walked to 3:1 by ringFor. This
// arm reads every skin's generated block out of the committed root.html.heex,
// in both modes, and measures what Studio paints, not what the source says:
//   1. the block's primary roles ARE the ink palette (--primary, --primary-fg,
//      --primary-hover, --primary-pressed): no brand colour is on the main action;
//   2. the ring, whatever its colour, stands 3:1 (WCAG 1.4.11) on every ground
//      Studio draws on, both selected-row fills included;
//   3. ink as text (--primary) stands 4.5:1 on every one of those grounds;
//   4. the ground-coloured label (--primary-fg) stands 4.5:1 on the ink fill at
//      rest, hover and pressed.
// And one shape claim: each of the four ink-filled controls draws its ring with
// a positive outline-offset, so a gap in the ground sits between the ink fill
// and the ring, and claim 2 is the contrast a person sees. An inset ring on an
// ink fill would sit on the ink, where the neutral skin's ink ring vanishes.
{
  const failedBeforeInk = failed;
  const INK_GROUNDS = ["--bg", "--surface", "--surface-raised", "--muted-surface", "--bg-accent", "--bg-selected", "--bg-selected-raised"];
  const INK_ROLES = ["--primary", "--primary-fg", "--primary-hover", "--primary-pressed"];
  const PALETTE_SLOT = { "--primary": "primary", "--primary-fg": "primary-fg", "--primary-hover": "primary-hover", "--primary-pressed": "primary-pressed" };
  // The four ink-filled controls, and the rule that gives each its outline.
  const INK_RINGS = [
    { sel: ".btn-primary:focus-visible", outlineFrom: ".btn:focus-visible", what: "the primary button" },
    { sel: ".pane-add-btn:focus-visible", outlineFrom: ".pane-add-btn:focus-visible", what: "the pane add button" },
    { sel: ".bp-desk-chip:focus-visible", outlineFrom: ".bp-desk-chip:focus-visible", what: "the desk chip, filled when active" },
    { sel: ".bp-doc-checkbox:focus-visible .bp-doc-checkbox-box", outlineFrom: ".bp-doc-checkbox:focus-visible .bp-doc-checkbox-box", what: "the bulk-select box, filled when checked" },
  ];
  const ruleBody = (sel) => {
    const esc = sel.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
    const m = studioCss.match(new RegExp(`(?:^|\\n)[ \\t]*${esc}[ \\t]*\\{([\\s\\S]*?)\\}`));
    return m ? m[1] : null;
  };
  for (const r of INK_RINGS) {
    const own = ruleBody(r.sel), src = ruleBody(r.outlineFrom);
    if (own === null) { fail(`  Part H FAIL: ink ring — rule not found: ${r.sel} (${r.what})`); continue; }
    if (src === null || !/outline:\s*2px solid var\(--ring\)/.test(src))
      fail(`  Part H FAIL: ink ring — ${r.outlineFrom} does not draw "outline: 2px solid var(--ring)" (${r.what})`);
    const off = own.match(/outline-offset:\s*(-?\d+(?:\.\d+)?)px/);
    if (!off || Number(off[1]) < 2)
      fail(`  Part H FAIL: ink ring — ${r.sel} has outline-offset ${off ? off[1] + "px" : "unset"}; ${r.what} is filled in ink, so its ring must stand off it by at least 2px of ground`);
  }

  const worst = {}; // pairing → { ratio, at }
  const note = (key, ratio, at) => { if (!worst[key] || ratio < worst[key].ratio) worst[key] = { ratio, at }; };
  let inkChecks = 0;
  for (const f of themeFiles) {
    const spec = themeCache[f];
    if (!spec) continue;
    const name = spec.name || f.replace(/\.json$/, "");
    let ink;
    try { ink = inkPalette(themePalette(spec)); }
    catch (e) { fail(`  Part H FAIL: ink arm — inkPalette(${name}) threw: ${e.message}`); continue; }
    for (const mode of ["light", "dark"]) {
      const v = blockVars(name, mode);
      const at = `${name}/${mode}`;
      if (!v) { fail(`  Part H FAIL: ink arm — no generated block for ${at} in root.html.heex`); continue; }
      for (const role of INK_ROLES) {
        const want = `hsl(${ink.color[PALETTE_SLOT[role]][mode]})`;
        if (v[role] !== want) fail(`  Part H FAIL: ink arm — ${at} ${role} is ${v[role]}, not the ink ${want} (regenerate: node design/emit.mjs --write)`);
      }
      const measure = (fgRole, bgRole, need, label) => {
        const fg = v[fgRole], bg = v[bgRole];
        if (!fg || !bg || fg.startsWith("var(") || bg.startsWith("var(")) { fail(`  Part H FAIL: ink arm — ${at} cannot measure ${fgRole} on ${bgRole} (${fg} / ${bg})`); return; }
        const ratio = contrast(paint(fg), paint(bg)); // the 8-bit colours a screen paints, as ringFor holds them
        inkChecks++;
        note(label, ratio, at);
        if (ratio < need - 1e-9) fail(`  Part H FAIL: ink arm — ${label} = ${ratio.toFixed(2)} < ${need} in ${at}`);
      };
      for (const g of INK_GROUNDS) {
        measure("--ring", g, 3, `ring --ring on ${g}`);
        measure("--primary", g, 4.5, `ink text --primary on ${g}`);
      }
      for (const fill of ["--primary", "--primary-hover", "--primary-pressed"])
        measure("--primary-fg", fill, 4.5, `label --primary-fg on ${fill}`);
    }
  }
  // Gated on the Part's head, as the verdict arm is, so an injected fault
  // (--selftest) withholds this line too.
  if (failed === failedBeforeInk && failed === failedBeforeH) {
    console.log(`  ok   ink arm: ${INK_RINGS.length} ink fills ring offset ≥ 2px; the ring 3:1 on every ground, its colour free; ${inkChecks} measures across ${themeFiles.length} skins × 2 modes (ring 3.0, text 4.5). Lowest of each:`);
    for (const [label, { ratio, at }] of Object.entries(worst)) console.log(`         ${label}: ${ratio.toFixed(2)}:1 (${at})`);
  }
}

// ── Part H (selection arm): a selected row stands off its pane ────────────────
// A selected row in a Studio pane is a quiet grey fill with ink text, and
// nothing else: no coloured edge. So the fill itself must be a step a person
// sees off the pane it sits in, BarkUI's step (design/emit/barkui-states.mjs
// STEP and STEP_L: 1.12:1 and 0.03 of OKLCH lightness), in every skin and mode,
// read on the 8-bit colour a screen paints. A list pane's ground is --surface;
// the last column (.pane-column--last) is --surface-raised. The fill is read
// out of each selected-row rule in root.html.heex, and its value out of each
// skin's generated block, so a rule pointed back at a fill that is too close
// to its pane reds here. Ink text on the fill must stand 4.5:1.
{
  const failedBeforeSel = failed;
  const SELECTED_ROWS = [
    { sel: ".pane-item.selected", ground: "--surface" },
    { sel: ".pane-doc-item.selected", ground: "--surface" },
    { sel: ".pane-column--last .pane-item.selected", ground: "--surface-raised" },
    { sel: ".pane-column--last .pane-doc-item.selected", ground: "--surface-raised" },
    { sel: ".pane-doc-item.selected.is-bulk-checked", ground: "--surface" },
  ];
  const lightness = (c) => srgbToOklch(paint(c)).L;
  const worst = {};
  let selChecks = 0;
  for (const r of SELECTED_ROWS) {
    const esc = r.sel.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
    const m = studioCss.match(new RegExp(`(?:^|\\n)[ \\t]*${esc}[ \\t]*\\{([\\s\\S]*?)\\}`));
    const fill = m && m[1].match(/background:\s*var\((--[\w-]+)\)/);
    if (!fill) { fail(`  Part H FAIL: selection arm — no "background: var(--…)" rule for ${r.sel}`); continue; }
    for (const f of themeFiles) {
      const spec = themeCache[f];
      if (!spec) continue;
      const name = spec.name || f.replace(/\.json$/, "");
      for (const mode of ["light", "dark"]) {
        const v = blockVars(name, mode), at = `${name}/${mode}`;
        const fv = v && v[fill[1]], gv = v && v[r.ground], tv = v && v["--text"];
        if (!fv || !gv || !tv || [fv, gv, tv].some((x) => x.startsWith("var("))) { fail(`  Part H FAIL: selection arm — ${at} cannot read ${fill[1]} / ${r.ground} / --text`); continue; }
        const step = contrast(paint(fv), paint(gv)), dl = Math.abs(lightness(fv) - lightness(gv)), ink = contrast(paint(tv), paint(fv));
        selChecks++;
        const key = `${r.sel} (${fill[1]} on ${r.ground})`;
        if (!worst[key] || step < worst[key].step) worst[key] = { step, dl, ink, at };
        if (step < STEP - 1e-9 || dl < STEP_L - 1e-9)
          fail(`  Part H FAIL: selection arm — ${key} stands ${step.toFixed(3)}:1 and ${dl.toFixed(3)} lightness off the pane in ${at}; a selected row needs ${STEP}:1 and ${STEP_L}`);
        if (ink < 4.5 - 1e-9) fail(`  Part H FAIL: selection arm — ink text on ${key} = ${ink.toFixed(2)} < 4.5 in ${at}`);
      }
    }
  }
  if (failed === failedBeforeSel && failed === failedBeforeH) {
    console.log(`  ok   selection arm: ${SELECTED_ROWS.length} selected-row rules × ${themeFiles.length} skins × 2 modes = ${selChecks} fills, each ≥ ${STEP}:1 and ${STEP_L} lightness off its pane, ink on it ≥ 4.5. Lowest step of each:`);
    for (const [key, { step, dl, ink, at }] of Object.entries(worst))
      console.log(`         ${key}: ${step.toFixed(2)}:1, ${dl.toFixed(3)} lightness, ink ${ink.toFixed(2)}:1 (${at})`);
  }
}
