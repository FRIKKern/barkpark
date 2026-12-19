// design/theme-emit.test.mjs — the N-theme emission + mirror-scoping proofs for
// the Wave-4 [data-bp-theme] attribute axis (theme-system charter D23–D27).
// Zero-dep (node:test + node:assert). Run: node design/theme-emit.test.mjs
//
// design/themes/ ships evergreen ONLY (check.mjs Part F characterizes exactly it).
// The N-theme path is proven HERE with a FIXTURE theme that lives outside
// design/themes/ (design/fixtures/theme-fixture.json) and is never rendered into a
// real artifact — so a second theme can be exercised end-to-end without a shipped
// second skin (D24).

import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";
import { ARTIFACTS, themePalette, loadThemes, TEMPLATE_TOKENS_MARKER_BEGIN } from "./emit.mjs";
import { BARKUI_DEFAULT_SKIN, barkuiSkins } from "./emit/barkui.mjs";
import { DEFAULT_THEME } from "./emit/source.mjs";
import { computeMirror } from "./paper-editor-mirror.mjs";
import { softSides } from "./emit/barkui-surfaces.mjs";
import { PRESSED_CHROMA_MARGIN, pressedSoftChromaFloor, stepsFor } from "./emit/barkui-states.mjs";
import { contrast, maxChroma, oklchToSrgb, paint, paintedContrast, paintedOklch, parseColor, toHslTriplet } from "./derive.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const read = (p) => JSON.parse(readFileSync(join(here, p), "utf8"));

const evergreen = read("themes/evergreen.json");
const fixture = read("fixtures/theme-fixture.json");
const EVER = [{ name: "evergreen", spec: evergreen }];
const THEMES = [
  { name: "evergreen", spec: evergreen },
  { name: "fixture", spec: fixture },
];

const build = (suffix, themes) =>
  ARTIFACTS.find((a) => a.path.endsWith(suffix)).build(themes);

// The five DOM-attribute surfaces (cloud/Studio/web/login/paper) render explicit
// html[data-bp-theme=X] blocks; the value we probe per surface.
const ATTR = [
  ["static/app.css", "cloud"],
  ["layouts/root.html.heex", "Studio"],
  ["web/app/globals.css", "web"],
  ["controllers/session_html.ex", "login"],
  ["01-components-generated-theme.css", "paper-surface"],
];

test("N-theme: every attribute surface renders a DISTINCT block per injected theme", () => {
  for (const [suffix, name] of ATTR) {
    const out = build(suffix, THEMES);
    assert.match(out, /\[data-bp-theme="evergreen"\]/, `${name}: no evergreen block`);
    assert.match(out, /\[data-bp-theme="fixture"\]/, `${name}: no fixture block — N-theme emission did not generalize`);
  }
});

test("N-theme: the fixture's derived brand differs from evergreen's (values actually vary)", () => {
  // cloud declares --primary in both theme scopes; the fixture accent (265°
  // indigo) must not collapse onto evergreen's (163° evergreen).
  const cloud = build("static/app.css", THEMES);
  const ever = cloud.match(/html\[data-bp-theme="evergreen"\] \{[^}]*?--primary: (hsl\([^)]*\));/);
  const fix = cloud.match(/html\[data-bp-theme="fixture"\] \{[^}]*?--primary: (hsl\([^)]*\));/);
  assert.ok(ever && fix, "could not read --primary from both theme scopes");
  assert.notEqual(fix[1], ever[1], "fixture --primary equals evergreen — the theme did not change the palette");
  // and the fixture brand is its authored indigo accent.
  assert.equal(fix[1], "hsl(265 60% 45%)");
});

test("evergreen theme palette equals base tokens byte-for-byte (fallback === theme block)", () => {
  // themePalette(evergreen) must reproduce the shipped bytes — Part F's guarantee,
  // re-checked at the emit seam so the evergreen block can never silently retint.
  const p = themePalette(evergreen);
  assert.equal(p.color.primary.light, "151.96 71.81% 29.22%");
  assert.equal(p.color.primary.dark, "152.92 60% 52.94%");
  assert.equal(p.color.paper.surface.ink.light, "#15211d");
});

test("D25: no positional-passthrough var leaks into any per-theme block", () => {
  const banned = /--life-[\w-]+|--provider-[\w-]+|\.bp-lg--|\.bp-inst--/;
  for (const [suffix, name] of ATTR) {
    const out = build(suffix, THEMES);
    for (const m of out.matchAll(/\[data-bp-theme="[\w-]+"\][^{]*\{([^}]*)\}/g))
      assert.doesNotMatch(m[1], banned, `${name}: a passthrough var/class leaked into a theme block`);
  }
});

