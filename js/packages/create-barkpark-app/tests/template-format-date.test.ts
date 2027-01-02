/**
 * `formatDate` (templates/_shared/lib/format-date.ts, the shared starter helper)
 * must return `null` for absent AND malformed-but-truthy inputs, so the
 * literal `"Invalid Date"` can never reach the UI.
 *
 * The page-number clamp that used to be re-derived here now lives in
 * blog-starter/lib/page-param.ts and is tested by template-page-param.test.ts.
 */

import { test, vi } from "vitest";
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

test.each(["America/Los_Angeles", "UTC", "Asia/Tokyo"])(
  "formatDate keeps calendar dates and localizes timestamps in %s",
  (zone) => {
    vi.stubEnv("TZ", zone);
    try {
      assert.equal(formatDate("2026-07-01"), new Date(2026, 6, 1).toLocaleDateString());
      assert.equal(formatDate("2024-02-29"), new Date(2024, 1, 29).toLocaleDateString());
      for (const iso of ["2026-07-01T00:00:00Z", "2026-07-01T23:00:00-04:00"]) {
        assert.equal(formatDate(iso), new Date(iso).toLocaleDateString());
      }
    } finally {
      vi.unstubAllEnvs();
    }
  },
);

test("formatDate rejects impossible calendar dates instead of rolling forward", () => {
  assert.equal(formatDate("2026-02-31"), null);
  assert.equal(formatDate("2025-02-29"), null);
});

test.each(["2026-02-31T10:00:00.123Z", "2025-02-29T23:00:00-04:00", "2026-04-31T12:00"])(
  "formatDate rejects the impossible date in %s",
  (iso) => assert.equal(formatDate(iso), null),
);

test("formatDate accepts valid days even when an offset changes the UTC date", () => {
  for (const iso of ["2024-02-29T23:59:59.999-08:00", "2026-03-01T00:00:00.001+14:00"]) {
    assert.equal(formatDate(iso), new Date(iso).toLocaleDateString());
  }
});

test("formatDate returns a non-empty string for a valid ISO date", () => {
  const out = formatDate("2026-08-18T12:00:00.000Z");
  assert.equal(typeof out, "string");
  assert.ok((out as string).length > 0);
  assert.notEqual(out, "Invalid Date");
});
