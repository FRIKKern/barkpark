import { test } from "node:test";
import assert from "node:assert/strict";
import { pinLabelText, pinRadius } from "../lib/pin-bounds.ts";

test("pin labels keep up to 64 graphemes and elide longer titles", () => {
  assert.equal(pinLabelText("Frognerparken hundeområde"), "Frognerparken hundeområde");
  for (const grapheme of ["a", "🇳🇴", "e\u0301", "🐕‍🦺"]) {
    const limit = grapheme.repeat(64);
    assert.equal(pinLabelText(limit), limit);
    assert.equal(pinLabelText(`${limit}!`), `${limit}…`);
  }
});

test("a very long title paints only its leading text and an ellipsis", () => {
  assert.equal(pinLabelText("x".repeat(1_000_000)), `${"x".repeat(64)}…`);
});

test("pin radii stay between 1 and 8 px without changing normal or lit pins", () => {
  assert.equal(pinRadius(-10), 1);
  assert.equal(pinRadius(0), 1);
  assert.equal(pinRadius(1), 1);
  assert.equal(pinRadius(6), 6);
  assert.equal(pinRadius(6.5), 6.5);
  assert.equal(pinRadius(8), 8);
  assert.equal(pinRadius(100), 8);
});

test("non-finite pin radii fall back to 1 px", () => {
  for (const radius of [NaN, Infinity, -Infinity]) {
    assert.equal(pinRadius(radius), 1);
  }
});
