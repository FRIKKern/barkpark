/**
 * Tests for the listings data layer's tag handling (`web/lib/listings.ts`).
 *
 * The finder/map listings (the geo `LISTINGS_TYPE` doctype) read a row's tags
 * through the shared `paperTags` normalizer (the same reader the Paper surfaces
 * use), so both flat strings and weighted-tag objects `{tag, strength,
 * rationale}` (charter D8–D10) — and a mid-migration mix — survive. A
 * flat-only string filter would drop every weighted tag's chip.
 *
 * `listings.ts` itself imports `server-only` + `next/cache` + `@/` path aliases,
 * so it can't be loaded under bare `node --test`. These tests exercise the
 * extraction expression it runs (`paperTags(content.tags ?? r.tags)`), and the
 * binding arm at the bottom pins that `listings.ts` really runs it.
 *
 * Runs under Node's built-in test runner (`node --test`), which strips
 * TypeScript types at load time in Node v22+.
 *
 * Run: `pnpm test` (or `cd web && node --test __tests__/listings.test.ts`).
 */

import { test } from "node:test";
import assert from "node:assert/strict";
import { paperTags, type PaperTag } from "../lib/paper-tags.ts";

/**
 * The extraction `normalizeListing` runs TODAY: `content.tags ?? r.tags`, fed
 * through the shared `paperTags` normalizer. Mirrors `listings.ts` exactly so
 * these assertions track the real code path.
 */
function extractTags(
  content: { tags?: unknown },
  r: { tags?: unknown },
): string[] {
  return paperTags((content.tags ?? r.tags) as PaperTag[] | undefined);
}

test("a weighted-tag listing is RETAINED (its tag names survive)", () => {
  const content = {
    tags: [
      { tag: "dog_friendly", strength: 90, rationale: "core amenity" },
      { tag: "outdoor_seating", strength: 40, rationale: "amenity" },
    ] as PaperTag[],
  };
  assert.deepEqual(extractTags(content, {}), [
    "dog_friendly",
    "outdoor_seating",
  ]);
});

test("flat-string listings still read verbatim (no regression)", () => {
  const content = { tags: ["dog_friendly", "off_leash_area"] as PaperTag[] };
  assert.deepEqual(extractTags(content, {}), [
    "dog_friendly",
    "off_leash_area",
  ]);
});

test("a mid-migration mix of flat + weighted reads both shapes", () => {
  const content = {
    tags: [
      "dog_friendly",
      { tag: "outdoor_seating", strength: 55, rationale: "amenity" },
    ] as PaperTag[],
  };
  assert.deepEqual(extractTags(content, {}), [
    "dog_friendly",
    "outdoor_seating",
  ]);
});

test("top-level `r.tags` is used when `content.tags` is absent", () => {
  const r = {
    tags: [{ tag: "off_leash_area", strength: 70, rationale: "amenity" }] as PaperTag[],
  };
  assert.deepEqual(extractTags({}, r), ["off_leash_area"]);
});

test("`content.tags` wins over `r.tags` when both are present", () => {
  const content = { tags: ["dog_friendly"] as PaperTag[] };
  const r = { tags: ["stale_top_level"] as PaperTag[] };
  assert.deepEqual(extractTags(content, r), ["dog_friendly"]);
});

test("a listing with no tags yields an empty list (→ undefined at the call site)", () => {
  // `paperTags` returns `[]`; `listings.ts` maps `[]` → `undefined`
  // via `tags.length > 0 ? tags : undefined`, so the chip row stays absent.
  assert.deepEqual(extractTags({}, {}), []);
  const tags = extractTags({}, {});
  assert.equal(tags.length > 0 ? tags : undefined, undefined);
});

test("malformed weighted entries are dropped without throwing", () => {
  const content = {
    tags: [
      null,
      42,
      { strength: 50, rationale: "no tag member" },
      { tag: "dog_friendly", strength: 80, rationale: "amenity" },
    ] as unknown as PaperTag[],
  };
  assert.deepEqual(extractTags(content, {}), ["dog_friendly"]);
});

test("a non-array tags projection does not throw and yields no chips", () => {
  // A shape-drifted upstream row could hand back a scalar; the normalizer
  // returns `[]` rather than throwing.
  assert.deepEqual(extractTags({ tags: "dog_friendly" }, {}), []);
});

/* ══ THE BINDING ARM — what makes the arms above non-vacuous ══════════════════
 *
 * Everything above runs `extractTags`, a LOCAL re-derivation of the expression
 * `lib/listings.ts` is supposed to run. That proves the NORMALIZER keeps
 * weighted tags; it proves nothing about what `listings.ts` calls. Without the
 * arms below, swapping the `paperTags(...)` call in `web/lib/listings.ts` for a
 * flat-only `typeof t === "string"` filter left `pnpm test` green.
 *
 * `listings.ts` cannot be imported here (its header explains why: `server-only`,
 * `next/cache`, `@/` aliases), so the binding is to the bytes. `readFileSync`
 * throws on a missing path, so a moved or renamed module reds loudly. */

import { readFileSync } from "node:fs";

const LISTINGS_SRC = readFileSync(
  new URL("../lib/listings.ts", import.meta.url),
  "utf8",
);

test("BINDING: lib/listings.ts extracts tags through the shared paperTags normalizer", () => {
  assert.ok(
    LISTINGS_SRC.length > 0,
    "web/lib/listings.ts is empty — nothing was actually scanned.",
  );
  assert.match(
    LISTINGS_SRC,
    /import \{[^}]*\bpaperTags\b[^}]*\} from "@\/lib\/paper-tags"/,
    "web/lib/listings.ts no longer imports paperTags — the weighted-tag " +
      "normalizer this whole suite is about is not reachable from the module.",
  );
  assert.match(
    LISTINGS_SRC,
    /const tags = paperTags\(\s*\(content\.tags \?\? r\.tags\)/,
    "web/lib/listings.ts no longer extracts tags with " +
      "`paperTags((content.tags ?? r.tags) ...)`. Every weighted " +
      "`{tag, strength, rationale}` tag silently loses its chip again " +
      "(charter D8-D10) — the exact regression the cases above model.",
  );
});

test("BINDING: lib/listings.ts does not reinstate the flat-only tag filter", () => {
  // The pre-fix shape, keyed on its signature move: filtering the raw tags
  // array down to entries that are ALREADY plain strings.
  assert.doesNotMatch(
    LISTINGS_SRC,
    /\.filter\(\(t\)(?::\s*t is string)? =>\s*typeof t === "string"\)/,
    "web/lib/listings.ts is filtering tags to `typeof t === \"string\"` again " +
      "— that drops every weighted `{tag, strength, rationale}` tag.",
  );
});
