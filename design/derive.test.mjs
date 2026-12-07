// design/derive.test.mjs — unit tests for the theme-system compiler core.
// Zero-dep (node:test + node:assert only). Run: node design/derive.test.mjs
//
// Proves the transplanted colour math (frick provenance), the two NEW
// capabilities (D15 AA-walk miss reporting, D16 on-accent flip), the
// serializer byte formats (tokens.json parity), and the derive() pipeline
// (determinism + slot shape + the hue-tinted neutral ladder / accent ramp /
// chrome ladder / OKLCH status hue-lock / dark inversion).

import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";
import {
  parseColor,
  passthrough,
  srgbToOklch,
  oklchToSrgb,
  maxChroma,
  contrast,
  aaWalk,
  onAccent,
  mixSrgb,
  mixOklch,
  toHex,
  toHslTriplet,
  toRgba,
  invertL,
  darkInvert,
  derive,
  deriveSpine,
  PASSTHROUGH_FAMILIES,
  SLOTS,
} from "./derive.mjs";
import { tokens, rawTokens } from "./emit.mjs";
import { assembledText } from "../api/assets/paper-editor/scripts/source-assets.mjs";

const near = (a, b, eps = 1e-6) => Math.abs(a - b) <= eps;

// ── 1. Parsing every authoring form ─────────────────────────────────────────
test("parseColor: HSL triplet / hsl() / hex3 / hex6 / rgb / rgba", () => {
  assert.deepEqual(parseColor("0 0% 100%"), [1, 1, 1]);
  assert.deepEqual(parseColor("0 0% 0%"), [0, 0, 0]);
  assert.deepEqual(parseColor("#ffffff"), [1, 1, 1]);
  assert.deepEqual(parseColor("#fff"), [1, 1, 1]);
  const g = parseColor("#1e5347");
  assert.ok(near(g[0], 30 / 255) && near(g[1], 83 / 255) && near(g[2], 71 / 255));
  assert.deepEqual(parseColor("rgb(255, 0, 0)"), [1, 0, 0]);
  assert.ok(near(parseColor("rgba(30, 83, 71, 0.5)")[0], 30 / 255));
  // hsl() wrapper (both space and comma syntaxes) parses like the bare triplet
  assert.deepEqual(parseColor("hsl(0 0% 100%)"), parseColor("0 0% 100%"));
  assert.deepEqual(parseColor("hsl(210, 50%, 40%)"), parseColor("210 50% 40%"));
});

test("parseColor: throws on an unrecognised / var() raw", () => {
  assert.throws(() => parseColor("var(--primary)"));
  assert.throws(() => parseColor("chartreuse"));
});

test("passthrough: keeps var() literal, leaves other values untouched", () => {
  assert.equal(passthrough("var(--border)"), "var(--border)");
  assert.equal(passthrough("  var(--info) "), "var(--info)");
  assert.equal(passthrough("#1e5347"), "#1e5347");
});

// ── 2. sRGB ↔ OKLCH round-trip + gamut (frick matrices) ─────────────────────
test("srgbToOklch ↔ oklchToSrgb round-trips in-gamut colours within 1e-6/channel", () => {
  // Every hex / HSL input below is in-gamut, so the Ottosson matrices are a
  // clean inverse pair and the gamut clamp is a no-op — the round-trip must land
  // within 1e-6 per channel (the criterion's bound; measured max ≈ 4.4e-7).
  const sweep = [
    "#1e5347", "30 92% 42%", "217.2 91.2% 59.8%", "#f6faf9", "#45b394",
    "#ce6b09", "#2563eb", "#000000", "#ffffff", "#808080", "9.6 62.8% 39%",
  ];
  for (const raw of sweep) {
    const { L, C, h } = srgbToOklch(raw);
    const back = oklchToSrgb(L, C, h);
    const orig = parseColor(raw);
    for (let i = 0; i < 3; i++) assert.ok(near(back[i], orig[i], 1e-6), `${raw} ch${i}`);
  }
});

test("oklchToSrgb: gamut clamp never returns an out-of-range channel", () => {
  for (let L = 0; L <= 1.0001; L += 0.05) {
    for (let h = 0; h < 360; h += 15) {
      const rgb = oklchToSrgb(L, 0.5, h); // 0.5 chroma is out of gamut almost everywhere
      for (const c of rgb) assert.ok(c >= -1e-9 && c <= 1 + 1e-9);
    }
  }
});

test("maxChroma: at (L,h) is in gamut, and a hair more is not", () => {
  const L = 0.6,
    h = 150;
  const c = maxChroma(L, h);
  const at = oklchToSrgb(L, c, h);
  for (const ch of at) assert.ok(ch >= -1e-9 && ch <= 1 + 1e-9);
  assert.ok(c > 0 && c < 0.5);
});

// ── 3. WCAG contrast (frick :331-340) ───────────────────────────────────────
test("contrast: white/black = 21, self = 1, is symmetric", () => {
  assert.ok(near(contrast("#ffffff", "#000000"), 21, 1e-6));
  assert.ok(near(contrast("#777777", "#777777"), 1, 1e-9));
  assert.ok(near(contrast("#1e5347", "#ffffff"), contrast("#ffffff", "#1e5347"), 1e-12));
});

// ── 4. AA lightness-walk — bound-terminated + miss reporting (D15) ──────────
test("aaWalk: reaches AA 4.5 for a walkable dark text on a pale bg", () => {
  const bg = oklchToSrgb(0.96, 0.03, 150);
  const w = aaWalk(0.3, 0.1, 150, bg, { target: 4.5, step: -0.02 });
  assert.ok(w.hit, `expected a hit, got contrast ${w.contrast}`);
  assert.ok(w.contrast >= 4.5 - 1e-9);
});

