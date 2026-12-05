/**
 * Tests for the sheet-cell contrast helper. Runs under Node's built-in test
 * runner (`node --test`), which strips TypeScript types at load time in Node
 * v22+. No external test framework needed.
 *
 * Run: `pnpm test` (or `cd web && node --test __tests__/readable-text.test.ts`).
 */

import { test } from "node:test";
import assert from "node:assert/strict";
import { readableText } from "../lib/readable-text.ts";

test("dark hex background gets light text", () => {
  assert.equal(readableText("#111827"), "#f5f5f5");
});

test("light hex background gets dark text", () => {
  assert.equal(readableText("#fde68a"), "#111");
});

test("rgb() black gets light text", () => {
  assert.equal(readableText("rgb(0,0,0)"), "#f5f5f5");
});

test("rgba() white gets dark text", () => {
  assert.equal(readableText("rgba(255, 255, 255, 0.5)"), "#111");
});

test("shorthand hex is parsed", () => {
  assert.equal(readableText("#fff"), "#111");
});

test("unparseable input returns undefined", () => {
  assert.equal(readableText("garbage"), undefined);
  assert.equal(readableText(""), undefined);
});

// Mid-tone fills: dark text has the higher contrast once the fill's luminance
// passes about 0.18, well below the old 0.4 cut-off.
test("mid-tone fills get dark text, the higher-contrast pick", () => {
  assert.equal(readableText("#888888"), "#111");
  assert.equal(readableText("#ff0000"), "#111");
  assert.equal(readableText("#808080"), "#111");
});

test("very dark fills still get light text", () => {
  assert.equal(readableText("#111827"), "#f5f5f5");
  assert.equal(readableText("#000"), "#f5f5f5");
});

const lin = (c: number) => {
  const v = c / 255;
  return v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4;
};
const ratio = (fill: number, text: number) => {
  const a = lin(fill);
  const b = lin(text);
  return (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05);
};

test("every grey fill gets the higher-contrast text colour", () => {
  for (let v = 0; v < 256; v++) {
    const hex = "#" + v.toString(16).padStart(2, "0").repeat(3);
    const want = ratio(v, 0x11) >= ratio(v, 0xf5) ? "#111" : "#f5f5f5";
    assert.equal(readableText(hex), want, hex);
  }
});

// Greys #717171-#7b7b7b reach at most about 4.2-4.5:1 with either colour, so
// the AA floor is checked on the greys either side of that band.
test("grey fills outside the mid band get at least 4.5:1", () => {
  for (let v = 0; v < 256; v++) {
    if (v >= 0x71 && v <= 0x7b) continue;
    const hex = "#" + v.toString(16).padStart(2, "0").repeat(3);
    const text = readableText(hex) === "#111" ? 0x11 : 0xf5;
    assert.ok(ratio(v, text) >= 4.5, `${hex}: ${ratio(v, text).toFixed(2)}`);
  }
});
