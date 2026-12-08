/**
 * Tests for `fuzzy.ts` — the finder's search-highlight scorer/renderer. This is
 * a large, previously-untested module; the cases below lock the pure, contract-
 * bearing exports: the tokenizer, the score→colour ramp (monotonic red→green,
 * null below the floor), the quality-label mapping, the term-hit predicate, and
 * the highlighter's text-preservation invariant (segments must reconstruct the
 * input exactly — a highlighter that drops or duplicates text corrupts the row).
 *
 * Run: `pnpm test` (or `cd web && node --test __tests__/fuzzy.test.ts`).
 */

import { test } from "node:test";
import assert from "node:assert/strict";
import {
  words,
  termHitsWords,
  highlightColors,
  qualityLabel,
  highlightSegments,
  MIN_SCORE,
} from "../lib/fuzzy.ts";

/* ── words (tokenizer) ─────────────────────────────────────────────────── */

test("words splits on non-word chars, keeps apostrophes", () => {
  assert.deepEqual(words("hello world"), ["hello", "world"]);
  assert.deepEqual(words("a-b.c"), ["a", "b", "c"]);
  assert.deepEqual(words("it's fine"), ["it's", "fine"]);
});

test("words keeps æ, ø and å inside one word", () => {
  assert.deepEqual(words("Kjøkken og bad"), ["Kjøkken", "og", "bad"]);
  assert.deepEqual(words("blåbær-syltetøy"), ["blåbær", "syltetøy"]);
});

test("words returns [] for empty / whitespace", () => {
  assert.deepEqual(words(""), []);
  assert.deepEqual(words("   \n\t"), []);
});

/* ── highlightColors (score → colour ramp) ─────────────────────────────── */

const hueOf = (c: { light: string } | null): number =>
  Number(c!.light.match(/hsl\((\d+)/)![1]);

test("highlightColors returns null below the score floor", () => {
  assert.equal(highlightColors(MIN_SCORE - 0.01), null);
  assert.equal(highlightColors(0), null);
});

test("highlightColors returns colours at/above the floor", () => {
  assert.notEqual(highlightColors(MIN_SCORE), null);
  assert.notEqual(highlightColors(1), null);
});

test("highlightColors hue climbs red→emerald with the score", () => {
  const lo = hueOf(highlightColors(MIN_SCORE));
  const mid = hueOf(highlightColors(0.7));
  const hi = hueOf(highlightColors(1));
  assert.equal(lo, 0); // worst real match → red
  assert.equal(hi, 162); // exact → emerald
  assert.ok(lo < mid && mid < hi, `hue must be monotonic: ${lo} < ${mid} < ${hi}`);
});

/* ── qualityLabel (kind + score → label) ───────────────────────────────── */

test("qualityLabel names both axes (kind and confidence)", () => {
  assert.equal(qualityLabel("exact", 1), "Exact match");
  assert.equal(qualityLabel("inflection", 0.9), "Strong match");
  assert.equal(qualityLabel("inflection", 0.75), "Solid match");
  assert.equal(qualityLabel("inflection", 0.5), "Related form");
  assert.equal(qualityLabel("verbatim", 0.9), "Strong match");
  assert.equal(qualityLabel("verbatim", 0.8), "Solid match");
  assert.equal(qualityLabel("verbatim", 0.5), "Partial match");
  assert.equal(qualityLabel("corrected", 0.7), "Corrected — close");
  assert.equal(qualityLabel("corrected", 0.56), "Corrected — fuzzy");
  assert.equal(qualityLabel("corrected", 0.4), "Corrected — loose");
});

/* ── termHitsWords ─────────────────────────────────────────────────────── */

test("termHitsWords is true for an exact hit, false for no words", () => {
  assert.equal(termHitsWords("headless", ["headless", "cms"]), true);
  assert.equal(termHitsWords("headless", []), false);
});

test("termHitsWords counts a word with æ, ø or å as a hit", () => {
  assert.equal(termHitsWords("blåbær", words("Blåbær og fløte")), true);
  assert.equal(termHitsWords("blåbær", ["Blåbær"]), true);
});

test("termHitsWords counts a -ed / -ing form of a silent-e word as a hit", () => {
  assert.equal(termHitsWords("released", ["release"]), true);
  assert.equal(termHitsWords("releasing", ["release"]), true);
  assert.equal(termHitsWords("based", ["base"]), true);
});

test("highlightSegments labels released vs release an inflection, not Corrected", () => {
  for (const term of ["released", "releasing"]) {
    const hit = highlightSegments("The release notes", [term]).find((s) => s.text === "release");
    assert.ok(hit?.match, `${term}: expected release to light up`);
    assert.equal(hit.underline, "solid", `${term}: an inflection keeps a solid underline`);
    assert.ok(!hit.label!.startsWith("Corrected"), `${term}: labelled ${hit.label}`);
  }
  const base = highlightSegments("a base layer", ["based"]).find((s) => s.text === "base");
  assert.ok(base?.match && !base.label!.startsWith("Corrected"), `based: labelled ${base?.label}`);
});

test("a silent e is restored only after a stripped suffix", () => {
  // "care" is not a form of "car", nor "not" of "note", nor "planned" of "plane".
  assert.equal(termHitsWords("care", ["car"]), false);
  assert.equal(termHitsWords("not", ["note"]), false);
  assert.equal(termHitsWords("planned", ["plane"]), false);
});

/* ── highlightSegments (text-preservation invariant) ───────────────────── */

test("highlightSegments reconstructs the input text exactly", () => {
  for (const text of ["The headless CMS", "no matches here", "", "a b c d e"]) {
    const segs = highlightSegments(text, ["headless"]);
    assert.equal(segs.map((s) => s.text).join(""), text, `text lost for: ${JSON.stringify(text)}`);
  }
});

test("highlightSegments highlights a matching term and leaves non-matches plain", () => {
  const segs = highlightSegments("The headless CMS", ["headless"]);
  assert.ok(segs.some((s) => s.match && s.text.toLowerCase() === "headless"), "expected a match segment");

  // With no terms, nothing is highlighted.
  const none = highlightSegments("The headless CMS", []);
  assert.ok(none.every((s) => !s.match), "no terms → no highlights");
});

test("highlightSegments marks the whole word when it has æ, ø or å", () => {
  const segs = highlightSegments("Nytt kjøkken", ["kjøkken"]);
  assert.equal(segs.map((s) => s.text).join(""), "Nytt kjøkken");
  const hits = segs.filter((s) => s.match).map((s) => s.text);
  assert.deepEqual(hits, ["kjøkken"]);
});

/* ── keyboard adjacency (typo model) ───────────────────────────────────── */

test("highlightSegments scores a slip onto a truly adjacent key closer than onto a non-adjacent one", () => {
  // On QWERTY, s touches w, e, z and x; q and c do not touch s.
  const score = (term: string) =>
    highlightSegments("a basket", [term]).find((s) => s.text === "basket")?.score ?? 0;
  const adjacent = score("baeket"); // e for s: real neighbour
  const above = score("baqket"); // q for s: not a neighbour
  const below = score("backet"); // c for s: not a neighbour
  assert.ok(adjacent > 0 && above > 0 && below > 0);
  assert.ok(adjacent > above, `e-for-s ${adjacent} should beat q-for-s ${above}`);
  assert.ok(adjacent > below, `e-for-s ${adjacent} should beat c-for-s ${below}`);
});