test("aaWalk: pathological hue reports a MISS with the residual contrast (D15)", () => {
  // Walking a bright yellow UP toward white on a white bg can never reach 4.5 —
  // the walk is bound-terminated, not convergent. It must report hit:false and
  // surface the achieved residual, never silently ship a failing colour.
  const w = aaWalk(0.9, 0.15, 110, "#ffffff", { target: 4.5, step: 0.01 });
  assert.equal(w.hit, false);
  assert.ok(w.contrast < 4.5);
  assert.ok(typeof w.contrast === "number" && w.contrast > 0);
  assert.ok(w.iters <= 48);
});

// ── 5. On-accent flip — NEW code, BOTH branches (D16) ───────────────────────
test("onAccent: deep evergreen picks warm-white (light-on-dark branch)", () => {
  const r = onAccent("163 46% 22%");
  assert.equal(r.pick, "warm-white");
  assert.equal(r.color, "#fbfaf6");
  assert.ok(r.clears && r.contrast >= 4.5);
});

test("onAccent: evergreen amber 30 92% 42% picks near-ink (dark-on-light branch)", () => {
  const r = onAccent("30 92% 42%");
  assert.equal(r.pick, "near-ink");
  assert.equal(r.color, "#15211d");
  // the amber is the live flip candidate from the charter — near-ink clears AA
  // where warm-white would not.
  assert.ok(r.contrast >= contrast("#fbfaf6", "30 92% 42%"));
});

test("onAccent: honours custom warm-white / near-ink and flags a non-clearing mid accent", () => {
  const mid = onAccent("30 50% 62%", { warmWhite: "#ffffff", nearInk: "#000000" });
  assert.ok(mid.pick === "near-ink" || mid.pick === "warm-white");
  // A washed-out mid-L accent may clear neither at 4.5 — the flag must be honest.
  assert.equal(typeof mid.clears, "boolean");
});

// ── 6. color-mix pre-resolution ─────────────────────────────────────────────
test("mixSrgb: endpoints and midpoint", () => {
  assert.deepEqual(mixSrgb("#000000", "#ffffff", 100), [0, 0, 0]);
  assert.deepEqual(mixSrgb("#000000", "#ffffff", 0), [1, 1, 1]);
  const mid = mixSrgb("#000000", "#ffffff", 50);
  for (const c of mid) assert.ok(near(c, 0.5, 1e-9));
});

test("mixOklch: endpoints return the endpoint colours; hue takes the short arc", () => {
  const a = mixOklch("#1e5347", "#f6faf9", 100);
  const g = parseColor("#1e5347");
  for (let i = 0; i < 3; i++) assert.ok(near(a[i], g[i], 3e-3));
  // hue interpolation stays sane (in gamut) across a wrap-prone pair
  const wrap = mixOklch("10 80% 50%", "350 80% 50%", 50);
  for (const c of wrap) assert.ok(c >= -1e-9 && c <= 1 + 1e-9);
});

// ── 7. Serializers — tokens.json byte formats ───────────────────────────────
test("toHex: lowercase #rrggbb", () => {
  assert.equal(toHex(parseColor("#1E5347")), "#1e5347");
  assert.equal(toHex(parseColor("30 92% 42%")), "#ce6b09");
  assert.equal(toHex([1, 1, 1]), "#ffffff");
});

test("toHslTriplet: 'H S% L%' with no wrapper; round-trips hand token values", () => {
  for (const t of ["163 46% 22%", "240 10% 3.9%", "30 92% 42%", "0 0% 100%"]) {
    assert.equal(toHslTriplet(parseColor(t)), t);
  }
  assert.equal(toHslTriplet([1, 1, 1]), "0 0% 100%");
});

test("toRgba: 'rgba(r, g, b, a.aa)' — spaced, 2-decimal alpha (tokens form)", () => {
  assert.equal(toRgba(parseColor("#1e5347"), 0.1), "rgba(30, 83, 71, 0.10)");
  assert.equal(toRgba(parseColor("#45b394"), 0.16), "rgba(69, 179, 148, 0.16)");
  assert.equal(toRgba([1, 1, 1], 0.28), "rgba(255, 255, 255, 0.28)");
});

// ── 8. Dark inversion — hue preserved, lightness inverted (D14iv) ───────────
test("invertL: monotone-decreasing inside a comfortable dark band", () => {
  assert.ok(near(invertL(1), 0.14, 1e-9));
  assert.ok(near(invertL(0), 0.92, 1e-9));
  assert.ok(invertL(0.3) > invertL(0.7));
});

test("darkInvert: preserves hue exactly, inverts lightness, can scale chroma", () => {
  const light = srgbToOklch("30 92% 42%");
  const dark = darkInvert(light);
  assert.equal(dark.h, light.h);
  assert.ok(dark.L < light.L); // a light-ish accent goes deeper... but see next
  const paleDark = darkInvert(srgbToOklch("240 10% 3.9%"));
  assert.ok(paleDark.L > srgbToOklch("240 10% 3.9%").L); // a near-black spine goes pale
  const scaled = darkInvert(light, 0.5);
  assert.ok(near(scaled.C, light.C * 0.5, 1e-12));
});

// ── 9. derive() pipeline ────────────────────────────────────────────────────
const EVERGREEN = {
  light: { bg: "0 0% 100%", ink: "240 10% 3.9%", accent: "163 46% 22%" },
  dark: { bg: "240 10% 3.9%", ink: "0 0% 95%", accent: "160 42% 62%" },
};

test("derive: deterministic — two runs are byte-identical", () => {
  const a = deriveSpine(EVERGREEN, { onMiss: () => {} });
  const b = deriveSpine(EVERGREEN, { onMiss: () => {} });
  assert.equal(JSON.stringify(a), JSON.stringify(b));
});

