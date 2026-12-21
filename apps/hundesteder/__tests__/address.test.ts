/** Tests for `addressLines()`, the lines of the address block on `/sted/[slug]`. */

import { test } from "node:test";
import assert from "node:assert/strict";
import { addressLines } from "../lib/address.ts";

/* ── country ─────────────────────────────────────────────────────────────── */

test("a country-only address yields a LINE, not an empty block", () => {
  // The normaliser keeps an address that has only a country, so this shape
  // reaches the page.
  assert.deepEqual(addressLines({ address: { country: "Norge" } }), ["Norge"]);
});

test("a full address carries the country as its last line", () => {
  assert.deepEqual(
    addressLines({
      address: { street: "Karl Johans gate 1", postalCode: "0154", country: "Norge" },
      city: "Oslo",
    }),
    ["Karl Johans gate 1", "0154 Oslo", "Norge"],
  );
});

/* ── city ────────────────────────────────────────────────────────────────── */

test("the city still appears when there is no postal code", () => {
  assert.deepEqual(addressLines({ address: { street: "Bryggen 1" }, city: "Bergen" }), [
    "Bryggen 1",
    "Bergen",
  ]);
});

test("a place with a city and NO address at all still yields that city", () => {
  // A city is an address line even with no address object.
  assert.deepEqual(addressLines({ city: "Tromsø" }), ["Tromsø"]);
});

/* ── null: nothing to draw under an "Adresse" label ──────────────────────── */

test("NOTHING to draw returns null, so the caller never labels an empty value", () => {
  assert.equal(addressLines({}), null);
  assert.equal(addressLines({ address: {} }), null);
  assert.equal(addressLines(null), null);
  assert.equal(addressLines(undefined), null);
});

test("blank and whitespace-only fields are ABSENT, not empty lines", () => {
  // An upstream document with `street: "   "` must not push a blank line into
  // the block — that is the empty-row defect in miniature.
  assert.equal(addressLines({ address: { street: "  ", country: "\t" } }), null);
  // The normaliser keeps a whitespace-only city, so the page can meet this one.
  assert.equal(addressLines({ city: "  " }), null);
  assert.deepEqual(addressLines({ address: { street: " Torget 3 " } }), ["Torget 3"]);
});

/* ── ordering + composition ─────────────────────────────────────────────── */

test("lines are in reading order: street, postal+city, country", () => {
  const lines = addressLines({
    address: { street: "S", postalCode: "1", country: "C" },
    city: "B",
  });
  assert.deepEqual(lines, ["S", "1 B", "C"]);
});

test("a postal code with no city renders alone rather than with a trailing space", () => {
  assert.deepEqual(addressLines({ address: { postalCode: "0154" } }), ["0154"]);
});
