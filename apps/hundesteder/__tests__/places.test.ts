/**
 * Tests for `lib/normalize.ts`, the functions `lib/places.ts` calls.
 * `places.ts` itself imports `server-only`, which `node --test` cannot resolve,
 * so keep the logic in `normalize.ts` and test it there.
 */

import { test } from "node:test";
import assert from "node:assert/strict";
import {
  coord,
  normalizePlace,
  sortPlaces,
  str,
  type Place,
} from "../lib/normalize.ts";

/** A minimal raw upstream `place` doc with a usable, non-origin coordinate. */
function rawPlace(overrides: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    _id: "place-1",
    slug: "oslo-dog-park",
    title: "Oslo Dog Park",
    geo: { latitude: "59.9139", longitude: "10.7522" },
    ...overrides,
  };
}

/* ── tags: flat strings and weighted objects ────────────────────────────── */

test("a weighted-tag object survives normalizePlace() (its tag names survive)", () => {
  const raw = rawPlace({
    tags: [
      { tag: "dog_friendly", strength: 90, rationale: "core amenity" },
      { tag: "outdoor_seating", strength: 40, rationale: "amenity" },
    ],
  });
  const place = normalizePlace(raw) as Place;
  assert.ok(place, "normalizePlace should return a Place, not null");
  assert.deepEqual(place.tags, ["dog_friendly", "outdoor_seating"]);
});

test("flat-string tags still read verbatim (no regression)", () => {
  const raw = rawPlace({ tags: ["dog_friendly", "off_leash_area"] });
  const place = normalizePlace(raw) as Place;
  assert.deepEqual(place.tags, ["dog_friendly", "off_leash_area"]);
});

test("a mid-migration mix of flat + weighted tags reads both shapes", () => {
  const raw = rawPlace({
    tags: [
      "dog_friendly",
      { tag: "outdoor_seating", strength: 55, rationale: "amenity" },
    ],
  });
  const place = normalizePlace(raw) as Place;
  assert.deepEqual(place.tags, ["dog_friendly", "outdoor_seating"]);
});

test("null/missing tags yield an empty list, not a crash", () => {
  const place = normalizePlace(rawPlace({ tags: null })) as Place;
  assert.deepEqual(place.tags, []);
  const placeNoTags = normalizePlace(rawPlace()) as Place;
  assert.deepEqual(placeNoTags.tags, []);
});

test("malformed weighted entries are dropped without throwing", () => {
  const raw = rawPlace({
    tags: [null, 42, { strength: 50, rationale: "no tag member" }, "dog_friendly"],
  });
  const place = normalizePlace(raw) as Place;
  assert.deepEqual(place.tags, ["dog_friendly"]);
});

/* ── normalizePlace() edge cases ─────────────────────────────────────────── */

test("normalizePlace returns null for a non-object input", () => {
  assert.equal(normalizePlace(null), null);
  assert.equal(normalizePlace("not an object"), null);
  assert.equal(normalizePlace(undefined), null);
});

test("normalizePlace returns null when geo coordinates are missing", () => {
  assert.equal(normalizePlace({ _id: "x", title: "No Geo" }), null);
});

test("normalizePlace returns null for a literal (0,0) coordinate", () => {
  const raw = rawPlace({ geo: { latitude: "0", longitude: "0" } });
  assert.equal(normalizePlace(raw), null);
});

test("normalizePlace returns null when no usable id/slug is present", () => {
  const raw = { title: "No Id", geo: { latitude: "59.9", longitude: "10.7" } };
  assert.equal(normalizePlace(raw), null);
});

test("normalizePlace omits address when no address fields are present", () => {
  const place = normalizePlace(rawPlace()) as Place;
  assert.equal(place.address, undefined);
});

test("normalizePlace includes address when at least one field is present", () => {
  const place = normalizePlace(
    rawPlace({ address: { street: "Karl Johans gate 1" } }),
  ) as Place;
  assert.deepEqual(place.address, {
    street: "Karl Johans gate 1",
    postalCode: undefined,
    country: undefined,
  });
});

test("normalizePlace falls back to id when title/slug are absent", () => {
  const place = normalizePlace({
    _id: "place-42",
    geo: { latitude: "59.9", longitude: "10.7" },
  }) as Place;
  assert.equal(place.slug, "place-42");
  assert.equal(place.title, "place-42");
});