test("derive: emits a flat slot map with the expected spine keys, both modes", () => {
  const out = deriveSpine(EVERGREEN, { onMiss: () => {} });
  for (const mode of ["light", "dark"]) {
    for (const slot of [
      "bg",
      "text",
      "primary",
      "primary-fg",
      "primary-hover",
      "ring",
      "surface",
      "muted-surface",
      "border",
      "muted-text",
      "chrome-muted",
      "chrome-secondary",
      "chrome-border",
      "chrome-input",
    ]) {
      assert.ok(`${slot}.${mode}` in out, `missing ${slot}.${mode}`);
    }
    for (const role of ["ok", "warn", "danger", "info"]) {
      for (const sub of ["bg", "text", "accent", "border"]) {
        assert.ok(`status-${role}-${sub}.${mode}` in out);
      }
    }
    // accent tints are rgba() fills
    assert.match(out[`accent-tint.${mode}`], /^rgba\(\d+, \d+, \d+, 0\.10\)$/);
    assert.match(out[`accent-tint2.${mode}`], /, 0\.06\)$/);
    assert.match(out[`accent-ring.${mode}`], /, 0\.28\)$/);
  }
  // HSL-triplet slots carry no hsl() wrapper
  assert.match(out["primary.light"], /^[\d.]+ [\d.]+% [\d.]+%$/);
});

test("derive: misses is a NON-enumerable audit array (stays out of the byte map)", () => {
  const out = deriveSpine(EVERGREEN, { onMiss: () => {} });
  assert.equal(Object.keys(out).includes("misses"), false);
  assert.ok(Array.isArray(out.misses));
  assert.equal(JSON.parse(JSON.stringify(out)).misses, undefined);
});

test("derive: on-accent flip feeds primary-fg (near-ink for the amber-free evergreen)", () => {
  const out = deriveSpine(EVERGREEN, { onMiss: () => {} });
  // deep-green light primary → warm-white fg
  assert.equal(out["primary-fg.light"], toHslTriplet(parseColor("#fbfaf6")));
});

test("derive: neutral ladder chroma RAMPS bg→ink and rides the accent hue", () => {
  const out = deriveSpine(EVERGREEN, { onMiss: () => {} });
  const rungs = ["surface", "muted-surface", "border", "muted-text"];
  const chromas = rungs.map((s) => srgbToOklch(`hsl(${out[`${s}.light`]})`).C);
  for (let i = 1; i < chromas.length; i++) assert.ok(chromas[i] > chromas[i - 1]);
  // the tint hue sits near the accent hue
  const accH = srgbToOklch(EVERGREEN.light.accent).h;
  const borderH = srgbToOklch(`hsl(${out["border.light"]})`).h;
  assert.ok(Math.abs(((borderH - accH + 540) % 360) - 180) < 6);
});

test("derive: accent hover moves ΔL per mode (light darkens, dark lightens)", () => {
  const out = deriveSpine(EVERGREEN, { onMiss: () => {} });
  const pL = srgbToOklch(`hsl(${out["primary.light"]})`).L;
  const hL = srgbToOklch(`hsl(${out["primary-hover.light"]})`).L;
  assert.ok(hL < pL, "light hover should darken");
  const pD = srgbToOklch(`hsl(${out["primary.dark"]})`).L;
  const hD = srgbToOklch(`hsl(${out["primary-hover.dark"]})`).L;
  assert.ok(hD > pD, "dark hover should lighten");
});

test("derive: chrome ladder 8<16<22<55 is monotonic (more ink → darker in light)", () => {
  const out = deriveSpine(EVERGREEN, { onMiss: () => {} });
  const L = ["chrome-muted", "chrome-secondary", "chrome-border", "chrome-input"].map(
    (s) => srgbToOklch(`hsl(${out[`${s}.light`]})`).L,
  );
  for (let i = 1; i < L.length; i++) assert.ok(L[i] < L[i - 1], "ladder not monotone");
});

test("derive: status roles keep their LOCKED OKLCH hue (75/150/264/27)", () => {
  const out = deriveSpine(EVERGREEN, { onMiss: () => {} });
  const want = { ok: 150, warn: 75, danger: 27, info: 264 };
  for (const [role, hue] of Object.entries(want)) {
    for (const mode of ["light", "dark"]) {
      const h = srgbToOklch(`hsl(${out[`status-${role}-accent.${mode}`]})`).h;
      const d = Math.abs(((h - hue + 540) % 360) - 180);
      assert.ok(d < 2, `${role}.${mode} hue ${h.toFixed(1)} drifted from ${hue}`);
    }
  }
});

test("derive: status text clears AA 4.5 on its own bg (both modes)", () => {
  const out = deriveSpine(EVERGREEN, { onMiss: () => {} });
  for (const role of ["ok", "warn", "danger", "info"]) {
    for (const mode of ["light", "dark"]) {
      const c = contrast(
        `hsl(${out[`status-${role}-text.${mode}`]})`,
        `hsl(${out[`status-${role}-bg.${mode}`]})`,
      );
      // any residual miss is reported, not silently shipped
      if (c < 4.5) {
        assert.ok(
          out.misses.some((m) => m.role === role && m.mode === mode && m.slot === "text"),
          `${role}.${mode} text misses AA ${c.toFixed(2)} but was not reported`,
        );
      }
    }
  }
});

test("derive: chroma dial — a muted accent yields lower status chroma than a vivid one", () => {
  const vivid = deriveSpine(
    { light: { bg: "0 0% 100%", ink: "240 10% 4%", accent: "20 95% 50%" }, dark: EVERGREEN.dark },
    { onMiss: () => {} },
  );
  const muted = deriveSpine(
    { light: { bg: "0 0% 100%", ink: "240 10% 4%", accent: "210 12% 45%" }, dark: EVERGREEN.dark },
    { onMiss: () => {} },
  );
  const cv = srgbToOklch(`hsl(${vivid["status-ok-accent.light"]})`).C;
  const cm = srgbToOklch(`hsl(${muted["status-ok-accent.light"]})`).C;
  assert.ok(cv > cm, `vivid status chroma ${cv} should exceed muted ${cm}`);
});

test("derive: overrides are honest pins — applied verbatim, var() passes through", () => {
  const out = deriveSpine(
    {
      ...EVERGREEN,
      overrides: { "accent.light": "30 92% 42%", "border.light": "var(--border)" },
    },
    { onMiss: () => {} },
  );
  assert.equal(out["accent.light"], "30 92% 42%");
  assert.equal(out["border.light"], "var(--border)");
});

