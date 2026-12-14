import { test } from "node:test";
import assert from "node:assert/strict";
import { safeHref } from "../lib/safe-href.ts";

test("website links preserve HTTP and HTTPS URLs after whitespace cleanup", () => {
  for (const href of ["http://example.org", "https://example.org/path?q=1#top", "HTTPS://Example.org"]) {
    assert.equal(safeHref(` \t${href}\r\n `), href);
  }
  assert.equal(safeHref("https://exa\tmple.\r\norg"), "https://example.org");
});

test("website links refuse scripts, other schemes and relative destinations", () => {
  for (const href of [
    "javascript:alert(1)",
    " JaVaScRiPt:alert(1)",
    "java\tscript:alert(1)",
    "data:text/html,example",
    "vbscript:msgbox(1)",
    "mailto:post@example.org",
    "tel:1234",
    "ftp://example.org",
    "//example.org",
    "/\\example.org",
    "/\t/example.org",
    "/steder",
  ]) {
    assert.equal(safeHref(href), undefined, href);
  }
});

test("missing or malformed website URLs yield no link", () => {
  for (const raw of [
    undefined, null, 42, {}, "", "   ", "example.org", "not a URL",
    "https://", "http:///path", "https://bad host", "http://example.org:99999",
  ]) {
    assert.equal(safeHref(raw), undefined);
  }
});