/* ── coord() edge cases ──────────────────────────────────────────────────── */

test("coord() parses a numeric string", () => {
  assert.equal(coord("59.9139"), 59.9139);
});

test("coord() passes through a finite number", () => {
  assert.equal(coord(10.75), 10.75);
});

test("coord() rejects a non-numeric string", () => {
  assert.equal(coord("not-a-number"), undefined);
});

test("coord() rejects an empty/whitespace-only string", () => {
  assert.equal(coord(""), undefined);
  assert.equal(coord("   "), undefined);
});

test("coord() rejects null, undefined, NaN, and Infinity", () => {
  assert.equal(coord(null), undefined);
  assert.equal(coord(undefined), undefined);
  assert.equal(coord(NaN), undefined);
  assert.equal(coord(Infinity), undefined);
});

/* ── coord(): a PARTIAL parse is a refusal, not a value ───────────────────── */
/* `parseFloat` stops at the first character it cannot use and returns what it
 * read so far, so a value it only partly understood looks like a good one.
 * These are the inputs where `coord()` must differ from it. */

test("coord() refuses a Norwegian decimal COMMA instead of reading 59 from it", () => {
  // The live hazard: nb-NO writes decimals with a comma, geo.latitude arrives
  // as free text, and parseFloat("59,9139") is 59 — the same place moved about
  // 101 km south, with nothing anywhere saying so.
  assert.equal(coord("59,9139"), undefined);
  assert.equal(coord("10,75"), undefined);
});

test("coord() refuses a number with a trailing unit or any other tail", () => {
  assert.equal(coord("59.9deg"), undefined);
  assert.equal(coord("12abc"), undefined);
  assert.equal(coord("59.9 10.7"), undefined); // both coordinates in one field
});

test("coord() refuses a hex literal — Number() would read 0x10 as 16", () => {
  // The reason the guard is a numeric-literal test and not a bare Number():
  // Number("0x10") is 16 and Number("") is 0, so Number alone trades one silent
  // wrong answer for two others.
  assert.equal(coord("0x10"), undefined);
});

test("coord() still accepts every shape a real coordinate takes", () => {
  assert.equal(coord("59.9139"), 59.9139);
  assert.equal(coord(" 59.9139 "), 59.9139); // surrounding whitespace is fine
  assert.equal(coord("-10.75"), -10.75);
  assert.equal(coord("+10.75"), 10.75);
  assert.equal(coord("59"), 59);
  assert.equal(coord("59."), 59);
  assert.equal(coord(".5"), 0.5);
  assert.equal(coord("5.99e1"), 59.9);
});

test("coord() refuses an exponent that overflows to Infinity", () => {
  // A complete numeric literal, and still not a number we can place.
  assert.equal(coord("1e999"), undefined);
});

/* ── normalizePlace(): out of range is the same class as (0,0) ────────────── */
/* Web-Mercator's domain is the honest limit of "somewhere we can put on a map".
 * The map does not FAIL on a latitude of 599 — places-map.tsx clamps latitude
 * to +/-85.05 inside latToWorldY, so the pin silently lands in the Arctic, and
 * fitToPlaces() takes min/max over EVERY place, so that one row drags the
 * bounding box to the pole and collapses the shared landing map's zoom. One
 * malformed document, every other pin unreadable. */

test("normalizePlace returns null for a latitude outside +/-90", () => {
  assert.equal(
    normalizePlace({ _id: "p1", slug: "p", geo: { latitude: "599.1", longitude: "10.7" } }),
    null,
  );
  assert.equal(
    normalizePlace({ _id: "p1", slug: "p", geo: { latitude: "-91", longitude: "10.7" } }),
    null,
  );
});

test("normalizePlace returns null for a longitude outside +/-180", () => {
  assert.equal(
    normalizePlace({ _id: "p1", slug: "p", geo: { latitude: "59.9", longitude: "180.1" } }),
    null,
  );
});