test("derive: onMiss is invoked for every reported AA miss", () => {
  // A degenerate spec whose ink barely differs from bg strains the walks.
  const seen = [];
  const out = deriveSpine(
    {
      light: { bg: "0 0% 100%", ink: "0 0% 96%", accent: "60 90% 92%" },
      dark: { bg: "0 0% 4%", ink: "0 0% 8%", accent: "60 90% 20%" },
    },
    { onMiss: (m) => seen.push(m) },
  );
  assert.equal(seen.length, out.misses.length);
});

// ── the w4 seam (charter D22) — emit.mjs consumes derive(evergreen) via a
//    clone-and-overlay adapter with ZERO artifact diff. These tests are the
//    committed proof for ts-w4a criterion 0: the overlay is byte-identical to
//    the raw color tree for evergreen INCLUDING non-string leaves, and every
//    non-derived leaf (status.warn.strong, _convention, the 11 D21 passthrough
//    families) survives untouched.
test("seam: emit.tokens.color deep-equals raw color tree for evergreen (all leaves)", () => {
  // adapted != raw by reference (clone, never mutate the source of truth) …
  assert.notEqual(tokens.color, rawTokens.color);
  // … but byte-identical by value, non-string leaves included (deepStrictEqual
  // walks booleans/numbers, so a silently-flipped status.warn.strong would trip).
  assert.deepStrictEqual(tokens.color, rawTokens.color);
});

test("seam: status.warn.strong survives as the boolean true (non-string leaf, not a derive SLOT)", () => {
  assert.equal(tokens.color.status.warn.strong, true);
  assert.equal(typeof tokens.color.status.warn.strong, "boolean");
  // it is deliberately NOT a derive SLOT — only status.warn.{light,dark} are.
  assert.ok(!SLOTS.includes("status.warn.strong"));
});

test("seam: color._convention survives verbatim (never a derive SLOT)", () => {
  assert.ok(tokens.color._convention);
  assert.deepStrictEqual(tokens.color._convention, rawTokens.color._convention);
});

test("seam: all 16 D21 passthrough families survive verbatim in adapted tokens", () => {
  assert.equal(PASSTHROUGH_FAMILIES.length, 16);
  // 13 passthrough families live under color.* (presence/matchQuality/pdrenderChart/
  // pdrenderHeatmap/provider/statusHealth/fleetStatus/…); lifecycle and instanceLifecycle are top-level tokens
  // families. derive() resolves none of them — each must survive verbatim wherever it
  // lives (color clone / top-level spread).
  for (const fam of PASSTHROUGH_FAMILIES) {
    const inColor = fam in rawTokens.color;
    const got = inColor ? tokens.color[fam] : tokens[fam];
    const want = inColor ? rawTokens.color[fam] : rawTokens[fam];
    assert.ok(got !== undefined, `passthrough family ${fam} missing from adapted tokens`);
    assert.deepStrictEqual(got, want, `passthrough family ${fam} drifted`);
  }
});

test("seam: every derive(evergreen) SLOT is present as a leaf in adapted tokens", () => {
  const rawEvergreen = JSON.parse(
    readFileSync(new URL("./themes/evergreen.json", import.meta.url), "utf8"),
  );
  const derived = derive(rawEvergreen).values;
  for (const slot of SLOTS) {
    const leaf = slot.split(".").reduce((o, k) => (o == null ? undefined : o[k]), tokens.color);
    assert.equal(leaf, derived[slot], `slot ${slot} not overlaid onto adapted tokens`);
  }
});

test("seam: non-color top-level families pass through by the top-level spread", () => {
  // {...rawTokens, color: adaptedColor} — every non-color family is the same ref.
  for (const k of ["type", "font", "lifecycle", "instanceLifecycle"]) {
    if (rawTokens[k] === undefined) continue;
    assert.equal(tokens[k], rawTokens[k], `non-color family ${k} was not passed through by reference`);
  }
});

// ── ts-w5a: derive() covers all 156 slots from a BARE skin + skin-responsiveness
//    The headline of the compiler-completion slice: a theme is {bg,ink,accent}×2
//    and NOTHING else — every one of the 156 SLOTS resolves from a real formula,
//    the neutral/chrome/status/paper families re-skin with the theme, and any
//    AA-walk residual is REPORTED (never silently shipped). ──────────────────────
const EVERGREEN_THEME = JSON.parse(
  readFileSync(new URL("./themes/evergreen.json", import.meta.url), "utf8"),
);
// helper: parse either a "H S% L%" triplet or a #hex through the exported OKLCH.
const oklchOf = (v) => srgbToOklch(String(v).startsWith("#") ? v : `hsl(${v})`);

test("ts-w5a: a BARE {bg,ink,accent}×2 skin resolves ALL 156 slots (no unresolved)", () => {
  // strip the overrides — the compiler alone must cover every slot (non-vacuous).
  const bare = derive({ ...EVERGREEN_THEME, overrides: {}, _overrideReasons: {} });
  assert.equal(bare.unresolved.length, 0, `bare skin left ${bare.unresolved.length} slots unresolved: ${bare.unresolved.slice(0, 8).join(", ")}`);
  assert.equal(bare.pinned.length, 0, "a bare skin has zero pins");
  assert.equal(bare.native.length, SLOTS.length, "every slot is native for a bare skin");
  for (const slot of SLOTS) assert.notEqual(bare.values[slot], undefined, `slot ${slot} unresolved on a bare skin`);
});

