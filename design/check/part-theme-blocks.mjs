// design/check/part-theme-blocks.mjs — Part G of design/check.mjs: [data-bp-theme] identity blocks and tone-pair nesting.
// design/check.mjs runs every design/check/part-*.mjs in order; this module runs
// its Part when imported.

import { ARTIFACTS } from "../emit.mjs";
import { barkuiSkins } from "../emit/barkui.mjs";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { fail, failed, FAULT } from "./state.mjs";
import { here } from "./part-colour-ledger.mjs";

// ── Part G: theme-identity attribute blocks + tone-pair nesting (D23–D26) ─────
// The Wave-4 CSS attribute axis: every attribute surface carries an explicit
// [data-bp-theme=<name>] block layered over its bare/evergreen fallback, theme
// identity is ORTHOGONAL to light/dark mode, and NO positional-passthrough var
// (the ones Parts B/D count) ever leaks into a theme scope (D25). The tone-pair
// nesting proof (D26): a theme re-declares its FULL var set at BOTH mode scopes,
// so a dark block nested in a light page re-resolves the opposite tone instead of
// inheriting the light page's active tone.
console.log("\ndesign/check.mjs — Part G: [data-bp-theme] identity blocks + tone-pair nesting");
const failedBeforeG = failed;

// Every attribute surface must carry an evergreen theme block (identity reached
// it). ENROLMENT IS DERIVED, NEVER LISTED. This was a five-entry literal list of
// path suffixes while TEN artifacts emitted [data-bp-theme] blocks, so five live
// surfaces (/papers reader, /sheets reader, status page, and both search-starter
// template globals) were outside the gate — a reader surface rebuilt with its
// theme blocks dropped, and the tree re-emitted so Part A was in sync, left Part G
// printing its PASS line over a surface with zero theme identity (proven 2026-09-16).
//
// The roster comes from builders that call themeBlocks() for an embedded
// region, or skinRule() for a sheet like BarkUI's. Match the enclosing function
// at each call site to `a.build.name`. A builder that drops its last such call
// drops out of the roster and is caught by the floor below.
// The emitter's code lives in the design/emit/*.mjs modules emit.mjs imports;
// they are read in its import order (the order the code had in one file), then
// emit.mjs itself.
const emitEntry = readFileSync(join(here, "emit.mjs"), "utf8");
const emitModules = [...new Set([...emitEntry.matchAll(/from "\.\/(emit\/[a-z0-9-]+\.mjs)"/g)].map((m) => m[1]))];
const emitSource = [...emitModules.map((m) => readFileSync(join(here, m), "utf8")), emitEntry].join("\n");
const THEMED_BUILDERS = new Set();
const SKIN_BUILDERS = new Set();
{
  let fn = null;
  for (const line of emitSource.split("\n")) {
    const m = line.match(/^\s*(?:export\s+)?function\s+([A-Za-z0-9_$]+)\s*\(/);
    if (m) fn = m[1];
    if (!fn) continue;
    if (fn !== "themeBlocks" && /\bthemeBlocks\s*\(/.test(line)) THEMED_BUILDERS.add(fn);
    if (fn !== "skinRule" && /\bskinRule\s*\(/.test(line)) SKIN_BUILDERS.add(fn);
  }
}
const CSS_HTML_ARTIFACTS = ARTIFACTS.filter(
  ({ kind }) => kind === "css" || kind === "html" || kind === "stylesheet",
);
const ATTR_SURFACES = CSS_HTML_ARTIFACTS.filter(
  ({ build }) => THEMED_BUILDERS.has(build.name) || SKIN_BUILDERS.has(build.name),
);
// Shrink-only floor. The derived roster answers "who is enrolled TODAY"; it cannot
// answer "did a surface silently stop being themed", because a builder that drops
// themeBlocks() drops out of its own roster. This number is the recorded count and
// may only be RAISED, in the same diff that adds the surface.
const ATTR_SURFACE_FLOOR = 11;
if (ATTR_SURFACES.length < ATTR_SURFACE_FLOOR)
  fail(
    `  Part G FAIL: only ${ATTR_SURFACES.length} artifacts call themeBlocks() or skinRule(), floor is ${ATTR_SURFACE_FLOOR} — ` +
    `a surface stopped emitting theme or skin blocks and left the roster. ` +
    `Enrolled: ${ATTR_SURFACES.map((a) => a.name).join(", ") || "∅"}`,
  );
for (const a of ATTR_SURFACES) {
  const text = a.build();
  const selectors = SKIN_BUILDERS.has(a.build.name)
    ? barkuiSkins().flatMap(({ name, barkuiOnly }) => [
        `[data-skin="${name}"]`,
        ...(barkuiOnly ? [] : [`[data-bp-theme="${name}"]`]),
      ])
    : ['[data-bp-theme="evergreen"]'];
  for (const selector of selectors) {
    if (!text.includes(selector))
      fail(`  Part G FAIL: ${a.name} (${a.path}) has no ${selector} block — theme identity did not reach this surface`);
  }
}
// Compare the roster to the output to catch builders that write a theme or skin
// block themselves or reach a helper through an alias.
{
  const byOutput = CSS_HTML_ARTIFACTS.filter(
    (a) => /\[data-(?:bp-theme|skin)=/.test(a.build()),
  );
  const enrolled = new Set(ATTR_SURFACES.map((a) => a.name));
  const orphans = byOutput.filter((a) => !enrolled.has(a.name));
  if (orphans.length)
    fail(
      `  Part G FAIL: ${orphans.length} artifact(s) emit a theme or skin block but are missing from the emitter-derived roster ` +
      `(the enrolment scan under-counts): ${orphans.map((a) => `${a.name} (${a.path})`).join(", ")}`,
    );
  if (failed === failedBeforeG)
    console.log(`  ok   theme-identity roster derived from themeBlocks() and skinRule(): ${ATTR_SURFACES.length} surface(s) (floor ${ATTR_SURFACE_FLOOR}), output-derived roster agrees (${byOutput.length})`);
}

// D25: no positional-passthrough var/class may appear inside a [data-bp-theme]
// scope on ANY CSS surface (Parts B/D accumulate [light,dark] pairs positionally
// — a third occurrence reds them). Scan each theme block body.
const D25_BANNED = /--life-[\w-]+|--provider-[\w-]+|--cc-[\w-]+|\.bp-lg--|\.bp-inst--/;
let d25Clean = true;
for (const a of ARTIFACTS) {
  if (a.kind !== "css") continue;
  for (const m of a.build().matchAll(/\[data-bp-theme="[\w-]+"\][^{]*\{([^}]*)\}/g)) {
    if (D25_BANNED.test(m[1])) {
      fail(`  Part G FAIL: ${a.name} re-declares a positional-passthrough var/class (--life-*/--provider-*/--cc-*/.bp-lg--/.bp-inst--) inside a [data-bp-theme] block (D25)`);
      d25Clean = false;
    }
  }
}
if (FAULT.has("G")) fail("  Part G FAIL: injected fault (--selftest)");
if (d25Clean && failed === failedBeforeG)
  console.log("  ok   no --life-*/--provider-*/--cc-*/.bp-lg--/.bp-inst-- leaked into any [data-bp-theme] scope");

// Tone-pair nesting (D26), proven on cloud: the theme's light scope and its dark
// scope declare the SAME var set — the active/opposite pair is complete at every
// mode scope, so a nested dark island fully re-resolves.
{
  const t = ARTIFACTS.find((a) => a.path.endsWith("static/app.css")).build();
  const lm = t.match(/html\[data-bp-theme="evergreen"\] \{([^}]*)\}/);
  const dm = t.match(/html\[data-bp-theme="evergreen"\]\[data-theme="dark"\] \{([^}]*)\}/);
  if (!lm || !dm) {
    fail("  Part G FAIL: cloud evergreen light+dark theme scopes not both present — cannot prove tone-pair nesting");
  } else {
    const names = (body) => [...body.matchAll(/(--[\w-]+):/g)].map((x) => x[1]).sort();
    const ln = names(lm[1]), dn = names(dm[1]);
    if (ln.length === 0)
      fail("  Part G FAIL: cloud evergreen light theme scope declares zero vars");
    else if (ln.join(",") !== dn.join(","))
      fail(
        `  Part G FAIL: cloud tone-pair INCOMPLETE — light-scope vars ≠ dark-scope vars ` +
        `(a nested dark block would inherit the light page's active tone). ` +
        `light-only: ${ln.filter((x) => !dn.includes(x)).join(",") || "∅"}; ` +
        `dark-only: ${dn.filter((x) => !ln.includes(x)).join(",") || "∅"}`,
      );
    else
      console.log(`  ok   tone-pair: cloud re-declares all ${ln.length} theme vars at BOTH the light and dark mode scope (nested dark-in-light resolves the opposite pair)`);
  }
}

if (failed === failedBeforeG)
  console.log("  ok   Part G PASS — every attribute surface carries a [data-bp-theme] block; identity ⟂ mode; no passthrough leak.");
