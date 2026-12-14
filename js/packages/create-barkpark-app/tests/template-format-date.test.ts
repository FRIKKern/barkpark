/**
 * `formatDate` (templates/_shared/lib/format-date.ts, the shared starter helper)
 * must return `null` for absent AND malformed-but-truthy inputs, so the
 * literal `"Invalid Date"` can never reach the UI.
 *
 * The page-number clamp that used to be re-derived here now lives in
 * blog-starter/lib/page-param.ts and is tested by template-page-param.test.ts.
 */

import { test } from "vitest";
import assert from "node:assert/strict";
import { formatDate } from "../templates/_shared/lib/format-date";

test("formatDate returns null for undefined / empty string", () => {
  assert.equal(formatDate(undefined), null);
  assert.equal(formatDate(""), null);
});

test("formatDate returns null for a malformed-but-truthy value (no 'Invalid Date')", () => {
  assert.equal(formatDate("not-a-date"), null);
  assert.equal(formatDate("2026-13-99"), null);
});

test("formatDate returns a non-empty string for a valid ISO date", () => {
  const out = formatDate("2026-08-18T12:00:00.000Z");
  assert.equal(typeof out, "string");
  assert.ok((out as string).length > 0);
  assert.notEqual(out, "Invalid Date");
});