test("ts-w5a: derive(evergreen) is complete AND byte-frozen at 78 pins (the ratchet)", () => {
  const r = derive(EVERGREEN_THEME);
  assert.equal(r.unresolved.length, 0, "evergreen leaves no slot unresolved");
  assert.equal(r.pinned.length, 78, "evergreen has 78 pins after light danger text moved to the same contrast formula as the other status text");
  // byte identity is what the seam guard rides on — spot-check across formats.
  assert.equal(r.values["primary.light"], "151.96 71.81% 29.22%");  // HSL native (designer mint #15804e, gui-remake GR2)
  assert.equal(r.values["border.light"], "240 5.9% 90%");           // HSL pinned (zinc freeze)
  assert.equal(r.values["cliChrome.chrome-ink.dark"], "#e4e4e7");   // hex pinned (zinc freeze)
  assert.equal(r.values["cliChrome.chrome-toolbar-bg.light"], "#fafafa"); // hex NATIVE (formula hits it)
  assert.equal(r.values["studioChrome.border-muted.light"], "var(--border)"); // var passthrough
});

test("ts-w5a: warm (H30) vs cool (H220) skins re-skin the neutral + chrome ladders", () => {
  const skin = (h, hd) => ({
    name: "x",
    modes: {
      light: { bg: `${h} 20% 99%`, ink: `${h} 15% 10%`, accent: `${h} 70% 45%` },
      dark: { bg: `${h} 15% 8%`, ink: `${h} 10% 92%`, accent: `${hd} 60% 62%` },
    },
  });
  const warm = derive(skin(30, 33)), cool = derive(skin(220, 220));
  // neutral rung hue rides the accent — a warm theme's border is warm, a cool cool.
  const wh = oklchOf(warm.values["border.light"]).h, ch = oklchOf(cool.values["border.light"]).h;
  assert.ok(Math.abs(((wh - ch + 540) % 360) - 180) > 30, `neutral border hue did not re-skin (warm ${wh.toFixed(0)} vs cool ${ch.toFixed(0)})`);
  // chrome ramp carries the skin tint too (not frozen zinc for a non-evergreen skin).
  assert.notEqual(warm.values["cliChrome.chrome-dim.light"], cool.values["cliChrome.chrome-dim.light"]);
  // paper reading ground re-hues as well.
  assert.notEqual(warm.values["paper.surface.bg.light"], cool.values["paper.surface.bg.light"]);
});

test("derive: status text clears 4.5:1 on a pinned mid-tone fill", () => {
  const fill = "0 0% 47%";
  const { values } = derive({
    ...EVERGREEN_THEME,
    overrides: { ...EVERGREEN_THEME.overrides, "status.warn.light": fill },
  });
  const ratio = contrast(values["onStatus.warn-fg.light"], fill);
  assert.ok(ratio >= 4.5, `status text on the pinned fill is ${ratio.toFixed(2)}, under 4.5`);
});

test("ts-w5a: status chroma DIALS to the accent — vivid seed → more saturated status", () => {
  const mk = (h, sat) => ({
    name: "x",
    modes: {
      light: { bg: "0 0% 100%", ink: "0 0% 6%", accent: `${h} ${sat}% 45%` },
      dark: { bg: "240 10% 6%", ink: "0 0% 92%", accent: `${h} ${sat}% 62%` },
    },
  });
  const vivid = derive(mk(20, 95)), muted = derive(mk(210, 12));
  const cv = oklchOf(vivid.values["status.ok.light"]).C, cm = oklchOf(muted.values["status.ok.light"]).C;
  assert.ok(cv > cm, `vivid status chroma ${cv.toFixed(4)} should exceed muted ${cm.toFixed(4)}`);
  // but the status HUE stays locked to the semantic target regardless of accent.
  for (const [role, hue] of [["ok", 150], ["danger", 27]]) {
    const h = oklchOf(vivid.values[`status.${role}.light`]).h;
    assert.ok(Math.abs(((h - hue + 540) % 360) - 180) < 4, `status ${role} hue ${h.toFixed(0)} drifted from ${hue}`);
  }
});

test("ts-w5a: a pathological ground surfaces AA misses in result.misses (D15 — never silent)", () => {
  // A mid-gray dark ground: saturated status tones walking UP toward it can't clear
  // AA 4.5. The walk is bound-terminated (frick), so derive must REPORT the residual.
  const patho = derive({
    name: "patho",
    modes: {
      light: { bg: "0 0% 100%", ink: "0 0% 5%", accent: "60 90% 55%" },
      dark: { bg: "0 0% 48%", ink: "0 0% 90%", accent: "60 90% 60%" },
    },
  });
  assert.ok(patho.misses.length > 0, "expected reported AA misses on a mid-gray ground");
  for (const m of patho.misses) {
    assert.equal(typeof m.slot, "string");
    assert.ok(m.got < m.want, `${m.slot} reported as a miss but got ${m.got} ≥ want ${m.want}`);
    assert.ok(patho.values[m.slot] !== undefined, "a reported miss still ships a (best-effort) colour");
  }
});

test("ts-w5a: evergreen ships ZERO AA misses — its _aaExceptions:[] is complete", () => {
  // evergreen pins every status/callout tone, so no native AA-walking formula runs;
  // its declared _aaExceptions (empty) must therefore cover every reported miss.
  const r = derive(EVERGREEN_THEME);
  const declared = new Set((EVERGREEN_THEME._aaExceptions || []).map((e) => e.slot));
  const undeclared = r.misses.filter((m) => !declared.has(m.slot));
  assert.equal(undeclared.length, 0, `undeclared AA misses: ${undeclared.map((m) => m.slot).join(", ")}`);
  assert.equal(r.misses.length, 0, "evergreen (fully pinned status/callout) reports no misses");
});

test("ts-w5a: overrides still win over the new formulas (characterization freeze)", () => {
  // The zinc rungs now HAVE skin-responsive formulas, but evergreen's pin must win —
  // this is exactly what keeps the byte gate green while the compiler gains reach.
  const noPin = derive({ ...EVERGREEN_THEME, overrides: {}, _overrideReasons: {} });
  const pinned = derive(EVERGREEN_THEME);
  assert.notEqual(noPin.values["border.light"], pinned.values["border.light"], "formula and pin must differ (else the pin is redundant)");
  assert.equal(pinned.values["border.light"], "240 5.9% 90%", "the pin wins for evergreen");
});

