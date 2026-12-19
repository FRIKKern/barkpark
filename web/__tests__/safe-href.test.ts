/**
 * Tests for `safeHref` — the scheme allow-list that guards every CMS-authored
 * href spliced into the PortableDoc reader. React does not sanitize href
 * schemes, so a paper authored as `[x](javascript:…)` or a `data:` URL is a
 * live XSS/navigation payload unless the renderer drops it.
 *
 * The rows live once, in the pack's api/priv/portable_doc/spec/safe-url.cases.json:
 * href is the stored value, out the URL a renderer writes, or null when it
 * refuses (safeHref returns undefined). Render.Util.safe_url/1, @barkpark/react's
 * safeUrl, the editor's safeUrl and pdrender's sanitizeURL are held to the same
 * file. This file adds only what the pack cannot say: where a browser resolves
 * what safeHref returns, and values JSON cannot carry.
 *
 * Run: `pnpm test` (or `cd web && node --test __tests__/safe-href.test.ts`).
 */

import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { safeHref } from "../lib/safe-href.ts";

const CASES = new URL("../../api/priv/portable_doc/spec/safe-url.cases.json", import.meta.url);
type Row = { group: string; href: unknown; out: string | null };
const { cases } = JSON.parse(readFileSync(CASES, "utf8")) as { cases: Row[] };

const RESOLUTION_BASE = "https://demo.barkpark.cloud/d/paper/x";

/** Where a browser would actually go for this href on a Barkpark page. */
function resolves(href: string): string {
  return new URL(href, RESOLUTION_BASE).href;
}

test("subject presence: safeHref is the exported guard under test", () => {
  assert.equal(typeof safeHref, "function");
});

test("the pack's safe-url cases hold kept and refused rows", () => {
  // A file that lost its rows, or its kept or refused half, would pass every row and prove nothing.
  assert.ok(cases.some((row) => typeof row.out === "string"), `no kept row in ${CASES.pathname}`);
  assert.ok(cases.some((row) => row.out === null), `no refused row in ${CASES.pathname}`);
});

const groups = [...new Set(cases.map((row) => row.group))];
for (const group of groups) {
  test(`pack cases: ${group}`, () => {
    for (const { href, out } of cases.filter((row) => row.group === group)) {
      assert.equal(safeHref(href) ?? null, out, `safeHref(${JSON.stringify(href)})`);
    }
  });
}

/**
 * The WHATWG URL parser DELETES every ASCII tab (0x09), LF (0x0A) and CR (0x0D)
 * from a URL string BEFORE it parses it. So `/<TAB>/evil.example` is not a path
 * called "<TAB>": the browser resolves it as the protocol-relative
 * `//evil.example` and navigates off-site. The returned string must therefore
 * be what resolves: no kept root-relative row may resolve off this origin, and
 * none may still carry those three bytes.
 */
test("what safeHref keeps resolves where it reads: no root-relative row leaves the site", () => {
  for (const { href } of cases) {
    const out = safeHref(href);
    if (out === undefined) continue;
    assert.doesNotMatch(out, /[\t\n\r]/, `safeHref(${JSON.stringify(href)}) returned ${JSON.stringify(out)}`);
    if (out.startsWith("/")) {
      assert.equal(
        new URL(resolves(out)).origin,
        "https://demo.barkpark.cloud",
        `safeHref(${JSON.stringify(href)}) returned ${JSON.stringify(out)}, which a browser resolves to ${resolves(out)}`,
      );
    }
  }
});

test("values JSON cannot carry are refused too", () => {
  assert.equal(safeHref(undefined), undefined);
  assert.equal(safeHref({}), undefined);
  assert.equal(safeHref({ toString: () => "https://example.com" }), undefined);
});