test("normalizePlace keeps the exact edges of the domain — the guard is not off by one", () => {
  // +/-90 and +/-180 are legal coordinates, so a guard that refused them would
  // be a new silent data loss in place of the old silent wrongness.
  const poles = normalizePlace({
    _id: "p1",
    slug: "p",
    geo: { latitude: "90", longitude: "180" },
  }) as Place;
  assert.equal(poles.lat, 90);
  assert.equal(poles.lng, 180);
  const anti = normalizePlace({
    _id: "p2",
    slug: "q",
    geo: { latitude: "-90", longitude: "-180" },
  }) as Place;
  assert.equal(anti.lat, -90);
  assert.equal(anti.lng, -180);
});

test("normalizePlace DROPS a comma-decimal coordinate rather than pinning it 101 km away", () => {
  // The end-to-end consequence of the coord() rule: the document does not reach
  // the map at all. Dropping the place is the lesser harm — an absent entry is
  // visibly absent, a confidently misplaced one sends a reader to the wrong
  // town. This is the same ruling the (0,0) guard already made.
  assert.equal(
    normalizePlace({
      _id: "p1",
      slug: "bjorvika",
      title: "Bjorvika",
      geo: { latitude: "59,9139", longitude: "10,7522" },
    }),
    null,
  );
});

/* ── str() ───────────────────────────────────────────────────────────────── */
/* `str()` decides absent or present for every optional field on a Place, so its
 * empty-string rule keeps an empty upstream value from drawing a blank chip, a
 * blank address line or an empty link. */

test("str() treats an empty string as ABSENT, not as a present empty value", () => {
  assert.equal(str(""), undefined);
  assert.equal(str("Oslo"), "Oslo");
});

test("str() rejects every non-string, including numbers and objects", () => {
  for (const v of [null, undefined, 0, 42, true, {}, [], { toString: () => "x" }]) {
    assert.equal(str(v), undefined);
  }
});

test("str() preserves whitespace-only strings — trimming is the caller's job", () => {
  // Deliberate: `paperTags` trims tag names, but a title of "  " is a content
  // problem, not a parsing one, and silently blanking it would hide it.
  assert.equal(str("  "), "  ");
});

/* ── sortPlaces() ────────────────────────────────────────────────────────── */
/* This comparator sets the order of the landing grid, the /steder index and the
 * map list. */

function placeAt(city: string | undefined, title: string): Place {
  return { id: title, slug: title, title, lat: 1, lng: 1, tags: [], city };
}

test("sortPlaces groups by city first, then by title within the city", () => {
  const out = [
    placeAt("Oslo", "Zoo"),
    placeAt("Bergen", "Torget"),
    placeAt("Oslo", "Akersparken"),
    placeAt("Bergen", "Bryggen"),
  ]
    .sort(sortPlaces)
    .map((p) => `${p.city}/${p.title}`);
  assert.deepEqual(out, [
    "Bergen/Bryggen",
    "Bergen/Torget",
    "Oslo/Akersparken",
    "Oslo/Zoo",
  ]);
});

test("sortPlaces sorts a place with NO city before every named city", () => {
  // `(a.city ?? "")` makes the empty string the comparison key, and "" sorts
  // first. Pinned so the fallback is a decision rather than an accident.
  const out = [placeAt("Bergen", "B"), placeAt(undefined, "A")]
    .sort(sortPlaces)
    .map((p) => p.title);
  assert.deepEqual(out, ["A", "B"]);
});

test("sortPlaces uses NORWEGIAN collation — Ø sorts after Z, not with O", () => {
  // The distinguishing case: 'Ørsta'.localeCompare('Zakopane', 'nb') is +1,
  // but under 'en' it is -1 (ICU folds Ø to O). Dropping the "nb" argument
  // therefore flips this pair — which is exactly what this test exists to catch.
  const out = [placeAt("Ørsta", "A"), placeAt("Zakopane", "B")]
    .sort(sortPlaces)
    .map((p) => p.city);
  assert.deepEqual(out, ["Zakopane", "Ørsta"]);
});

test("sortPlaces is case-insensitive on titles — 'apple' before 'Banana'", () => {
  // A raw `<` comparison would put 'Banana' (0x42) before 'apple' (0x61).
  // localeCompare puts them in reading order, which is what a grid needs.
  const out = [placeAt("Oslo", "Banana"), placeAt("Oslo", "apple")]
    .sort(sortPlaces)
    .map((p) => p.title);
  assert.deepEqual(out, ["apple", "Banana"]);
});