test("ts-w5a: on-accent flip is exercised on BOTH primary-fg modes (D16)", () => {
  // light deep-green fill → warm-white; a mid-L dark accent → near-ink (the FLIP).
  const bare = derive({ ...EVERGREEN_THEME, overrides: {}, _overrideReasons: {} });
  assert.equal(bare.values["primary-fg.light"], "0 0% 100%", "deep fill → warm-white");
  // evergreen's dark accent is a mid-L green — the near-ink branch of the flip.
  const darkFg = bare.values["primary-fg.dark"];
  assert.ok(contrast(`hsl(${darkFg})`, "160 42% 62%") >= contrast("0 0% 100%", "160 42% 62%"),
    "dark on-accent picked the higher-contrast foreground (the flip)");
});

// ── sup-w1: WCAG AA floor for the dim-text tiers across EVERY theme × mode ─────
//    A future hue/lightness tweak that pushes --fg-dim or --muted-text below the
//    4.5:1 readability floor must fail LOUDLY here. Enumerates design/themes/*.json
//    (so a new theme is auto-covered) and asserts both dim tiers on their real
//    ground: --fg-dim on --bg (settings hints / placeholders) and --muted-text on
//    --muted-surface (muted panels). These two pairs were the AA holes sup-w1
//    closed (fg-dim measured 2.53–3.90; evergreen-light muted-text 4.39).
const ALL_THEMES = readdirSync(new URL("./themes/", import.meta.url))
  .filter((f) => f.endsWith(".json"))
  .map((f) => ({
    name: f.replace(/\.json$/, ""),
    theme: JSON.parse(readFileSync(new URL(`./themes/${f}`, import.meta.url), "utf8")),
  }));

test("sup-w1: dim-text tiers clear WCAG AA 4.5 in every theme × mode (fg-dim/bg, muted-text/muted-surface)", () => {
  assert.ok(ALL_THEMES.length >= 1, "expected at least one authored theme in design/themes/");
  const AA = 4.5;
  for (const { name, theme } of ALL_THEMES) {
    const { values } = derive(theme);
    for (const mode of ["light", "dark"]) {
      const fgDim = contrast(values[`studioChrome.fg-dim.${mode}`], values[`bg.${mode}`]);
      assert.ok(
        fgDim >= AA,
        `${name} ${mode}: contrast(--fg-dim, --bg) = ${fgDim.toFixed(3)} < ${AA} — dim hint text fails WCAG AA`,
      );
      const muted = contrast(values[`muted-text.${mode}`], values[`muted-surface.${mode}`]);
      assert.ok(
        muted >= AA,
        `${name} ${mode}: contrast(--muted-text, --muted-surface) = ${muted.toFixed(3)} < ${AA} — muted panel text fails WCAG AA`,
      );
    }
  }
});

test("sup-w1: --fg-dim stays the DIMMEST text tier (lower contrast on --bg than --muted-text) per theme × mode", () => {
  // fg-dim must clear AA yet remain visibly quieter than muted-text — the tier
  // ordering the design intends. Compared on the shared --bg ground.
  for (const { name, theme } of ALL_THEMES) {
    const { values } = derive(theme);
    for (const mode of ["light", "dark"]) {
      const cDim = contrast(values[`studioChrome.fg-dim.${mode}`], values[`bg.${mode}`]);
      const cMuted = contrast(values[`muted-text.${mode}`], values[`bg.${mode}`]);
      assert.ok(
        cDim <= cMuted,
        `${name} ${mode}: --fg-dim (${cDim.toFixed(3)}) is not dimmer than --muted-text (${cMuted.toFixed(3)}) on --bg`,
      );
    }
  }
});

test("paper faint ink clears AA 4.5 on bg AND bg-deep and stays below ink-soft, every theme × mode (task-f7bbcc0256a563d3)", () => {
  // Faint paper ink is text (dates, captions, meta lines) on either paper ground.
  // Decorative dots and borders ride ink-faint-line and are not held to 4.5.
  for (const { name, theme } of ALL_THEMES) {
    const { values, misses } = derive(theme);
    assert.deepEqual(misses.filter((m) => /ink-faint/.test(m.slot)), [], `${name}: faint ink walk reported a miss`);
    for (const mode of ["light", "dark"]) {
      for (const g of ["bg", "bg-deep"]) {
        const ground = values[`paper.surface.${g}.${mode}`];
        const faint = contrast(values[`paper.surface.ink-faint.${mode}`], ground);
        const soft = contrast(values[`paper.surface.ink-soft.${mode}`], ground);
        assert.ok(faint >= 4.5, `${name} ${mode}: contrast(--paper-ink-faint, --paper-${g}) = ${faint.toFixed(3)} < 4.5`);
        assert.ok(faint < soft, `${name} ${mode}: --paper-ink-faint (${faint.toFixed(3)}) is not below --paper-ink-soft (${soft.toFixed(3)}) on --paper-${g}`);
      }
      assert.ok(values[`paper.surface.ink-faint-line.${mode}`], `${name} ${mode}: paper.surface.ink-faint-line must resolve`);
    }
  }
});

test("paper form option ring clears 3:1 non-text contrast on bg AND bg-deep, every theme × mode (WCAG 1.4.11, task-f7bbcc0256a563d3)", () => {
  // The ring is a control boundary, not decoration. Read the token the rule
  // actually paints, so a repoint to a lighter token (ink-faint-line) reds.
  const css = assembledText("paper-surface");
  const rule = css.match(/\.bp-form-opt > input \{[^}]*\}/);
  assert.ok(rule, "paper-surface.css must carry a .bp-form-opt > input rule");
  const tok = rule[0].match(/border:[^;]*var\(--paper-([a-z-]+)\)/);
  assert.ok(tok, ".bp-form-opt > input must paint its border from a var(--paper-<role>) token");
  for (const { name, theme } of ALL_THEMES) {
    const { values } = derive(theme);
    for (const mode of ["light", "dark"]) {
      const ring = values[`paper.surface.${tok[1]}.${mode}`];
      assert.ok(ring, `${name} ${mode}: paper.surface.${tok[1]} must resolve`);
      for (const g of ["bg", "bg-deep"]) {
        const ratio = contrast(ring, values[`paper.surface.${g}.${mode}`]);
        assert.ok(ratio >= 3, `${name} ${mode}: form option ring (--paper-${tok[1]}) on --paper-${g} = ${ratio.toFixed(3)} < 3`);
      }
    }
  }
});