test("mirror: a [data-bp-theme] paper-surface scope is de-scoped, NOT skipped or collapsed (D27)", () => {
  // A synthetic paper-surface.css: base light/dark + a fixture theme's light/dark.
  const surface = [
    ".bp-paper-surface, .bp-paper-body {",
    "  --paper-bg: #ffffff;",
    "  --paper-ink: #111111;",
    "}",
    'html[data-theme="dark"] .bp-paper-surface, html[data-theme="dark"] .bp-paper-body {',
    "  --paper-bg: #000000;",
    "  --paper-ink: #eeeeee;",
    "}",
    'html[data-bp-theme="fixture"] .bp-paper-surface, html[data-bp-theme="fixture"] .bp-paper-body {',
    "  --paper-bg: #123456;",
    "}",
    'html[data-bp-theme="fixture"][data-theme="dark"] .bp-paper-surface, html[data-bp-theme="fixture"][data-theme="dark"] .bp-paper-body {',
    "  --paper-bg: #654321;",
    "}",
  ].join("\n");
  const bundle =
    "/* BEGIN GENERATED: paper-surface (x) */\nOLD\n/* END GENERATED: paper-surface */\n";
  const { generated } = computeMirror(surface, bundle);

  // The fixture scope is EMITTED as its own theme-identity scope (not skipped).
  assert.match(generated, /:root\[data-bp-theme="fixture"\], :host\(\[data-bp-theme="fixture"\]\) \{/);
  assert.match(generated, /:root\[data-bp-theme="fixture"\]\[data-theme="dark"\], :host\(\[data-bp-theme="fixture"\]\[data-theme="dark"\]\) \{/);

  // The fixture LIGHT value lives in the fixture scope …
  const fixLight = generated.match(/:root\[data-bp-theme="fixture"\], :host\(\[data-bp-theme="fixture"\]\) \{([\s\S]*?)\}/);
  assert.match(fixLight[1], /--paper-bg: #123456;/);
  // … and its DARK value in the fixture dark scope.
  const fixDark = generated.match(/:root\[data-bp-theme="fixture"\]\[data-theme="dark"\][^{]*\{([\s\S]*?)\}/);
  assert.match(fixDark[1], /--paper-bg: #654321;/);

  // NOT collapsed: the BASE :root scope keeps the base white, unpolluted by the
  // fixture theme's value (the last-write-wins bug D27 guards against).
  const base = generated.match(/^:root, :host \{([\s\S]*?)\}/m);
  assert.match(base[1], /--paper-bg: #ffffff;/);
  assert.doesNotMatch(base[1], /#123456/);
});

// ── the GENERATED (non-CSS) surfaces: Go x4 + Elixir TokensGen (ts-w5b) ──────
// The four Go builders + elixirTokensGen carry one keyed entry per committed
// theme. The evergreen entry REFERENCES the Gen* vars (Go) / equals the base
// hex (Elixir) so N=1 stays byte-identical; theme N+1 stamps a derived literal
// entry. Each map's evergreen segment must survive byte-for-byte when a second
// (fixture) theme is injected — the loop is additive, never a rewrite.
const GEN = [
  // [suffix, evergreen-entry anchor (present at N=1 AND unchanged at N=2)]
  ["taskboard/tokens_gen.go", '"evergreen": {Lifecycle: GenLifecycle, BrailleFrames: GenBrailleFrames, BrailleStill: GenBrailleStill},'],
  ["pdrender/tokens_gen.go", "ToneNeutral:         GenToneNeutral,"],
  ["semrole/tokens_gen.go", '"evergreen": {StatusTone: GenStatusTone, LifecycleHue: GenLifecycleHue, ANSI16: GenANSI16},'],
  ["semrole/chrome_gen.go", '"evergreen": {Chrome: GenChrome},'],
];

test("Go builders: N=1 references Gen* vars and emits no second theme", () => {
  for (const [suffix, anchor] of GEN) {
    const n1 = build(suffix, EVER);
    assert.ok(n1.includes(anchor), `${suffix}: evergreen Gen* reference missing at N=1`);
    assert.ok(!n1.includes('"fixture"'), `${suffix}: N=1 leaked a fixture entry`);
  }
});

test("Go builders: N=2 keeps the evergreen Gen* entry byte-identical AND adds a fixture literal entry", () => {
  for (const [suffix, anchor] of GEN) {
    const n2 = build(suffix, THEMES);
    assert.ok(n2.includes(anchor), `${suffix}: evergreen entry drifted when a second theme was injected`);
    assert.ok(n2.includes('"fixture": {'), `${suffix}: fixture entry missing — the loop did not generalize`);
  }
});

test("pdrender: the whole evergreen genPalette entry is byte-identical N=1 vs N=2", () => {
  // Non-anchor proof: extract the evergreen map block (up to its closing `\t},`)
  // and demand it is unchanged — no reorder, no retint, no Gen*→literal swap.
  const block = (s) => s.match(/\t"evergreen": \{[\s\S]*?\n\t\},/)[0];
  assert.equal(block(build("pdrender/tokens_gen.go", THEMES)), block(build("pdrender/tokens_gen.go", EVER)));
});

test("Go builders: the fixture entry carries DERIVED literals, not Gen* references", () => {
  // pdrender's fixture ChromeAccent must be the indigo-derived hex, proving the
  // non-evergreen entry stamps themePalette values (not a copy of the Gen* var).
  const n2 = build("pdrender/tokens_gen.go", THEMES);
  const fx = n2.match(/\t"fixture": \{[\s\S]*?\n\t\},/)[0];
  assert.match(fx, /ChromeAccent:\s+lipgloss\.AdaptiveColor\{Light: "#[0-9a-f]{6}", Dark: "#[0-9a-f]{6}"\}/);
  assert.doesNotMatch(fx, /GenChromeAccent/);
});

test("semrole: Themes() enumerates the committed theme dir and grows by one per theme", () => {
  assert.ok(build("semrole/tokens_gen.go", EVER).includes('func Themes() []string { return []string{"evergreen"} }'));
  assert.ok(build("semrole/tokens_gen.go", THEMES).includes('func Themes() []string { return []string{"evergreen", "fixture"} }'));
});

test("Elixir TokensGen: @themes + every colour map gains the fixture; N=1 is evergreen-only", () => {
  const n1 = build("render/tokens_gen.ex", EVER);
  assert.ok(n1.includes("@themes [:evergreen]"), "N=1 @themes is not evergreen-only");
  assert.ok(!n1.includes(":fixture") && !n1.includes("fixture:"), "N=1 leaked a fixture entry");

  const n2 = build("render/tokens_gen.ex", THEMES);
  assert.ok(n2.includes("@themes [:evergreen, :fixture]"), "@themes did not gain :fixture");
  // status, reading_accent, email and callout are ALL block maps now, one theme
  // per line. status/reading_accent used to be one-liners; they were reshaped
  // once five themes pushed them past `mix format`'s 98 columns, which is what
  // made the emitter stop being a format fixed point and reddened the drift gate.
  assert.match(n2, /@status %\{\n {4}evergreen: %\{[^}]*\},\n {4}fixture: %\{/);
  assert.match(n2, /@reading_accent %\{\n {4}evergreen: "[^"]*",\n {4}fixture: "[^"]*"\n {2}\}/);
  assert.ok(n2.includes("    fixture: %{"), "email/callout block maps missing the fixture entry");
});

test("Elixir TokensGen: the evergreen @status entry is byte-identical N=1 vs N=2", () => {
  // The ENTRY, deliberately not its separator: at N=1 evergreen is last and
  // carries no comma, at N=2 it does. The property under test is that adding a
  // theme does not RETINT evergreen, not how the list is punctuated. `%{ok:` is
  // unique to the status map — email/callout open with a newline after `%{`.
  const status = (s) => s.match(/^ {4}evergreen: %\{ok:[^\n]*?\}/m)[0];
  assert.equal(status(build("render/tokens_gen.ex", THEMES)), status(build("render/tokens_gen.ex", EVER)));
});

test("mirror: a token scope mixing theme identity across comma-parts is a hard error", () => {
  const surface = [
    'html[data-bp-theme="a"] .bp-paper-surface, html[data-bp-theme="b"] .bp-paper-body {',
    "  --paper-bg: #123456;",
    "}",
  ].join("\n");
  const bundle = "/* BEGIN GENERATED: paper-surface (x) */\nOLD\n/* END GENERATED: paper-surface */\n";
  assert.throws(() => computeMirror(surface, bundle), /mixes theme\/mode/);
});

// ── starter templates: the registry is a PREDICATE, not a list ───────────────
// (stw-backlog-theme-matrix). The two search-starter editions used to carry a
// hand-kept COPY of webBlock()'s output. A copy cannot grow, and it did not: a
// fifth shipped skin (`iris`) was absent from both, and 77 of 151 (selector, var)
// pairs had drifted. The region is now an emit.mjs artifact built by webBlock()
// itself, and the three tests below hold that true by RULE — none of them names a
// theme, a count, or a template path, so a sixth theme or a third template edition
// is caught the same way the fifth and the second were not.
const TEMPLATES_DIR = join(here, "..", "templates");

// Every template file that declares a theme-identity block. Discovered by
// WALKING the tree, never enumerated: a new template edition that pastes a
// palette is a subject of this test the moment it lands.
function templateThemeFiles() {
  const out = [];
  const walk = (dir) => {
    for (const e of readdirSync(dir, { withFileTypes: true })) {
      if (e.name === "node_modules" || e.name === "dist" || e.name === ".next") continue;
      const p = join(dir, e.name);
      if (e.isDirectory()) { walk(p); continue; }
      if (!/\.(css|scss)$/.test(e.name)) continue;
      const text = readFileSync(p, "utf8");
      if (text.includes('[data-bp-theme="')) out.push([p, text]);
    }
  };
  walk(TEMPLATES_DIR);
  return out;
}

test("templates: every theme-identity stylesheet under templates/ is a REGISTERED emit.mjs artifact", () => {
  const found = templateThemeFiles();
  // The control. An empty scan would make every assertion below vacuously true,
  // and a silent zero is exactly how the iris hole survived: nothing looked.
  assert.ok(found.length > 0,
    "scanned templates/ and found NO stylesheet declaring [data-bp-theme=…]. " +
    "Either the walk is broken or the templates lost their theme blocks; both are failures, not a pass.");

  const registered = new Set(ARTIFACTS.map((a) => join(here, "..", a.path)));
  const orphans = found.map(([p]) => p).filter((p) => !registered.has(p));
  assert.deepEqual(orphans, [],
    "these template stylesheets carry a [data-bp-theme=…] palette that NO design/emit.mjs " +
    "ARTIFACTS entry owns, so `node design/emit.mjs --write` cannot reach them and a new " +
    "theme will never arrive there:\n  " + orphans.join("\n  "));
});

test("templates: every SHIPPED theme has an on-disk identity block in every template stylesheet", () => {
  const themes = loadThemes();
  assert.ok(themes.length > 0, "loadThemes() returned nothing — the check below would be vacuous.");
  const found = templateThemeFiles();
  assert.ok(found.length > 0, "no template stylesheet found — see the control above.");

  for (const [p, text] of found) {
    for (const { name } of themes) {
      assert.ok(text.includes(`[data-bp-theme="${name}"] {`),
        `${p} has no [data-bp-theme="${name}"] block. design/themes/ ships it, so a visitor ` +
        `selecting it silently renders the fallback. Run: node design/emit.mjs --write`);
    }
  }
  // NEGATIVE control: a name design/themes/ does NOT ship must be absent, or the
  // assertion above would pass on a file that simply contains every string.
  const ghost = "__no_such_theme__";
  assert.ok(!themes.some((t) => t.name === ghost), "fixture name collided with a real theme");
  for (const [p, text] of found) {
    assert.ok(!text.includes(`[data-bp-theme="${ghost}"] {`), `${p} matched a theme that does not exist`);
  }
});

// ── the BarkUI sheet: today's skins under UI SDK's variable names ────────────
// api/priv/barkui/tokens.css is one more whole generated file. It must carry
// every BarkUI skin x {light, dark} under BarkUI's names, and each value must be
// the same string the Studio region writes for the slot it comes from, so the two
// can never drift. BarkUI's skins (barkuiSkins) are any skins of its own in
// design/barkui-skins/ (none today), then Barkpark's themes, neutral moved first
// as BarkUI's default. A skin of BarkUI's own has no Studio region on disk, so
// these tests build Studio's region for it here, from the same palette, and
// compare against that. The names and their Studio sources are written out here,
// not read from the module, so a rename on either side reds this test.
const BARKUI_PATH = "api/priv/barkui/tokens.css";

test("BarkUI sheet: committed CSS matches the design emitter", () => {
  const committed = readFileSync(join(here, "..", BARKUI_PATH), "utf8").split("\n");
  const emitted = ARTIFACTS.find((a) => a.path === BARKUI_PATH).build().split("\n");
  const regenerate = "run node design/emit.mjs --write";

  for (const [index, line] of emitted.entries()) {
    assert.equal(committed[index], line, `${BARKUI_PATH}:${index + 1} differs from the emitter; ${regenerate}`);
  }
  assert.equal(committed.length, emitted.length, `${BARKUI_PATH} has extra lines; ${regenerate}`);
});

const BARKUI_SOURCES = {
  "--ui-background": "--bg",
  "--ui-foreground": "--text",
  "--ui-border": "--border",
  "--ui-primary-foreground": "--bg",
  "--ui-destructive": "--danger",
  "--bark-selected": "--bg-accent",
  ...Object.fromEntries(
    [["success", "ok"], ["warning", "warn"], ["danger", "danger"], ["info", "info"]].flatMap(([tone, role]) => [
      [`--bark-${tone}`, `--${role}`],
      [`--bark-${tone}-foreground`, `--${role}-fg`],
    ]),
  ),
};
// A tone's text starts from Studio's and gives way where a soft fill's hover and
// pressed need it (the states test); the tone text test holds it to its tone.
const TONE_TEXT_SOURCES = { success: "--ok-text", warning: "--warn-text", danger: "--danger-text", info: "--info-text" };

// Names whose light arm is Studio's and whose dark arm is not: in dark, muted
// sits above the page (a fill on a dark ground sits on its lighter side), and
// muted-foreground is walked on it.
const BARKUI_LIGHT_SOURCES = { "--ui-muted": "--muted-surface", "--ui-muted-foreground": "--muted-text" };

// The skin's one colour, its primary slot (the skin file's own colour; neutral's
// is its ink), draws the main action and the focus halo: --ui-primary is the
// slot's channels, --ui-ring the same at the halo alpha written here, one for
// both modes. The focus edge (--ui-ring-border) starts from it too; the focus
// test below holds where it may be walked.
const BARKUI_PRIMARY_SOURCES = { "--ui-primary": [], "--ui-ring": ["0.15"] };

// The surface and depth axes (the BarkUI base's names). A skin rule declares
// every surface's roles as --bark-<surface>-<role> and its depth grounds as
// --bark-<surface>-depth-<k>; the axis rules point the names parts read
// (--ui-<role>, --bark-selected, --bark-depth-<k>) at one surface.
const SURFACES = ["base", "raised", "sunken", "inverse"];
const TONES = ["success", "warning", "danger", "info"];
const ROLES = ["background", "foreground", "muted", "muted-foreground", "border", "input",
  "primary", "primary-foreground", "ring", "ring-border", "primary-ring", "selected", "highlight",
  ...TONES.flatMap((t) => [t, `${t}-foreground`, `${t}-text`, `${t}-soft`]), "destructive",
  ...["primary", "muted", ...TONES.map((t) => `${t}-soft`)].flatMap((f) => [`${f}-hover`, `${f}-pressed`])];
const DEPTHS = [["-2", "m2"], ["-1", "m1"], ["1", "1"], ["2", "2"], ["3", "3"]];
const BARK_ROLES = new Set(["selected", "highlight", "primary-ring", ...TONES.flatMap((t) => [t, `${t}-foreground`, `${t}-text`, `${t}-soft`, `${t}-soft-hover`, `${t}-soft-pressed`])]);
const pointed = (role) => (BARK_ROLES.has(role) ? `--bark-${role}` : `--ui-${role}`);
// Where a table name lives in the skin rule: a pointed name as --bark-base-<role>.
const skinVar = (name) => { const r = ROLES.find((x) => pointed(x) === name); return r ? `--bark-base-${r}` : name; };
const SKIN_NAMES = [
  ...SURFACES.flatMap((s) => [...ROLES.map((r) => `--bark-${s}-${r}`), ...DEPTHS.map(([, k]) => `--bark-${s}-depth-${k}`)]),
  ...Object.keys({ ...BARKUI_SOURCES, ...BARKUI_LIGHT_SOURCES, ...BARKUI_PRIMARY_SOURCES }).filter((n) => skinVar(n) === n),
  "--bark-raised-edge", "--bark-sunken-rim",
];

// Every `selectors { body }` rule in a stylesheet, comments stripped, as
// { selectors: [...], vars: { property: value } }. Custom properties and
// `color-scheme` both land in `vars`.
function cssRules(text) {
  const bare = text.replace(/\/\*[\s\S]*?\*\//g, "");
  return [...bare.matchAll(/([^{}]+)\{([^}]*)\}/g)].map(([, sel, body]) => ({
    selectors: sel.split(",").map((s) => s.trim()).filter(Boolean),
    vars: Object.fromEntries([...body.matchAll(/(--[\w-]+|color-scheme):\s*([^;]+);/g)].map((m) => [m[1], m[2].trim()])),
  }));
}
const ruleFor = (rules, selector) => rules.find((r) => r.selectors.includes(selector));
const rulesFor = (rules, selector) => rules.filter((r) => r.selectors.includes(selector));

// Studio writes some roles as var() of another var in the same block
// (`--ok: hsl(var(--ok-hsl))`); resolve those to the plain string they stand for.
function resolveStudio(vars, name) {
  const v = vars[name];
  assert.ok(v !== undefined, `Studio block has no ${name}`);
  return v.replace(/var\((--[\w-]+)\)/g, (_, inner) => resolveStudio(vars, inner));
}

// One sheet value is `light-dark(<light>, <dark>)`. The arms are hsl() strings,
// which carry no comma, so the split is exact.
function arms(value) {
  const m = /^light-dark\(([^,]+), ([^,]+)\)$/.exec(value);
  assert.ok(m, `not a light-dark() pair: ${value}`);
  return { light: m[1], dark: m[2] };
}

test("BarkUI sheet: every skin carries exactly the table's names, each a light-dark() of Studio's light and dark strings", () => {
  const sheet = ARTIFACTS.find((a) => a.path === BARKUI_PATH);
  assert.ok(sheet, `${BARKUI_PATH} is not a registered design/emit.mjs artifact`);
  const themes = barkuiSkins();
  assert.ok(themes.length > 1, "barkuiSkins() returned too few skins for this check to mean anything");

  const rules = cssRules(sheet.build(themes));
  const studio = cssRules(build("layouts/root.html.heex", themes));
  let compared = 0;
  for (const { name, spec } of themes) {
    const found = rulesFor(rules, `[data-skin="${name}"]`);
    assert.equal(found.length, 1, `${name}: expected one skin rule, found ${found.length}`);
    const [rule] = found;
    assert.deepEqual(Object.keys(rule.vars).sort(), [...SKIN_NAMES].sort(),
      `${name}: the rule declares names outside the table and the surface axis, or lacks some`);
    const studioLight = ruleFor(studio, `html[data-bp-theme="${name}"]`);
    const studioDark = ruleFor(studio, `html[data-bp-theme="${name}"][data-theme="dark"]`);
    assert.ok(studioLight && studioDark, `${name}: Studio lacks a light or dark block to compare against`);
    for (const [barkui, source] of Object.entries(BARKUI_SOURCES)) {
      const { light, dark } = arms(rule.vars[skinVar(barkui)]);
      assert.equal(light, resolveStudio(studioLight.vars, source), `${name}/light: ${barkui} differs from Studio's ${source}`);
      assert.equal(dark, resolveStudio(studioDark.vars, source), `${name}/dark: ${barkui} differs from Studio's ${source}`);
      compared += 2;
    }
    for (const [barkui, source] of Object.entries(BARKUI_LIGHT_SOURCES)) {
      assert.equal(arms(rule.vars[skinVar(barkui)]).light, resolveStudio(studioLight.vars, source), `${name}/light: ${barkui} differs from Studio's ${source}`);
      compared += 1;
    }
    const primary = themePalette(spec).color.primary;
    for (const [barkui, [a]] of Object.entries(BARKUI_PRIMARY_SOURCES)) {
      const pair = arms(rule.vars[skinVar(barkui)]);
      for (const mode of ["light", "dark"]) {
        const want = a === undefined ? `hsl(${primary[mode]})` : `hsl(${primary[mode]} / ${a})`;
        assert.equal(pair[mode], want, `${name}/${mode}: ${barkui} is not the skin's primary${a ? ` at ${a}` : ""}`);
        compared += 1;
      }
    }
  }
  assert.equal(compared, themes.length * (2 * Object.keys({ ...BARKUI_SOURCES, ...BARKUI_PRIMARY_SOURCES }).length + Object.keys(BARKUI_LIGHT_SOURCES).length));
});

// `hsl(H S% L%)` or `hsl(H S% L% / a)` -> painted sRGB 0..1 and alpha.
function hslRgba(value) {
  const m = /^hsl\(([\d.]+ [\d.]+% [\d.]+%)(?: \/ ([\d.]+))?\)$/.exec(value);
  assert.ok(m, `not an hsl() value: ${value}`);
  return { rgb: paint(m[1]), a: m[2] === undefined ? 1 : Number(m[2]) };
}
// Composite a painted translucent colour over a painted opaque ground.
function composite({ rgb, a }, ground) {
  return rgb.map((c, i) => c * a + ground[i] * (1 - a));
}

// The focus ring (css/base.css) is drawn offset: a 2px gap in the ground, a 2px
// edge in --ui-ring-border, then the --ui-ring halo outside. Focus is the skin's
// primary: on every surface the edge is the mode's primary, or the primary
// walked in lightness with its hue held (within 1 degree; a grey stays grey) where
// it must be. The edge sits between the
// gap (the ground) and the halo (the primary at its alpha over the ground), so on every
// surface, and on each of its depth grounds, it must stand 3:1 off the ground
// and 3:1 off the halo, the WCAG floor for a control's boundary. The halo is
// held visible and pale (1.1 to 1.7:1 off the ground; UI SDK's own: 1.30:1
// light, 1.64:1 dark). The edge never touches the control: the gap lies
// between, so on a primary control (a primary button, a checked box) the gap is
// the primary fill's own ground pair, printed as "gap vs primary fill". Readings are
// printed per skin, scheme and surface on the 8-bit colours a screen paints.
test("BarkUI sheet: the focus ring is the skin's primary, its edge 3:1 off every ground and its halo, on every surface and depth", (t) => {
  const misses = [], rows = [];
  const lo = (xs) => Math.min(...xs).toFixed(2), hi = (xs) => Math.max(...xs).toFixed(2);
  eachSurface((at, mode, s, get) => {
    // The mode's primary: inverse is the other mode's base, so its own primary.
    // Painted to 8 bits, as a screen shows it; a colour under 0.02 OKLCH chroma is a grey, its hue noise.
    const primary = get("primary"), ringBorder = get("ring-border"), ring = hslRgba(get("ring"));
    const p = paintedOklch(primary), e = paintedOklch(ringBorder), turn = Math.abs(e.h - p.h) % 360;
    const keeps = p.C < 0.02 ? e.C < 0.02 : Math.min(turn, 360 - turn) <= 1;
    if (get("ring-border") !== get("primary") && !keeps) misses.push(`${at}: --ui-ring-border is ${get("ring-border")}, neither the primary ${get("primary")} nor it walked with its hue held`);
    if (get("ring-border") !== get("primary") && Math.abs(e.C - p.C) > 0.03) misses.push(`${at}: the walked focus edge's chroma ${e.C.toFixed(3)} is more than 0.03 off the primary's ${p.C.toFixed(3)}`);
    const grounds = [["ground", get("background")], ...DEPTHS.map(([n, k]) => [`depth ${n}`, get(`depth-${k}`)])];
    const edge = [], halo = [], apart = [];
    for (const [where, g] of grounds) {
      const haloRgb = composite(ring, paint(g));
      const e = paintedContrast(ringBorder, g), h = paintedContrast(haloRgb, g);
      const eh = paintedContrast(ringBorder, haloRgb);
      edge.push(e); halo.push(h); apart.push(eh);
      if (e < 3) misses.push(`${at} on ${where}: edge ${e.toFixed(2)}:1 off the ground, under 3`);
      if (eh < 3) misses.push(`${at} on ${where}: edge ${eh.toFixed(2)}:1 off the halo, under 3`);
      if (!(h > 1.1 && h < 1.7)) misses.push(`${at} on ${where}: halo ${h.toFixed(2)}:1 off the ground, outside 1.1..1.7`);
    }
    const gap = paintedContrast(primary, get("background"));
    if (gap < 3) misses.push(`${at}: the gap is ${gap.toFixed(2)}:1 off the primary fill, under 3`);
    rows.push(`${at}: edge vs ground ${lo(edge)} to ${hi(edge)}, edge vs halo ${lo(apart)} to ${hi(apart)}, halo ${lo(halo)} to ${hi(halo)}, gap vs primary fill ${gap.toFixed(2)}, edge vs primary fill ${paintedContrast(ringBorder, primary).toFixed(2)}`);
  });
  for (const r of rows) t.diagnostic(r);
  assert.deepEqual(misses, []);
});

test("BarkUI sheet: the surface and depth rules point the names parts read at one surface", () => {
  const sheet = ARTIFACTS.find((a) => a.path === BARKUI_PATH);
  assert.ok(sheet, `${BARKUI_PATH} is not a registered design/emit.mjs artifact`);
  const rules = cssRules(sheet.build(barkuiSkins()));
  const index = (selector) => rules.findIndex((r) => r.selectors.includes(selector));
  // Base is the default, and a skin element starts its subtree on base, as in the BarkUI base.
  const base = rules[index('[data-surface="base"]')];
  assert.ok(base, 'no [data-surface="base"] rule');
  for (const s of [":root", "[data-skin]", "[data-bp-theme]"]) assert.ok(base.selectors.includes(s), `the base rule lacks ${s}`);
  let last = -1;
  for (const surface of SURFACES) {
    const at = index(`[data-surface="${surface}"]`);
    assert.ok(at > last, `[data-surface="${surface}"] is missing or out of order`);
    last = at;
    const want = Object.fromEntries([
      ...ROLES.map((r) => [pointed(r), `var(--bark-${surface}-${r})`]),
      ...DEPTHS.map(([, k]) => [`--bark-depth-${k}`, `var(--bark-${surface}-depth-${k})`]),
    ]);
    assert.deepEqual(rules[at].vars, want, `[data-surface="${surface}"] does not point every name at ${surface}`);
  }
  for (const [n, k] of DEPTHS) {
    const at = index(`[data-depth="${n}"]`);
    assert.ok(at > last, `[data-depth="${n}"] is missing or comes before a surface rule`);
    assert.deepEqual(rules[at].vars, { "--ui-background": `var(--bark-depth-${k})` });
  }
});

test("BarkUI sheet: contrast rejects a grey that falls below AA when painted", () => {
  const grey = "hsl(0 0% 46.5%)", white = "#ffffff";
  assert.ok(contrast(grey, white) >= 4.5, "the unrounded fixture must clear AA");
  const ratio = paintedContrast(grey, white);
  assert.ok(ratio < 4.5, `painted grey on white reads ${ratio.toFixed(3)}:1, expected under 4.5:1`);
});

test("BarkUI sheet: every surface reads in every skin and mode, raised and sunken differ from base, depth steps are ordered", () => {
  const sheet = ARTIFACTS.find((a) => a.path === BARKUI_PATH);
  assert.ok(sheet, `${BARKUI_PATH} is not a registered design/emit.mjs artifact`);
  const themes = barkuiSkins();
  const rules = cssRules(sheet.build(themes));
  const L = (v) => paintedOklch(v).L;
  // Adjacent negative rungs can coincide once both paint black.
  const below = (a, b) => a < b || (a === 0 && b === 0);
  for (const { name } of themes) {
    const v = ruleFor(rules, `[data-skin="${name}"]`).vars;
    for (const mode of ["light", "dark"]) {
      const get = (n) => arms(v[n])[mode];
      for (const s of SURFACES) {
        const bg = get(`--bark-${s}-background`);
        const fg = paintedContrast(get(`--bark-${s}-foreground`), bg);
        const quiet = paintedContrast(get(`--bark-${s}-muted-foreground`), bg);
        assert.ok(fg >= 4.5, `${name}/${mode}/${s}: foreground ${fg.toFixed(2)} under 4.5`);
        assert.ok(quiet >= 4.5, `${name}/${mode}/${s}: muted foreground ${quiet.toFixed(2)} under 4.5`);
        const d = Object.fromEntries(DEPTHS.map(([, k]) => [k, L(get(`--bark-${s}-depth-${k}`))]));
        const g = L(bg), e = 1e-6;
        assert.ok(below(d.m2, d.m1) && below(d.m1, g), `${name}/${mode}/${s}: negative depths not below the ground in order`);
        assert.ok(g <= d["1"] + e && d["1"] <= d["2"] + e && d["2"] <= d["3"] + e, `${name}/${mode}/${s}: positive depths out of order`);
      }
      const base = get("--bark-base-background");
      assert.notDeepEqual(paint(get("--bark-raised-background")), paint(base), `${name}/${mode}: raised equals base`);
      assert.notDeepEqual(paint(get("--bark-sunken-background")), paint(base), `${name}/${mode}: sunken equals base`);
      assert.ok(L(get("--bark-sunken-background")) < L(base), `${name}/${mode}: sunken is not below base`);
      // Inverse is the other mode's base: a dark band on a light page and the reverse.
      const other = mode === "light" ? "dark" : "light";
      assert.equal(get("--bark-inverse-background"), arms(v["--bark-base-background"])[other], `${name}/${mode}: inverse is not the other mode's ground`);
    }
  }
});

// The one colour form the sheet writes: hsl(H S% L%), optionally with an alpha.
const COLOUR = String.raw`hsl\([\d.]+ [\d.]+% [\d.]+%(?: / [\d.]+)?\)`;
const VALUE = new RegExp(`^(?:light-dark\\(${COLOUR}, ${COLOUR}\\)|${COLOUR}|var\\(--[\\w-]+\\))$`);

test("BarkUI sheet: every declared value is a colour pair, a colour or a pointer, and every surface has every role", () => {
  const sheet = ARTIFACTS.find((a) => a.path === BARKUI_PATH);
  assert.ok(sheet, `${BARKUI_PATH} is not a registered design/emit.mjs artifact`);
  const themes = barkuiSkins();
  const rules = cssRules(sheet.build(themes));
  let seen = 0;
  for (const r of rules)
    for (const [prop, value] of Object.entries(r.vars)) {
      if (prop === "color-scheme") continue;
      assert.match(value, VALUE, `${r.selectors.join(", ")}: ${prop} is not a colour the sheet writes`);
      seen++;
    }
  assert.ok(seen > 0, "no declarations read; the check above would be vacuous");
  for (const { name } of themes) {
    const v = ruleFor(rules, `[data-skin="${name}"]`).vars;
    for (const s of SURFACES) for (const r of ROLES) assert.ok(`--bark-${s}-${r}` in v, `${name}: ${s} has no ${r}`);
  }
});

// Text on a filled status chip: the colour source picks warm white when it
// clears 4.5:1 on the fill, else a near-ink of the fill's hue. Read as Studio
// writes the pair (--<role> under --<role>-fg), every skin and mode.
test("text on each status fill is 4.5:1 in every skin and mode", () => {
  const themes = loadThemes();
  const studio = cssRules(build("layouts/root.html.heex", themes));
  let n = 0;
  for (const { name } of themes)
    for (const [mode, sel] of [["light", `html[data-bp-theme="${name}"]`], ["dark", `html[data-bp-theme="${name}"][data-theme="dark"]`]]) {
      const sv = ruleFor(studio, sel).vars;
      for (const role of ["ok", "warn", "danger", "info"]) {
        const c = paintedContrast(resolveStudio(sv, `--${role}-fg`), resolveStudio(sv, `--${role}`));
        assert.ok(c >= 4.5, `${name}/${mode}: --${role}-fg on --${role} is ${c.toFixed(2)}, under 4.5`);
        n++;
      }
    }
  assert.equal(n, themes.length * 2 * 4, "not every skin, mode and status role was read");
});

// Studio draws its main action in ink (design/emit/vocab.mjs inkPalette), as
// the neutral skin does; BarkUI's other skins draw theirs in the skin's primary.
// Studio's ink is still BarkUI's: the fill is the BarkUI base surface's
// foreground, the label its ground, and the hover and pressed are BarkUI's own
// steps of that ink (design/emit/barkui-states.mjs stepsFor), read on the 8-bit
// colours a screen paints. (The focus ring keeps the skin's colour;
// design/check.mjs Part H measures it.)
test("Studio's ink fill is BarkUI's ink: fill, label, hover and pressed, in every skin and mode", () => {
  const sheet = ARTIFACTS.find((a) => a.path === BARKUI_PATH);
  assert.ok(sheet, `${BARKUI_PATH} is not a registered design/emit.mjs artifact`);
  const themes = loadThemes();
  const rules = cssRules(sheet.build(themes));
  const studio = cssRules(build("layouts/root.html.heex", themes));
  let compared = 0;
  for (const { name } of themes) {
    const v = ruleFor(rules, `[data-skin="${name}"]`).vars;
    for (const [mode, sel] of [["light", `html[data-bp-theme="${name}"]`], ["dark", `html[data-bp-theme="${name}"][data-theme="dark"]`]]) {
      const sv = ruleFor(studio, sel).vars;
      const ink = arms(v["--bark-base-foreground"])[mode], ground = arms(v["--bark-base-background"])[mode];
      assert.equal(resolveStudio(sv, "--primary"), ink, `${name}/${mode}: Studio's --primary is not BarkUI's ink --bark-base-foreground`);
      assert.equal(resolveStudio(sv, "--primary-fg"), ground, `${name}/${mode}: Studio's --primary-fg is not BarkUI's ground --bark-base-background`);
      const steps = stepsFor("primary", ink, ground);
      assert.ok(steps, `${name}/${mode}: BarkUI has no steps for an ink fill`);
      assert.deepEqual(paint(resolveStudio(sv, "--primary-hover")), paint(steps[0]), `${name}/${mode}: Studio's --primary-hover is not BarkUI's hover step of the ink`);
      assert.deepEqual(paint(resolveStudio(sv, "--primary-pressed")), paint(steps[1]), `${name}/${mode}: Studio's --primary-pressed is not BarkUI's pressed step of the ink`);
      compared += 4;
    }
  }
  assert.equal(compared, themes.length * 2 * 4);
});

test("BarkUI sheet: tones and fills read on every surface, in every skin and mode", () => {
  const sheet = ARTIFACTS.find((a) => a.path === BARKUI_PATH);
  assert.ok(sheet, `${BARKUI_PATH} is not a registered design/emit.mjs artifact`);
  const themes = barkuiSkins();
  const rules = cssRules(sheet.build(themes));
  for (const { name } of themes) {
    const v = ruleFor(rules, `[data-skin="${name}"]`).vars;
    for (const mode of ["light", "dark"]) {
      const get = (s, r) => arms(v[`--bark-${s}-${r}`])[mode];
      for (const s of SURFACES) {
        const at = `${name}/${mode}/${s}`;
        const bg = get(s, "background");
        const pairs = [
          [get(s, "foreground"), get(s, "selected"), 4.5, "foreground on selected"],
          [get(s, "muted-foreground"), get(s, "muted"), 4.5, "muted foreground on muted"],
          [get(s, "destructive"), bg, 4.5, "destructive"],
          ...TONES.flatMap((t) => [
            [get(s, `${t}-text`), bg, 4.5, `${t}-text`],
            [get(s, t), bg, 3, `${t} fill`],
            [get(s, `${t}-foreground`), get(s, t), 4.5, `${t}-foreground on its fill`],
          ]),
        ];
        for (const [fg, ground, floor, what] of pairs) {
          const c = paintedContrast(fg, ground);
          assert.ok(c >= floor, `${at}: ${what} is ${c.toFixed(2)}, under ${floor}`);
        }
      }
    }
  }
});

// Every skin, mode and surface of the built sheet: calls f(at, mode, surface, get).
function eachSurface(f) {
  const sheet = ARTIFACTS.find((a) => a.path === BARKUI_PATH);
  assert.ok(sheet, `${BARKUI_PATH} is not a registered design/emit.mjs artifact`);
  const themes = barkuiSkins();
  const rules = cssRules(sheet.build(themes));
  let n = 0;
  for (const { name } of themes) {
    const v = ruleFor(rules, `[data-skin="${name}"]`).vars;
    for (const mode of ["light", "dark"])
      for (const s of SURFACES) {
        f(`${name}/${mode}/${s}`, mode, s, (r, surface = s) => arms(v[`--bark-${surface}-${r}`])[mode]);
        n++;
      }
  }
  assert.equal(n, themes.length * 2 * SURFACES.length);
}

// A soft tone control (a destructive button, a soft badge) draws its tone's
// -soft as its fill and the tone's -text as its label. The sheet writes -soft
// per surface and tone. It must still be its tone: within SOFT_HUE degrees of
// the tone fill's OKLCH hue on that surface, at OKLCH chroma SOFT_CHROMA or
// more; it stands SOFT_STEP off the ground so the control is visibly tinted;
// and the label reads on it at 4.5:1. SOFT_CHROMA is the most every case can
// hold: a red tint 1.1:1 below a white ground ends at the sRGB gamut, 0.0167.
// Chroma near black cannot be seen, so every soft fill also keeps OKLCH
// lightness SOFT_LIGHTNESS or more.
const SOFT_STEP = 1.1, SOFT_HUE = 1, SOFT_CHROMA = 0.016, SOFT_LIGHTNESS = 0.15;
test("BarkUI sheet: every tone's soft fill keeps its tone, is visibly tinted, and its text reads on it", () => {
  // Every miss is listed, so one failure names every skin, mode and surface it hits.
  const misses = [];
  eachSurface((at, mode, s, get) => {
    const bg = get("background");
    for (const t of TONES) {
      const soft = get(`${t}-soft`), o = paintedOklch(soft), tone = paintedOklch(get(t));
      const dh = Math.min(Math.abs(o.h - tone.h), 360 - Math.abs(o.h - tone.h));
      const label = paintedContrast(get(`${t}-text`), soft), step = paintedContrast(soft, bg);
      if (o.C < SOFT_CHROMA) misses.push(`${at}: ${t}-soft has chroma ${o.C.toFixed(3)}, under ${SOFT_CHROMA}`);
      if (o.L < SOFT_LIGHTNESS) misses.push(`${at}: ${t}-soft has lightness ${o.L.toFixed(3)}, under ${SOFT_LIGHTNESS}`);
      if (dh > SOFT_HUE) misses.push(`${at}: ${t}-soft is ${dh.toFixed(1)} degrees off the ${t} hue, over ${SOFT_HUE}`);
      if (label < 4.5) misses.push(`${at}: ${t}-text on ${t}-soft is ${label.toFixed(2)}, under 4.5`);
      if (step < SOFT_STEP) misses.push(`${at}: ${t}-soft is ${step.toFixed(3)}:1 off the ground, under ${SOFT_STEP}`);
    }
  });
  assert.deepEqual(misses, []);
});

// Disabled controls draw on the muted fill with muted-foreground. They read as
// inactive when that fill sits close to the ground, its text is readable but
// clearly weaker than the foreground, and the fill can never be taken for the
// primary fill.
test("BarkUI sheet: the muted fill reads as inactive on every surface", () => {
  const min = 1.025, max = 1.35;
  const misses = [];
  eachSurface((at, mode, s, get) => {
    const muted = get("muted"), ground = get("background");
    const step = paintedContrast(muted, ground);
    if (step < min || step > max) misses.push(`${at}: disabled fill paints ${step.toFixed(5)}:1 off the ground, outside ${min}:1 to ${max}:1`);
    const quiet = paintedContrast(get("muted-foreground"), muted), loud = paintedContrast(get("foreground"), muted);
    if (quiet < 4.5) misses.push(`${at}: disabled text on the fill is ${quiet.toFixed(3)}:1, under 4.5:1`);
    assert.ok(loud >= 1.2 * quiet, `${at}: muted-foreground ${quiet.toFixed(2)}:1 is not clearly weaker than the foreground ${loud.toFixed(2)}:1 on the muted fill`);
    const vsPrimary = paintedContrast(get("primary"), muted);
    assert.ok(vsPrimary >= 3, `${at}: the muted fill is ${vsPrimary.toFixed(2)}:1 from --ui-primary, under 3`);
  });
  assert.deepEqual(misses, []);
});

// A sunken well stands SUNKEN_STEP off base in both modes and is marked by an
// inset 1px rim on every skin. The rim stands EDGE_STEP off the base ground
// it is cut into (a raised ground too: the next test). Raised's fill stands
// DARK_RAISED_STEP off base in dark.
const DARK_RAISED_STEP = 1.1, SUNKEN_STEP = 1.05, EDGE_STEP = 1.25;
test("BarkUI sheet: raised and sunken stand off base; a sunken well has a rim, with or without a depth", () => {
  const css = ARTIFACTS.find((a) => a.path === BARKUI_PATH).build(barkuiSkins());
  const rim = ':where([data-surface="sunken"]) {\n  box-shadow: inset 0 0 0 1px var(--bark-sunken-rim);\n}';
  const both = ':where([data-surface="sunken"][data-depth="1"], [data-surface="sunken"][data-depth="2"], [data-surface="sunken"][data-depth="3"]) {\n  box-shadow: inset 0 0 0 1px var(--bark-sunken-rim), var(--ui-shadow, 0 0 #0000);\n}';
  const shadow = css.indexOf(':where([data-depth="1"], [data-depth="2"], [data-depth="3"]) {');
  assert.ok(css.includes(rim), "no inset rim paint rule for the sunken surface");
  assert.ok(css.includes(both), "no rule giving a sunken surface with depth 1 to 3 both its rim and the depth shadow");
  assert.ok(shadow >= 0 && css.indexOf(rim) < shadow && shadow < css.indexOf(both),
    "the paint rules are out of order: rim, then depth shadow, then the combined rule");
  eachSurface((at, mode, s, get) => {
    const base = get("background", "base");
    if (s === "sunken") {
      const r = paintedContrast(get("rim"), base);
      assert.ok(r >= EDGE_STEP, `${at}: rim is ${r.toFixed(3)}:1 off the base ground, under ${EDGE_STEP}`);
    }
    const floor = s === "sunken" ? SUNKEN_STEP : s === "raised" && mode === "dark" ? DARK_RAISED_STEP : 0;
    if (!floor) return;
    const step = paintedContrast(get("background"), base);
    assert.ok(step >= floor, `${at}: ground is ${step.toFixed(3)}:1 from base, under ${floor}`);
  });
});

// A well cut into a raised panel takes the same --bark-sunken-rim, so the rim
// stands EDGE_STEP off the raised ground as well as off the base ground.
test("BarkUI sheet: a sunken well's rim stands off a raised ground as well as the base ground", () => {
  let checked = 0;
  eachSurface((at, _mode, s, get) => {
    if (s !== "sunken") return;
    for (const ground of ["base", "raised"]) {
      const ratio = paintedContrast(get("rim"), get("background", ground));
      assert.ok(ratio >= EDGE_STEP, `${at}: rim is ${ratio.toFixed(3)}:1 off the ${ground} ground, under ${EDGE_STEP}`);
      checked++;
    }
  });
  const skins = barkuiSkins().length;
  assert.ok(skins >= 6, `only ${skins} BarkUI skins`);
  assert.equal(checked, skins * 2 * 2, "one reading per skin, mode, and ground (base and raised)");
});

test("BarkUI sheet: a raised panel without depth has a visible edge in every skin and mode", () => {
  const css = ARTIFACTS.find((a) => a.path === BARKUI_PATH).build(barkuiSkins());
  const edge = ':where([data-surface="raised"]:not([data-depth])) {\n  box-shadow: 0 0 0 1px var(--bark-raised-edge);\n}';
  assert.ok(css.includes(edge), "the sheet does not paint a 1px edge on a raised panel without depth");
  // eachSurface walks every surface; only raised has an edge. Count each
  // reading, so a sweep that skips raised everywhere cannot pass.
  let checked = 0;
  eachSurface((at, _mode, s, get) => {
    if (s !== "raised") return;
    const color = paint(get("edge"));
    for (const ground of ["base", "raised"]) {
      const ratio = contrast(color, paint(get("background", ground)));
      assert.ok(ratio >= EDGE_STEP, `${at}: edge is ${ratio.toFixed(3)}:1 off the ${ground} ground, under ${EDGE_STEP}`);
      checked++;
    }
  });
  const skins = barkuiSkins().length;
  assert.ok(skins >= 6, `only ${skins} BarkUI skins`);
  assert.equal(checked, skins * 2 * 2, "one reading per skin, mode, and ground (base and raised)");
});

// Hover and pressed come from the sheet: every fill a control can have (the
// primary fill, the muted fill a secondary control takes, each tone's soft fill;
// a destructive control is the danger tone's soft fill) has -hover and -pressed
// on every surface. Every reading is taken on the 8-bit colour a screen paints.
//   - Hover and pressed move the fill away from its ground, by contrast, pressed
//     furthest. Only a fill at the end of the lightness range (no room for two
//     steps away from its ground) moves toward its ground, and then it still
//     stands 3:1 off the ground when pressed. No state is closer to its ground
//     than 1.1:1.
//   - Each step (rest to hover, hover to pressed) is at least 1.12:1 and at
//     least 0.03 in OKLCH lightness.
//   - One label for all three states, reading 4.5:1 on each.
//   - Soft states keep the soft fill's hue within 1 degree and at least 0.016
//     chroma; a coloured primary fill's states keep its hue within 1 degree;
//     muted states, and a neutral primary fill's (ink, OKLCH chroma under
//     0.02, whose hue is noise once painted), gain at most 0.002 chroma.
//   - A fill that stands 3:1 off its ground at rest still does in both states.
const STATE = { step: 1.12, stepL: 0.03, ground: 1.1, hue: 1, softC: 0.016, greyGain: 0.002, neutral: 0.02 };
const STATE_FILLS = [["primary", "primary-foreground", "primary"], ["muted", "foreground", "muted"], ...TONES.map((t) => [`${t}-soft`, `${t}-text`, "soft"])];
const hueOff = (a, b) => { const d = Math.abs(a - b) % 360; return Math.min(d, 360 - d); };
test("BarkUI sheet: every control fill has a visible hover and pressed state that keeps its label, colour and ground", () => {
  const misses = [];
  eachSurface((at, mode, s, get) => {
    const bg = get("background");
    for (const [f, lab, kind] of STATE_FILLS) {
      const fills = ["", "-hover", "-pressed"].map((x) => get(`${f}${x}`));
      const [rest] = fills, label = get(lab);
      const o = fills.map((c) => paintedOklch(c)), g = fills.map((c) => paintedContrast(c, bg));
      const miss = (m) => misses.push(`${at}: ${f} ${m}`);
      const grey = kind === "muted" || (kind === "primary" && o[0].C < STATE.neutral);
      for (const k of [1, 2]) {
        const n = k === 1 ? "hover" : "pressed";
        const step = paintedContrast(fills[k], fills[k - 1]), words = paintedContrast(label, fills[k]);
        if (step < STATE.step) miss(`${n} is ${step.toFixed(3)}:1 off the state before, under ${STATE.step}`);
        if (Math.abs(o[k].L - o[k - 1].L) < STATE.stepL) miss(`${n} is ${Math.abs(o[k].L - o[k - 1].L).toFixed(3)} lightness off the state before, under ${STATE.stepL}`);
        if (g[k] < STATE.ground) miss(`${n} is ${g[k].toFixed(3)}:1 off the ground, under ${STATE.ground}`);
        if (g[0] >= 3 && g[k] < 3) miss(`${n} is ${g[k].toFixed(2)}:1 off the ground, under 3`);
        if (words < 4.5) miss(`${lab} on ${n} is ${words.toFixed(2)}, under 4.5`);
        if (!grey && hueOff(o[k].h, o[0].h) > STATE.hue) miss(`${n} is ${hueOff(o[k].h, o[0].h).toFixed(1)} degrees off the fill's hue`);
        if (kind === "soft" && o[k].C < STATE.softC) miss(`${n} has chroma ${o[k].C.toFixed(4)}, under ${STATE.softC}`);
        if (grey && o[k].C > o[0].C + STATE.greyGain) miss(`${n} gains chroma ${(o[k].C - o[0].C).toFixed(4)}`);
      }
      const wordsOnRest = paintedContrast(label, rest);
      if (wordsOnRest < 4.5) miss(`${lab} on rest is ${wordsOnRest.toFixed(2)}, under 4.5`);
      if (Math.sign(o[1].L - o[0].L) !== Math.sign(o[2].L - o[1].L)) miss("hover and pressed move in different directions");
      if (g[1] < g[0]) {
        const end = paintedContrast(rest, paintedContrast(rest, [0, 0, 0]) >= paintedContrast(bg, [0, 0, 0]) ? [1, 1, 1] : [0, 0, 0]);
        if (end >= STATE.step ** 2) miss(`moves toward its ground with ${end.toFixed(3)}:1 of room away from it`);
        if (g[2] < 3) miss(`moves toward its ground and ends ${g[2].toFixed(2)}:1 off it, under 3`);
      }
    }
  });
  assert.deepEqual(misses, []);
});

test("BarkUI sheet: pressed soft fills stand far enough from grey to read as their tone", async (t) => {
  const bySkinAndMode = new Map();
  eachSurface((at, mode, surface, get) => {
    const group = at.slice(0, at.lastIndexOf("/"));
    if (!bySkinAndMode.has(group)) bySkinAndMode.set(group, []);
    const misses = bySkinAndMode.get(group);
    for (const tone of TONES) {
      const pressed = get(`${tone}-soft-pressed`);
      const { L, C } = paintedOklch(pressed);
      const margin = C - pressedSoftChromaFloor(L);
      if (margin < 0.001) {
        misses.push(`${surface}/${tone}: ${pressed} clears the chroma floor by ${margin.toFixed(5)}, expected at least 0.001`);
      }
    }
  });
  for (const [group, misses] of bySkinAndMode) {
    await t.test(group, () => assert.deepEqual(misses, []));
  }
});

// Pressed is one more step of the same kind as hover, not a different fill. A
// soft fill's hover-to-pressed step stays within PRESSED_STEP_RATIO times its
// rest-to-hover step. Steps are compared as ln(contrast), so that two equal
// steps compose: 1.12:1 then 1.12:1 is a ratio of 1. Every soft fill is counted:
// 6 skins x 2 modes x 4 surfaces x 4 tones = 192 today.
const PRESSED_STEP_RATIO = 1.5;
test("BarkUI sheet: a soft fill's pressed step is in proportion to its hover step", () => {
  const misses = [];
  let checked = 0;
  eachSurface((at, _mode, _s, get) => {
    for (const t of TONES) {
      const [rest, hover, pressed] = ["", "-hover", "-pressed"].map((x) => get(`${t}-soft${x}`));
      const toHover = Math.log(paintedContrast(rest, hover)), toPressed = Math.log(paintedContrast(hover, pressed));
      const ratio = toPressed / toHover;
      if (!(ratio <= PRESSED_STEP_RATIO))
        misses.push(`${at}: ${t}-soft steps ${Math.exp(toHover).toFixed(3)}:1 to hover, then ${Math.exp(toPressed).toFixed(3)}:1 to pressed, ${ratio.toFixed(2)} times the hover step, over ${PRESSED_STEP_RATIO}`);
      checked++;
    }
  });
  assert.deepEqual(misses, []);
  assert.equal(checked, barkuiSkins().length * 2 * SURFACES.length * TONES.length);
  assert.equal(checked, 192, "6 skins x 2 modes x 4 surfaces x 4 tones");
});

// The main action is the skin's primary, one colour per skin (neutral's is its
// ink): on every surface --ui-primary is the mode's primary slot (inverse: the
// other mode's) and --ui-primary-foreground the ground it was drawn from (raised
// and sunken keep the page's, base's), so a primary fill, dot or edge stands 3:1
// off the ground, and words on it read 4.5:1 (AA) at rest, hover and pressed, in
// every skin, light and dark. The readings are printed per skin, scheme and
// surface on the 8-bit colours a screen paints.
test("BarkUI sheet: primary is the skin's own colour on every surface, the ground's colour on it at AA", (t) => {
  const misses = [], rows = [];
  const slot = Object.fromEntries(barkuiSkins().map(({ name, spec }) => [name, themePalette(spec).color.primary]));
  eachSurface((at, mode, s, get) => {
    const [name] = at.split("/"), from = s === "inverse" ? (mode === "light" ? "dark" : "light") : mode;
    if (get("primary") !== `hsl(${slot[name][from]})`) misses.push(`${at}: --ui-primary is ${get("primary")}, not the skin's primary hsl(${slot[name][from]})`);
    const ground = get("background", s === "raised" || s === "sunken" ? "base" : s);
    if (get("primary-foreground") !== ground) misses.push(`${at}: --ui-primary-foreground is ${get("primary-foreground")}, not the ground ${ground}`);
    const bg = get("background"), fill = get("primary"), on = get("primary-foreground");
    const off = paintedContrast(fill, bg), words = paintedContrast(on, fill);
    const [hover, pressed] = ["-hover", "-pressed"].map((x) => paintedContrast(on, get(`primary${x}`)));
    const offGround = paintedContrast(get("primary-pressed"), bg);
    if (off < 3) misses.push(`${at}: the primary fill is ${off.toFixed(2)}:1 off the ground, under 3`);
    if (Math.min(words, hover, pressed) < 4.5) misses.push(`${at}: words on the primary fill read ${Math.min(words, hover, pressed).toFixed(2)}:1, under 4.5`);
    rows.push(`${at}: primary vs ground ${off.toFixed(2)}, words on primary ${words.toFixed(2)} (hover ${hover.toFixed(2)}, pressed ${pressed.toFixed(2)}), pressed vs ground ${offGround.toFixed(2)}`);
  });
  for (const r of rows) t.diagnostic(r);
  assert.deepEqual(misses, []);
});

// A highlighted row's fill (--bark-highlight) is the muted fill's pressed step at
// the primary's hue: a step a person sees off the ground (1.12:1 and 0.03 OKLCH
// lightness, the quiet highlight's), with the foreground at 4.5:1 on it, on every
// surface. Under a grey primary (neutral's ink) it is the grey muted-pressed
// itself; under a coloured one it keeps the primary's hue within 1 degree, at no
// more chroma than a soft fill (0.06), and at muted-pressed's lightness.
test("BarkUI sheet: the highlighted row is a quiet step at the primary's hue, grey under ink", (t) => {
  const misses = [], rows = [];
  eachSurface((at, mode, s, get) => {
    const bg = get("background"), hl = get("highlight"), p = paintedOklch(get("primary"));
    const o = paintedOklch(hl), grey = paintedOklch(get("muted-pressed"));
    const step = paintedContrast(hl, bg), dL = Math.abs(o.L - paintedOklch(bg).L), words = paintedContrast(get("foreground"), hl);
    if (step < STATE.step || dL < STATE.stepL) misses.push(`${at}: the highlight stands ${step.toFixed(3)}:1 and ${dL.toFixed(3)} lightness off the ground, under one step`);
    if (words < 4.5) misses.push(`${at}: the foreground reads ${words.toFixed(2)}:1 on the highlight, under 4.5`);
    if (p.C < STATE.neutral) {
      if (get("highlight") !== get("muted-pressed")) misses.push(`${at}: under a grey primary the highlight is ${get("highlight")}, not muted-pressed ${get("muted-pressed")}`);
    } else {
      if (hueOff(o.h, p.h) > STATE.hue) misses.push(`${at}: the highlight's hue is ${hueOff(o.h, p.h).toFixed(2)} degrees off the primary's`);
      if (o.C > 0.06 + 0.005) misses.push(`${at}: the highlight's chroma ${o.C.toFixed(3)} is past a soft fill's`);
      if (Math.abs(o.L - grey.L) > 0.01) misses.push(`${at}: the highlight's lightness ${o.L.toFixed(3)} is not muted-pressed's ${grey.L.toFixed(3)}`);
    }
    rows.push(`${at}: highlight ${step.toFixed(2)}:1 and ${dL.toFixed(3)} lightness off the ground, words ${words.toFixed(2)}:1, chroma ${o.C.toFixed(3)}`);
  });
  for (const r of rows) t.diagnostic(r);
  assert.deepEqual(misses, []);
});

// A soft fill's hover and pressed are steps toward the tone itself, judged by
// where the tone's solid fill (--bark-<tone> on that surface) sits:
//   - a state moving toward the solid's lightness takes the rest chroma moved
//     the same fraction of the way toward the solid's chroma (less only where
//     sRGB ends at that hue), so it is stronger than the state before;
//   - a state moving away from it keeps its hue within 1 degree and the rest
//     chroma.
// Pressed takes the pressed floor plus PRESSED_CHROMA_MARGIN instead where that
// is more (pressedSoftChromaFloor, as far as sRGB reaches at that hue), so it
// reads as its tone without stepping further in lightness.
// Chroma is read on the 8-bit colour; one 8-bit rounding moves it by at most
// SOFT_ROUND. A single reading against the rule's value may be off by that
// much (SOFT_TARGET_TOL adds a little); comparing two states reads two rounded
// colours, so "stronger than the state before" allows two roundings.
const SOFT_ROUND = 0.0021, SOFT_TARGET_TOL = 0.0025, SOFT_BEFORE_TOL = 0.004;
test("BarkUI sheet: a soft state moving away from its solid keeps its hue within 1 degree and the rest chroma; one moving toward it follows the fraction rule", () => {
  const misses = [];
  eachSurface((at, mode, s, get) => {
    for (const t of TONES) {
      const o = ["", "-hover", "-pressed"].map((x) => paintedOklch(get(`${t}-soft${x}`)));
      const solid = paintedOklch(get(t));
      const miss = (m) => misses.push(`${at}: ${t}-soft ${m}`);
      const ruled = (l) => {
        const frac = Math.min(1, (l - o[0].L) / (solid.L - o[0].L));
        return [frac, Math.min(Math.max(o[0].C, o[0].C + frac * (solid.C - o[0].C)), maxChroma(l, o[0].h))];
      };
      // Pressed lifts its chroma to the pressed floor where the rule gives less.
      const lifted = (k, l, c) => (k === 2 ? Math.max(c, Math.min(pressedSoftChromaFloor(l) + PRESSED_CHROMA_MARGIN, maxChroma(l, o[0].h))) : c);
      for (const k of [1, 2]) {
        const n = k === 1 ? "hover" : "pressed";
        if (Math.sign(o[k].L - o[0].L) !== Math.sign(solid.L - o[0].L)) {
          const kept = lifted(k, o[k].L, o[0].C);
          if (hueOff(o[k].h, o[0].h) > STATE.hue) miss(`${n} moves away from the solid and is ${hueOff(o[k].h, o[0].h).toFixed(2)} degrees off the rest hue`);
          if (Math.abs(o[k].C - kept) > SOFT_ROUND) miss(`${n} moves away from the solid with chroma ${o[k].C.toFixed(4)}, not ${kept.toFixed(4)}`);
          continue;
        }
        const [frac, ruledC] = ruled(o[k].L), target = lifted(k, o[k].L, ruledC);
        if (Math.abs(o[k].C - target) > SOFT_TARGET_TOL) miss(`${n} has chroma ${o[k].C.toFixed(4)}, not ${target.toFixed(4)} (${frac.toFixed(2)} of the way to the solid's ${solid.C.toFixed(3)})`);
        const before = k === 1 ? o[0].C : ruled(o[1].L)[1];
        if (target - before > SOFT_BEFORE_TOL && o[k].C <= o[k - 1].C) miss(`${n} is no stronger than the state before (chroma ${o[k].C.toFixed(4)} after ${o[k - 1].C.toFixed(4)})`);
      }
    }
  });
  assert.deepEqual(misses, []);
});

// On one ground the muted fill and every soft fill sit on one side, so every
// such button there presses the same way: the side away from the label (the
// foreground) if every one of them fits there with both its steps, else the
// label's side. Sides are by the painted luminance; a colour that paints the
// same as the ground is on neither side. The muted fill's candidate on the
// other side is itself mirrored across the ground in OKLCH lightness; a soft
// fill's is the generator's soft fill on that side (softSides); "fits" is the
// step rule (stepsFor), which the states test holds.
test("BarkUI sheet: on each ground the muted and soft fills sit on one side, away from the label only where all of them fit", () => {
  const misses = [];
  const side = (c, g) => Math.sign(paintedContrast(c, [0, 0, 0]) - paintedContrast(g, [0, 0, 0]));
  eachSurface((at, mode, s, get) => {
    const ground = get("background"), labelSide = side(get("foreground"), ground);
    const mirror = (c) => { const o = paintedOklch(c); return `hsl(${toHslTriplet(oklchToSrgb(2 * paintedOklch(ground).L - o.L, o.C, o.h))})`; };
    const fills = [["muted", "muted", get("muted"), (c) => mirror(c)], ...TONES.map((t) => [`${t}-soft`, "soft", get(`${t}-soft`), (c) => softSides(get(t), ground).find((x) => x && side(x, ground) === -side(c, ground)), get(t)])];
    const sides = fills.map(([, , c]) => side(c, ground));
    if (new Set(sides).size !== 1 || sides[0] === 0) { misses.push(`${at}: the fills sit on sides ${sides.join(" ")}`); return; }
    if (sides[0] === labelSide) {
      const far = fills.map(([, kind, c, other, solid]) => [kind, other(c), solid]);
      if (far.every(([kind, c, solid]) => c && side(c, ground) === -labelSide && stepsFor(kind, c, ground, solid))) misses.push(`${at}: every fill fits away from the label, but they sit on its side`);
    } else for (const [role, kind, c, , solid] of fills) if (!stepsFor(kind, c, ground, solid)) misses.push(`${at}: ${role} sits away from the label without room for its steps`);
  });
  assert.deepEqual(misses, []);
});

// A tone's text walks only to read on its soft fill's states. On every ground
// it keeps its tone: OKLCH hue within 1 degree of Studio's tone text, at least
// TONE_TEXT_CHROMA of its chroma (the least any walk keeps is neutral's dark
// raised info text, 0.893: neutral's grey raised ground in dark walks the blue
// a little lighter, where sRGB holds less of its chroma; among the other skins
// the least is charple's dark raised info text, 0.905), and at least Studio's
// contrast on the ground.
const TONE_TEXT_CHROMA = 0.89;
test("BarkUI sheet: a tone's text keeps its tone on every ground", () => {
  const themes = barkuiSkins();
  const studio = cssRules(build("layouts/root.html.heex", themes));
  const misses = [];
  eachSurface((at, mode, s, get) => {
    const [name] = at.split("/");
    const from = s === "inverse" ? (mode === "light" ? "dark" : "light") : mode;
    const block = ruleFor(studio, from === "light" ? `html[data-bp-theme="${name}"]` : `html[data-bp-theme="${name}"][data-theme="dark"]`);
    const bg = get("background");
    for (const t of TONES) {
      const text = get(`${t}-text`);
      const src = resolveStudio(block.vars, TONE_TEXT_SOURCES[t]);
      const a = paintedOklch(src), b = paintedOklch(text);
      if (hueOff(a.h, b.h) > 1) misses.push(`${at}: ${t}-text is ${hueOff(a.h, b.h).toFixed(2)} degrees off Studio's`);
      if (b.C < a.C * TONE_TEXT_CHROMA) misses.push(`${at}: ${t}-text keeps ${(b.C / a.C).toFixed(2)} of Studio's chroma`);
      const words = paintedContrast(text, bg), sourceWords = paintedContrast(src, bg);
      if (words < sourceWords - 0.005) misses.push(`${at}: ${t}-text reads ${words.toFixed(2)} on the ground, under Studio's ${sourceWords.toFixed(2)}`);
    }
  });
  assert.deepEqual(misses, []);
});

// The control edge (--ui-input): the edge of anything a person operates, an
// outlined button, a text field, a select, a checkbox. It must stand at 3:1
// against the ground it sits on (WCAG 1.4.11), including depth and the muted
// fills next to the edge of read-only fields and secondary buttons, and stay
// clearly quieter than text: the foreground's contrast is at least 1.5 times
// the edge's, so a field is not drawn in ink. --ui-border stays the hairline.
test("BarkUI sheet: the control edge stands at 3:1 on every surface and stays quieter than text", () => {
  const sheet = ARTIFACTS.find((a) => a.path === BARKUI_PATH);
  assert.ok(sheet, `${BARKUI_PATH} is not a registered design/emit.mjs artifact`);
  const themes = barkuiSkins();
  const rules = cssRules(sheet.build(themes));
  const grounds = ["background", ...DEPTHS.map(([, k]) => `depth-${k}`), "muted", "muted-hover", "muted-pressed"];
  const misses = [];
  let checked = 0;
  for (const { name, spec } of themes) {
    const v = ruleFor(rules, `[data-skin="${name}"]`).vars;
    const seeds = themePalette(spec).color.studioChrome["fg-dim"];
    for (const mode of ["light", "dark"])
      for (const s of SURFACES) {
        const written = (r) => arms(v[`--bark-${s}-${r}`])[mode];
        const get = (r) => paint(written(r));
        const at = `${name}/${mode}/${s}`;
        const input = get("input");
        const seed = `hsl(${seeds[s === "inverse" ? (mode === "light" ? "dark" : "light") : mode]})`;
        if (grounds.every((ground) => contrast(paint(seed), get(ground)) >= 3))
          assert.equal(written("input"), seed, `${at}: the frame already passed as Studio's dim neutral`);
        for (const ground of grounds) {
          const ratio = contrast(input, get(ground));
          if (ratio < 3) misses.push(`${at}: --ui-input is ${ratio.toFixed(6)}:1 on ${ground}, under 3`);
          checked++;
        }
        const edge = contrast(input, get("background"));
        const text = contrast(get("foreground"), get("background"));
        if (text < 1.5 * edge) misses.push(`${at}: --ui-input ${edge.toFixed(2)}:1 is too close to the foreground's ${text.toFixed(2)}:1`);
      }
  }
  assert.equal(checked, themes.length * 2 * SURFACES.length * grounds.length);
  assert.deepEqual(misses, []);
});

// A Barkpark theme is one rule under both namings, data-skin and Studio's
// data-bp-theme. A skin of BarkUI's own is no Studio theme, so it is named by
// data-skin alone.
test("BarkUI sheet: one rule per skin, Barkpark's themes under both namings, and the scheme attributes set color-scheme", () => {
  const sheet = ARTIFACTS.find((a) => a.path === BARKUI_PATH);
  assert.ok(sheet, `${BARKUI_PATH} is not a registered design/emit.mjs artifact`);
  const themes = barkuiSkins();
  const rules = cssRules(sheet.build(themes));
  const barkpark = new Set(loadThemes().map((t) => t.name));
  for (const { name } of themes) {
    const rule = ruleFor(rules, `[data-skin="${name}"]`);
    assert.ok(rule, `${name}: no skin rule`);
    if (barkpark.has(name)) assert.ok(rule.selectors.includes(`[data-bp-theme="${name}"]`), `${name}: skin rule lacks [data-bp-theme]`);
    else assert.ok(!rules.some((r) => r.selectors.includes(`[data-bp-theme="${name}"]`)), `${name} is BarkUI's own skin, yet a rule names it as [data-bp-theme]`);
  }
  // One form: no selector ties a skin to a scheme.
  for (const r of rules)
    for (const s of r.selectors)
      assert.ok(!(/data-(skin|bp-theme)=/.test(s) && /data-(color-scheme|theme)=/.test(s)), `paired skin+scheme selector: ${s}`);
  // No skin attribute: :root carries the default skin.
  const [first] = themes;
  assert.ok(ruleFor(rules, `[data-skin="${first.name}"]`).selectors.includes(":root"), ":root does not carry the default skin");
  // The scheme axis: both namings, plus system and the bare root following the OS.
  const scheme = (selector) => rulesFor(rules, selector).map((r) => r.vars["color-scheme"]).find(Boolean);
  for (const [selector, want] of [
    ['[data-color-scheme="dark"]', "dark"], ['[data-theme="dark"]', "dark"],
    ['[data-color-scheme="light"]', "light"], ['[data-theme="light"]', "light"],
    ['[data-color-scheme="system"]', "light dark"], [":root", "light dark"],
  ]) assert.equal(scheme(selector), want, `${selector} should set color-scheme: ${want}`);
  // An explicit scheme on the root must beat the root's system default: later in the sheet, same weight.
  const at = (selector, prop) => rules.findIndex((r) => r.selectors.includes(selector) && prop in r.vars);
  assert.ok(at('[data-theme="dark"]', "color-scheme") > at(":root", "color-scheme"), "dark scheme rule must follow the :root default");
  assert.ok(at('[data-theme="light"]', "color-scheme") > at(":root", "color-scheme"), "light scheme rule must follow the :root default");
  // A skin design/themes/ does not ship must be absent.
  assert.equal(ruleFor(rules, '[data-skin="__no_such_theme__"]'), undefined);
});

// The default. BarkUI's default skin is neutral, ink on paper, and it is the
// sheet's first skin, the one :root carries. Barkpark's own default stays
// evergreen (the owner's decision, 2026-12-12): neutral is an optional sixth
// theme, listed last, and it paints only where someone picks it.
test("BarkUI skins: neutral is the default and the sheet's first skin; Barkpark's default stays evergreen and neutral is an optional sixth theme", () => {
  assert.equal(BARKUI_DEFAULT_SKIN, "neutral");
  const skins = barkuiSkins().map((t) => t.name);
  assert.deepEqual(skins, ["neutral", "evergreen", "charple", "ember", "fjord", "iris"], "BarkUI's skins are not neutral and then Barkpark's other five themes");
  const rules = cssRules(ARTIFACTS.find((a) => a.path === BARKUI_PATH).build());
  const named = rules.flatMap((r) => r.selectors.filter((x) => /^\[data-skin="[\w-]+"\]$/.test(x)).map((x) => ({ name: x.slice(12, -2), r })));
  assert.deepEqual(named.map((n) => n.name), skins, "the sheet's skin rules are not BarkUI's skins, in order");
  const root = named.filter((n) => n.r.selectors.includes(":root"));
  assert.deepEqual(root.map((n) => n.name), ["neutral"], ":root does not carry neutral alone");
  // Barkpark's own: evergreen first and the default, the four others in the
  // order they always had, then neutral.
  assert.deepEqual(loadThemes().map((t) => t.name), ["evergreen", "charple", "ember", "fjord", "iris", "neutral"]);
  assert.equal(DEFAULT_THEME, "evergreen");
  // Now that neutral is a Barkpark theme, BarkUI's sheet answers to both attributes.
  const neutral = rules.find((r) => r.selectors.includes('[data-skin="neutral"]'));
  assert.ok(neutral.selectors.includes('[data-bp-theme="neutral"]'), "the neutral skin rule does not answer to data-bp-theme");
});

// Neutral is opt-in: the Studio region's bare :root (what a page with no
// data-bp-theme draws) stays evergreen's, byte for byte, and neutral has its own
// attribute block beside the others.
test("neutral is opt-in: the Studio fallback stays evergreen and neutral paints only under its own attribute", () => {
  const studio = cssRules(build("layouts/root.html.heex", loadThemes()));
  const bare = rulesFor(studio, ":root").find((r) => r.vars["--primary"] !== undefined);
  assert.ok(bare, "the Studio region has no bare :root with a --primary");
  const evergreen = ruleFor(studio, 'html[data-bp-theme="evergreen"]');
  const neutral = ruleFor(studio, 'html[data-bp-theme="neutral"]');
  assert.ok(neutral, "the Studio region has no neutral block");
  assert.equal(resolveStudio(bare.vars, "--primary"), resolveStudio(evergreen.vars, "--primary"), "the bare fallback is not evergreen's primary");
  assert.notEqual(resolveStudio(bare.vars, "--primary"), resolveStudio(neutral.vars, "--primary"), "the bare fallback draws neutral's ink");
});

test("Neutral source primary hover stays in range and dark on-accent ink has zero saturation", () => {
  const { color } = themePalette(read("themes/neutral.json"));
  assert.equal(color["primary-hover"].light, "0 0% 0%");
  assert.equal(color["primary-hover"].dark, "0 0% 100%");
  assert.equal(color["primary-fg"].dark, "0 0% 8%");
});

// A colour the sheet writes is a true grey when it is hsl(0 0% L%), at any alpha:
// no hue and no saturation, so zero chroma.
const GREY = /^hsl\(0 0% [\d.]+%(?: \/ [\d.]+)?\)$/;
// Neutral's own values, as { "--bark-<surface>-<role>": { light, dark } }.
function neutralVars() {
  const rules = cssRules(ARTIFACTS.find((a) => a.path === BARKUI_PATH).build());
  const rule = ruleFor(rules, '[data-skin="neutral"]');
  assert.ok(rule, "the sheet has no neutral skin");
  return Object.fromEntries(Object.entries(rule.vars).map(([n, v]) => [n, arms(v)]));
}

// Neutral is ink on paper. Every colour it writes is a true grey (zero chroma),
// on every surface, depth and scheme, except the state colours: each tone, its
// text, its soft fill and their states, and destructive, which keep evergreen's.
test("BarkUI sheet: neutral's greys have zero chroma, on every surface, depth and scheme", () => {
  const v = neutralVars();
  const misses = [];
  let read = 0;
  for (const [name, pair] of Object.entries(v)) {
    const role = name.replace(/^--bark-(?:base|raised|sunken|inverse)-/, "");
    if (/^(?:success|warning|danger|info)(?:-|$)|^destructive$/.test(role)) continue;
    for (const mode of ["light", "dark"]) {
      read++;
      if (!GREY.test(pair[mode])) misses.push(`neutral/${mode}: ${name} is ${pair[mode]}, not a true grey`);
    }
  }
  assert.ok(read >= 2 * SURFACES.length * (ROLES.length - 1 - 6 * TONES.length), `read only ${read} values`);
  assert.deepEqual(misses, []);
});

// Neutral has no colour of its own: its primary is its ink. The page is pure
// white and #0a0a0a ink in light, and the same ink and 95% white in dark; on
// every surface the focus ring's edge is the ink, its halo the ink at its alpha,
// the main action ink, and the highlighted row (muted-pressed itself) and the
// selected fill are greys.
test("BarkUI sheet: neutral has no accent: ring, primary and highlight are ink or grey", () => {
  const v = neutralVars();
  const get = (s, r, mode) => v[`--bark-${s}-${r}`][mode];
  assert.deepEqual(v["--bark-base-background"], { light: "hsl(0 0% 100%)", dark: "hsl(0 0% 3.9%)" });
  assert.deepEqual(v["--bark-base-foreground"], { light: "hsl(0 0% 3.9%)", dark: "hsl(0 0% 95%)" });
  const misses = [];
  for (const mode of ["light", "dark"])
    for (const s of SURFACES) {
      const at = `neutral/${mode}/${s}`, ink = get(s, "foreground", mode);
      if (!GREY.test(ink)) misses.push(`${at}: the ink ${ink} is not a grey`);
      if (get(s, "ring-border", mode) !== ink) misses.push(`${at}: the focus edge is ${get(s, "ring-border", mode)}, not the ink ${ink}`);
      if (get(s, "ring", mode) !== ink.replace(/\)$/, " / 0.15)")) misses.push(`${at}: the focus halo is ${get(s, "ring", mode)}, not the ink at 0.15`);
      if (get(s, "primary", mode) !== ink) misses.push(`${at}: primary is ${get(s, "primary", mode)}, not the ink ${ink}`);
      if (get(s, "highlight", mode) !== get(s, "muted-pressed", mode)) misses.push(`${at}: the highlight is ${get(s, "highlight", mode)}, not muted-pressed ${get(s, "muted-pressed", mode)}`);
      for (const r of ["primary-hover", "primary-pressed", "muted", "muted-hover", "muted-pressed", "selected", "highlight"])
        if (!GREY.test(get(s, r, mode))) misses.push(`${at}: ${r} is ${get(s, r, mode)}, not a grey`);
    }
  assert.deepEqual(misses, []);
});

test("templates: the artifact DERIVES its theme blocks — an injected theme appears, unnamed by any literal", () => {
  // The mutation arm. webBlock() is the shared builder, so this proves the
  // template region grows from the THEME LIST rather than from a pasted snapshot:
  // build with N=1 and with N=2 and the fixture block must be the difference.
  const subjects = ARTIFACTS.filter((x) => x.markerBegin === TEMPLATE_TOKENS_MARKER_BEGIN);
  assert.ok(subjects.length > 0, "no template theme-token artifact is registered — the loop below would be vacuous.");
  for (const a of subjects) {
    const one = a.build(EVER);
    const two = a.build(THEMES);
    assert.ok(!one.includes('[data-bp-theme="fixture"]'), `${a.path}: N=1 leaked the fixture theme`);
    assert.ok(two.includes('[data-bp-theme="fixture"] {'), `${a.path}: N=2 did not render the injected theme`);
    assert.ok(two.includes('[data-bp-theme="fixture"][data-theme="dark"] {'),
      `${a.path}: the injected theme got a light block but no dark one — the two axes are orthogonal`);
    assert.ok(two.length > one.length, `${a.path}: adding a theme did not grow the region`);
  }
});

// ── Cloud console text voices clear WCAG AA on the grounds they sit on ───────
// A browser scan of Cloud Overview read the attention chip «▲2 needs attention»
// at 3.11:1, the over-ceiling stats «88%»/«100%» at 3.88:1 and the sidebar meta
// text (Find, ⌘K, the nav eyebrows, the account e-mail) at 3.96:1 light /
// 3.56:1 dark. Cloud's --warn was the status FILL used as text, and the meta
// text read --cc-fg4, a meta token capped at 3:1. --warn now reads
// color.onTint.warn-text and the meta sites read --meta-text (design/emit/
// cloud.mjs). This proves both against every shipped theme in both modes,
// resolved from the emitted block itself, composited and painted to 8-bit sRGB
// the way the browser paints it.
const cloudScopes = (css) => {
  const rules = [];
  for (const m of css.matchAll(/([^{}]+)\{([^{}]*)\}/g)) {
    const sel = m[1].replace(/\/\*[\s\S]*?\*\//g, "").trim();
    const vars = {};
    for (const d of m[2].split(";")) {
      const i = d.indexOf(":");
      if (i > 0 && d.slice(0, i).trim().startsWith("--")) vars[d.slice(0, i).trim()] = d.slice(i + 1).trim();
    }
    rules.push({ sel, vars });
  }
  return (theme, mode) => {
    const v = {};
    const apply = (sel) => rules.filter((r) => r.sel === sel).forEach((r) => Object.assign(v, r.vars));
    apply(":root");
    if (mode === "dark") apply('[data-theme="dark"]');
    if (theme) apply(`html[data-bp-theme="${theme}"]`);
    if (theme && mode === "dark") apply(`html[data-bp-theme="${theme}"][data-theme="dark"]`);
    return v;
  };
};
const cssResolve = (v, s, depth = 0) => {
  assert.ok(depth < 20, `var() loop resolving ${s}`);
  return s.replace(/var\((--[\w-]+)\)/g, (_, k) => {
    assert.ok(k in v, `${k} is unset in the cloud token block`);
    return cssResolve(v, v[k], depth + 1);
  });
};
// One layer: a colour with its alpha (hsl(... / a) or rgba(..., a)), else opaque.
const cssLayer = (raw) => {
  const a = raw.match(/\/\s*([\d.]+)\s*\)$/) || raw.match(/^rgba\(.*,\s*([\d.]+)\s*\)$/);
  const rgb = parseColor(raw.replace(/\s*\/\s*[\d.]+\s*\)$/, ")")).map((c) => c * 255);
  return { rgb, a: a ? +a[1] : 1 };
};
const over8 = (top, ground) => top.rgb.map((c, i) => Math.round(c * top.a + ground[i] * (1 - top.a)));
const CLOUD_TEXT_PAIRS = [
  ["attention chip (.ov-chip--attention)", "--warn", ["var(--bg)", "hsl(var(--warn-hsl) / 0.12)"]],
  ["over-ceiling stat (.instance-card-stat-v.is-warn)", "--warn", ["var(--surface)"]],
  ["warn pill on --warn-soft over bg", "--warn", ["var(--bg)", "var(--warn-soft)"]],
  ["warn pill on --warn-soft over card", "--warn", ["var(--surface)", "var(--warn-soft)"]],
  ["sidebar meta text (Find, ⌘K, eyebrows, e-mail)", "--meta-text", ["var(--cc-bg-side)"]],
  ["meta text on the page (.oauth-divider)", "--meta-text", ["var(--cc-bg)"]],
  ["meta text on a card", "--meta-text", ["var(--cc-card)"]],
  ["meta text in the team menu (.team-role)", "--meta-text", ["var(--cc-modal)"]],
  ["meta text on a hovered nav row", "--meta-text", ["var(--cc-bg-side)", "rgba(var(--cc-line-rgb), 0.05)"]],
  ["meta text on a hovered team row", "--meta-text", ["var(--cc-modal)", "rgba(var(--cc-line-rgb), 0.06)"]],
  // The sidebar plan chip («Pro») is brand text on a 12% brand wash; the accent
  // moves per theme, so this pair is the one that differs between themes.
  ["plan chip (.ws-plan)", "--primary-text", ["var(--cc-bg-side)", "hsl(var(--primary-hsl) / 0.12)"]],
  ["plan chip on the hovered switcher", "--primary-text", ["var(--cc-bg-side)", "rgba(var(--cc-line-rgb), 0.05)", "hsl(var(--primary-hsl) / 0.12)"]],
];
const cloudTextFailures = (css, themeNames) => {
  const scope = cloudScopes(css);
  const out = [];
  for (const theme of [null, ...themeNames]) for (const mode of ["light", "dark"]) {
    const v = scope(theme, mode);
    for (const [name, fg, layers] of CLOUD_TEXT_PAIRS) {
      let ground = [255, 255, 255];
      for (const l of layers) ground = over8(cssLayer(cssResolve(v, l)), ground);
      const text = over8(cssLayer(cssResolve(v, `var(${fg})`)), ground);
      const ratio = contrast(text.map((c) => c / 255), ground.map((c) => c / 255));
      if (ratio < 4.5) out.push(`${theme || "no theme"} ${mode}: ${name} ${ratio.toFixed(2)}:1`);
    }
  }
  return out;
};

test("Cloud: warn, meta and plan-chip text clear AA 4.5:1 on every ground, every theme, both modes", () => {
  const themes = loadThemes();
  assert.ok(themes.length >= 5, `control: expected the shipped themes, found ${themes.length}`);
  const css = build("static/app.css", themes);
  assert.deepEqual(cloudTextFailures(css, themes.map((t) => t.name)), []);
  // The ratios above test the tokens; this keeps the rules on them. build()
  // returns only the token block, so read the shipped sheet. --cc-fg4 is the
  // agency's 3:1 meta tone, so no text colour may read it again.
  const sheet = readFileSync(join(dirname(fileURLToPath(import.meta.url)), "..", "cloud", "priv", "static", "app.css"), "utf8");
  const onFg4 = sheet.match(/(?<![-\w])color:\s*var\(--cc-fg4\)/g) || [];
  assert.equal(onFg4.length, 0, `${onFg4.length} text colour(s) read --cc-fg4; use --meta-text`);
  // The plan chip must read the text voice, not the fill.
  const chip = sheet.match(/\n\.ws-plan \{([^}]*)\}/);
  assert.ok(chip, ".ws-plan rule not found in app.css");
  assert.match(chip[1], /(?<![-\w])color:\s*var\(--primary-text\)/, ".ws-plan text must read --primary-text");
});

test("control: the Cloud AA comparator fires on the pre-fix warn, meta and plan-chip tones", () => {
  const themes = loadThemes();
  const css = build("static/app.css", themes)
    .replace(/--meta-text: #[0-9a-f]{6};(\s+--border: rgba\(var\(--cc-line-rgb\), 0\.12\))/, "--meta-text: #76818f;$1")
    .replace(/--meta-text: #[0-9a-f]{6};(\s+--border: rgba\(var\(--cc-line-rgb\), 0\.14\))/, "--meta-text: #626c7c;$1")
    .replace(/--warn: hsl\([^)]*\);/g, "--warn: hsl(var(--warn-hsl));")
    .replace(/--primary-text: hsl\([^)]*\);/g, "--primary-text: var(--primary);");
  const fails = cloudTextFailures(css, themes.map((t) => t.name));
  assert.ok(fails.includes("no theme light: attention chip (.ov-chip--attention) 3.11:1"), fails.join("\n"));
  assert.ok(fails.includes("no theme light: over-ceiling stat (.instance-card-stat-v.is-warn) 3.88:1"), fails.join("\n"));
  assert.ok(fails.includes("no theme light: sidebar meta text (Find, ⌘K, eyebrows, e-mail) 3.96:1"), fails.join("\n"));
  assert.ok(fails.includes("no theme dark: sidebar meta text (Find, ⌘K, eyebrows, e-mail) 3.56:1"), fails.join("\n"));
  assert.ok(fails.includes("evergreen light: plan chip (.ws-plan) 4.24:1"), fails.join("\n"));
  assert.ok(fails.includes("ember light: plan chip (.ws-plan) 4.42:1"), fails.join("\n"));
});