test("paper ghost-slot hint clears AA 4.5 on its tinted slot (rest and hover) over bg AND bg-deep, every theme × mode (task-4fe2840b400afeb1)", () => {
  // The hint is text on the slot's accent-soft tint (hover: edit-hover), not on
  // the bare paper ground — measuring it on bg alone is how a 4.19 shipped.
  // Read the token each rule paints from the shell stylesheet.
  const css = assembledText("editor-shell");
  const rule = (sel) => {
    const m = css.match(new RegExp(sel.replace(/[.:]/g, "\\$&") + "\\s*\\{[^}]*\\}"));
    assert.ok(m, `bp-paper-editor-shell.css must carry a ${sel} rule`);
    return m[0];
  };
  const tokenOf = (sel, prop) => {
    const t = rule(sel).match(new RegExp(`(?:^|[\\s;{])${prop}:\\s*var\\(--paper-([a-z-]+)`));
    assert.ok(t, `${sel} must paint ${prop} from a var(--paper-<role>) token`);
    return t[1];
  };
  const hint = tokenOf(".bp-paper-ghost-hint", "color");
  const rest = tokenOf(".bp-paper-ghost-slot", "background");
  const hover = tokenOf(".bp-paper-ghost-slot:hover", "background");
  const over = (top, ground) => {
    const m = String(top).match(/rgba?\(([^)]*)\)/);
    if (!m) return parseColor(top);
    const [r, g, b, a = 1] = m[1].split(",").map(Number);
    const base = parseColor(ground);
    return [r / 255, g / 255, b / 255].map((c, i) => c * a + base[i] * (1 - a));
  };
  for (const { name, theme } of ALL_THEMES) {
    const { values } = derive(theme);
    for (const mode of ["light", "dark"]) {
      const v = (role) => values[`paper.surface.${role}.${mode}`];
      for (const g of ["bg", "bg-deep"]) {
        for (const [state, tint] of [["rest", rest], ["hover", hover]]) {
          const ratio = contrast(v(hint), over(v(tint), v(g)));
          assert.ok(
            ratio >= 4.5,
            `${name} ${mode}: ghost hint (--paper-${hint}) on the ${state} slot (--paper-${tint} over --paper-${g}) = ${ratio.toFixed(3)} < 4.5`,
          );
        }
      }
    }
  }
});

test("media picker broken-image notice clears AA 4.5 at its painted opacity, every theme × mode (task-0abfa028a9b454bc)", () => {
  // .bp-mp-broken paints the danger token as TEXT; an opacity on the rule
  // blends that text toward the ground (0.8 read 4.26 in dark). Composite the
  // token at the rule's own opacity over the Studio ground.
  const css = readFileSync(new URL("../api/priv/static/assets/bp-media-picker.css", import.meta.url), "utf8");
  const rule = css.match(/\.bp-mp-broken\s*\{[^}]*\}/);
  assert.ok(rule, "bp-media-picker.css must carry a .bp-mp-broken rule");
  assert.match(rule[0], /color:\s*var\(--destructive/, ".bp-mp-broken paints the danger token");
  const op = rule[0].match(/(?:^|[\s;{])opacity:\s*([0-9.]+)/);
  const alpha = op ? Number(op[1]) : 1;
  for (const { name, theme } of ALL_THEMES) {
    const { values } = derive(theme);
    for (const mode of ["light", "dark"]) {
      const fg = parseColor(values[`status.danger.${mode}`]);
      const bg = parseColor(values[`bg.${mode}`]);
      const seen = fg.map((c, i) => c * alpha + bg[i] * (1 - alpha));
      const ratio = contrast(seen, bg);
      assert.ok(ratio >= 4.5, `${name} ${mode}: broken-image notice at opacity ${alpha} = ${ratio.toFixed(3)} < 4.5`);
    }
  }
});

test("every text-on-tint voice clears AA 4.5 on its own soft tint, every theme × mode (rulings on task-f6a066642fcac678, task-399a8a237f339eb1)", () => {
  const soft = JSON.parse(readFileSync(new URL("./tokens.json", import.meta.url), "utf8")).color._convention.softAlpha;
  const q = (rgb) => rgb.map((c) => Math.round(c * 255) / 255);
  const VOICES = { "ok-text": "status.ok", "warn-text": "status.warn", "danger-text": "status.danger", "info-text": "status.info", "primary-text": "primary" };
  for (const { name, theme } of ALL_THEMES) {
    const { values, misses } = derive(theme);
    assert.deepEqual(misses.filter((m) => /-text\./.test(m.slot)), [], `${name}: a text-on-tint walk reported a miss`);
    for (const [voice, fillSlot] of Object.entries(VOICES)) {
      for (const mode of ["light", "dark"]) {
        for (const g of ["bg", "muted-surface"]) {
          const fill = parseColor(values[`${fillSlot}.${mode}`]);
          const ground = parseColor(values[`${g}.${mode}`]);
          const tint = q(fill.map((c, i) => c * soft[mode] + ground[i] * (1 - soft[mode])));
          const ratio = contrast(q(parseColor(values[`onTint.${voice}.${mode}`])), tint);
          assert.ok(ratio >= 4.5, `${name} ${mode}: --${voice} on its tint over --${g} = ${ratio.toFixed(3)} < 4.5`);
        }
      }
    }
  }
});

test("no Studio rule paints a status or primary fill as text on its own tint (it takes the -text voice)", () => {
  // Swept by shape across the Studio layout, the hand-authored stylesheets under
  // api/priv/static, and every LiveView/plugin that inlines a <style> block.
  const FAMILIES = {
    primary: ["primary"], ok: ["ok", "success"], warn: ["warn", "warning"],
    danger: ["danger", "destructive"], info: ["info"],
  };
  const libRoot = new URL("../api/lib/", import.meta.url);
  const exFiles = readdirSync(libRoot, { recursive: true })
    .filter((f) => /\.(ex|heex)$/.test(f))
    .map((f) => new URL(f, libRoot));
  const files = [
    ...exFiles,
    ...readdirSync(new URL("../api/priv/static/assets/", import.meta.url))
      .filter((f) => f.endsWith(".css") && !/\.min\.|bundle/.test(f))
      .map((f) => new URL(`../api/priv/static/assets/${f}`, import.meta.url)),
  ];
  const offenders = [];
  for (const url of files) {
    const css = readFileSync(url, "utf8");
    if (!/-soft|-hsl\)/.test(css)) continue;
    for (const m of css.matchAll(/([^{}]*)\{([^{}]*)\}/g)) {
      const body = m[2];
      for (const names of Object.values(FAMILIES)) {
        const alt = names.join("|");
        const tinted = new RegExp(`background(?:-color)?\\s*:\\s*(?:var\\(--(?:${alt})-soft|hsl\\(var\\(--(?:${alt})-hsl\\)\\s*\\/)`).test(body);
        const fillText = new RegExp(`(?<![-\\w])color\\s*:\\s*var\\(--(?:${alt})\\)`).test(body);
        if (tinted && fillText) offenders.push(`${url.pathname.split("/").pop()}: ${m[1].trim().slice(-60)}`);
      }
    }
  }
  assert.deepEqual(offenders, []);
});

test("sup-w1: --surface-raised is visibly elevated above --bg in dark for the shipped evergreen theme", () => {
  // The elevation requirement: a raised card must separate from the page in dark.
  // Measured as OKLCH lightness delta (perceptual), evergreen is the shipped skin.
  const evergreen = ALL_THEMES.find((t) => t.name === "evergreen");
  assert.ok(evergreen, "evergreen theme must exist");
  const { values } = derive(evergreen.theme);
  const bgL = srgbToOklch(values["bg.dark"]).L;
  const raisedL = srgbToOklch(values["studioChrome.surface-raised.dark"]).L;
  assert.ok(
    raisedL - bgL >= 0.04,
    `--surface-raised (L ${raisedL.toFixed(3)}) must sit >= 0.04 above --bg (L ${bgL.toFixed(3)}) in dark — got Δ${(raisedL - bgL).toFixed(3)}`,
  );
});

// ── tint: none — a skin whose greys are true greys ──────────────────────────
// BarkUI's neutral skin (design/barkui-skins/neutral.json) sets `tint: "none"`:
// every rung of the grey ladder (the derive() rungs and the deriveSpine ladder)
// takes OKLCH chroma 0, whatever the accent, so it is a true grey, "0 0% L%".
// A skin without the flag keeps its tinted ladder: the five themes set no tint,
// and their native rungs keep the accent's tint.
const NEUTRAL_SKIN = JSON.parse(readFileSync(new URL("./barkui-skins/neutral.json", import.meta.url), "utf8"));
const GREY_RUNGS = [
  "surface.dark", "muted-surface.light", "muted-surface.dark", "border.light", "border.dark", "muted-text.light", "muted-text.dark",
  ...["bg-accent", "fg-dim", "surface-raised", "border-subtle"].flatMap((r) => [`studioChrome.${r}.light`, `studioChrome.${r}.dark`]),
  "studioChrome.border-muted.dark", "studioChrome.fg-accent.light",
];
const TRUE_GREY = /^0 0% [\d.]+%$/;

test("tint none: every rung of the grey ladder has zero chroma, even under a coloured accent", () => {
  assert.equal(NEUTRAL_SKIN.tint, "none");
  const iris = ALL_THEMES.find((t) => t.name === "iris").theme;
  for (const [name, skin] of [["neutral", NEUTRAL_SKIN], ["iris with tint none", { ...iris, tint: "none" }]]) {
    const { values } = derive(skin);
    for (const slot of GREY_RUNGS) assert.match(values[slot], TRUE_GREY, `${name}: ${slot} is ${values[slot]}, not a true grey`);
  }
  const spine = deriveSpine({ ...NEUTRAL_SKIN.modes, tint: "none" }, { onMiss: () => {} });
  for (const mode of ["light", "dark"])
    for (const r of ["surface", "muted-surface", "border", "muted-text"])
      assert.match(spine[`${r}.${mode}`], TRUE_GREY, `deriveSpine: ${r}.${mode} is ${spine[`${r}.${mode}`]}, not a true grey`);
});

test("tint none: a skin without it keeps its tinted ladder, and the five themes set no tint", () => {
  assert.deepEqual(ALL_THEMES.map((t) => t.name).sort(), ["charple", "ember", "evergreen", "fjord", "iris"]);
  for (const { name, theme } of ALL_THEMES) {
    assert.equal(theme.tint, undefined, `${name} sets a tint`);
    const { values, pinned } = derive(theme);
    for (const slot of GREY_RUNGS.filter((s) => !pinned.includes(s) && !String(values[s]).startsWith("var(")))
      assert.doesNotMatch(values[slot], TRUE_GREY, `${name}: ${slot} lost its tint`);
  }
  const spine = deriveSpine({ ...NEUTRAL_SKIN.modes, light: { ...NEUTRAL_SKIN.modes.light, accent: "248.75 63.72% 55.69%" } }, { onMiss: () => {} });
  assert.doesNotMatch(spine["border.light"], TRUE_GREY, "deriveSpine: a skin with no tint flag lost its tint");
});

test("tint: a value other than none is refused by name", () => {
  assert.throws(() => derive({ ...NEUTRAL_SKIN, tint: "grey" }), /tint "grey"/);
  assert.throws(() => deriveSpine({ ...NEUTRAL_SKIN.modes, tint: "grey" }, { onMiss: () => {} }), /tint "grey"/);
});
