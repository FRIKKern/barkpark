import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";

import { PIN_LABEL_MAX_GRAPHEMES, pinLabelText, pinRadius } from "./pin-bounds.ts";
import { safeHref } from "./safe-href.ts";

/**
 * Bounds on the caller-controlled geometry `components/listings-map.tsx` feeds
 * into Canvas2D: the label text and the pin radius. The cases are ported from
 * `web/__tests__/listings-map-bounds.test.ts` (#14519), which pins the same fix
 * in web. A canvas is not available under `node --test`, so the Chromium
 * measurements quoted in `pin-bounds.ts` are the measurement and these tests
 * are the pin.
 *
 * The component itself is JSX and this suite is dep-free (no `npm ci`, no
 * TypeScript compiler), so the two bounds live in `lib/pin-bounds.ts` and the
 * component's call sites are pinned by reading its source as text below.
 *
 * Run: `node --test 'lib/**\/*.test.ts'` inside templates/search-starter.
 */

const CAP = 64;

const graphemeCount = (s: string) =>
  typeof Intl.Segmenter === "function"
    ? [...new Intl.Segmenter(undefined, { granularity: "grapheme" }).segment(s)]
        .length
    : [...s].length;

const source = readFileSync(
  new URL("../components/listings-map.tsx", import.meta.url),
  "utf8",
);

/** `assert.match` on a large source dumps the whole file into the report.
 *  Assert on the boolean instead. */
const hasSource = (re: RegExp, why: string) =>
  assert.ok(re.test(source), `listings-map.tsx: ${why}`);
const lacksSource = (re: RegExp, why: string) =>
  assert.ok(!re.test(source), `listings-map.tsx: ${why}`);

test("the label cap is the committed 64 graphemes", () => {
  assert.equal(PIN_LABEL_MAX_GRAPHEMES, CAP);
});

/* ── the component is wired to the bounds, not to the raw values ──────────── */

test("the draw path really is wired to those bounds, not to the raw values", () => {
  hasSource(
    /import \{ pinLabelText, pinRadius \} from "@\/lib\/pin-bounds";/,
    "must import both bounds from lib/pin-bounds",
  );
  hasSource(
    /const label = pinLabelText\(text\);/,
    "drawLabel must derive its label from pinLabelText",
  );
  hasSource(
    /ctx\.measureText\(label\)/,
    "drawLabel must measure the BOUNDED label — measureText is the cost",
  );
  hasSource(/ctx\.fillText\(label,/, "drawLabel must paint the bounded label");
  lacksSource(
    /ctx\.(measureText|fillText)\(text[,)]/,
    "no measure/paint may take the raw, unbounded title",
  );
  hasSource(
    /pinRadius\(dim, weight\)/,
    "drawPins must take its radius from pinRadius",
  );
  lacksSource(
    /dim \? 4\.5 : 5\.5 \+ \(weight \? weight \* 2\.5 : 0\)/,
    "the raw radius expression must live only in lib/pin-bounds.ts, where it is floored",
  );
});

/* ── the canvas label is length-bounded ───────────────────────────────────── */

test("FAIL-BEFORE: the shipped label text was whatever the CMS said", () => {
  // What `drawLabel` measured and painted before the fix: the raw `l.title`.
  const preFixLabelText = (title: string) => title;
  const runaway = "x".repeat(1e6);
  assert.equal(preFixLabelText(runaway).length, 1e6);
  assert.ok(
    preFixLabelText(runaway).length > CAP + 1,
    "the pre-fix label was unbounded — that is the defect",
  );
});

test("a runaway CMS title is elided to a bounded label", () => {
  for (const n of [1e3, 1e4, 1e5, 1e6]) {
    const out = pinLabelText("x".repeat(n));
    assert.ok(
      graphemeCount(out) <= CAP + 1,
      `a ${n}-char title painted ${graphemeCount(out)} graphemes ` +
        `(cap ${CAP} + the ellipsis)`,
    );
    // measureText/fillText cost is linear in the string, so the code-unit
    // length is the thing that actually has to be bounded.
    assert.ok(
      out.length <= CAP + 1,
      `a ${n}-char title still painted ${out.length} code units`,
    );
    assert.ok(out.endsWith("…"), "an elided label must say it was elided");
  }
});

test("the label is elided, never dropped — the pin still says what it is", () => {
  const out = pinLabelText(`Bislett hundepark ${"!".repeat(5000)}`);
  assert.ok(out.startsWith("Bislett hundepark"), `label was "${out}"`);
  assert.ok(out.length > 10, "the elided label must still carry the name");
});

test("an ordinary title passes through byte-identical", () => {
  for (const title of [
    "Mocca",
    "Frognerparken hundeområde",
    "Café Ø — Grünerløkka",
    "Sofienbergparken (nord)",
    "x".repeat(CAP),
  ]) {
    assert.equal(pinLabelText(title), title);
  }
});

test("elision cuts on grapheme boundaries, never mid-emoji", () => {
  const flag = "🇳🇴"; // one grapheme, two code points, four UTF-16 units
  const out = pinLabelText(flag.repeat(400));
  assert.ok(graphemeCount(out) <= CAP + 1);
  assert.doesNotMatch(
    out,
    /[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]/,
    `elided label contains a lone surrogate: ${JSON.stringify(out)}`,
  );
  assert.ok(out.startsWith(flag));
});

test("a non-string title yields an empty label rather than throwing", () => {
  for (const junk of [undefined, null, 42, {}, ["a"]]) {
    assert.equal(pinLabelText(junk as unknown as string), "");
  }
});

/* ── the pin radius has a floor ───────────────────────────────────────────── */

test("FAIL-BEFORE: the shipped radius expression went negative", () => {
  // The expression `drawPins` computed before the fix, verbatim.
  const preFixRadius = (dim: boolean, weight: number | undefined) =>
    dim ? 4.5 : 5.5 + (weight ? weight * 2.5 : 0);
  assert.equal(preFixRadius(false, -10), -19.5);
  assert.ok(preFixRadius(false, -10) < 0, "ctx.arc THROWS on this value");
  assert.ok(
    Number.isNaN(preFixRadius(false, "abc" as unknown as number)),
    "a non-numeric weight produced NaN, which ctx.arc silently ignores",
  );
  assert.equal(preFixRadius(false, Infinity), Infinity);
});

test("a negative finder weight can no longer produce a negative arc radius", () => {
  for (const w of [-10, -1, -0.4, -1e9]) {
    const r = pinRadius(false, w);
    assert.ok(r >= 1, `pinRadius(false, ${w}) = ${r}, which ctx.arc rejects`);
  }
});

test("a non-finite finder weight lands on the floor instead of painting nothing", () => {
  for (const w of [NaN, Infinity, -Infinity, "abc" as unknown as number]) {
    const r = pinRadius(false, w as number);
    assert.ok(
      Number.isFinite(r) && r >= 1,
      `pinRadius(false, ${String(w)}) = ${r}`,
    );
  }
});

test("the radii the shipped app actually draws are unchanged", () => {
  // The finder bounds w to [0.2, 1.0]; those pins must look exactly as before.
  assert.equal(pinRadius(true, undefined), 4.5, "dim pin");
  assert.equal(pinRadius(true, 1), 4.5, "dim pin ignores weight");
  assert.equal(pinRadius(false, undefined), 5.5, "unweighted pin");
  assert.equal(pinRadius(false, 0), 5.5, "w=0 is falsy, as before");
  assert.equal(pinRadius(false, 0.2), 6, "finder's floor weight");
  assert.equal(pinRadius(false, 1), 8, "finder's ceiling weight");
});

/* ── the popover's "Website ↗" link is scheme-vetted ──────────────────────── */

test("a hostile CMS url is refused before it reaches the popover's <a href>", () => {
  for (const bad of [
    "javascript:alert(1)",
    "JaVaScRiPt:alert(1)",
    "  javascript:alert(1)",
    "java\tscript:alert(1)",
    "data:text/html,<script>alert(1)</script>",
    "vbscript:msgbox(1)",
    "//evil.example",
    "/\\evil.example",
    "/\t/evil.example",
  ]) {
    assert.equal(safeHref(bad), undefined, `kept ${JSON.stringify(bad)}`);
  }
});

test("an ordinary listing url is kept byte-identical", () => {
  for (const ok of [
    "https://example.com",
    "http://example.com/path?q=1#x",
    "mailto:post@example.com",
  ]) {
    assert.equal(safeHref(ok), ok);
  }
});

test("a non-string or empty url yields no link", () => {
  for (const junk of [undefined, null, 42, {}, "", "   "]) {
    assert.equal(safeHref(junk), undefined);
  }
});

test("FAIL-BEFORE: the shipped detailHref passed any url straight through", () => {
  // What the popover's detailHref returned before the fix, verbatim.
  const preFixDetailHref = (l: { url?: string }) => (l.url ? l.url : null);
  assert.equal(preFixDetailHref({ url: "javascript:alert(1)" }), "javascript:alert(1)");
});

test("the popover link is wired to safeHref, not to the raw url", () => {
  hasSource(
    /import \{ safeHref \} from "@\/lib\/safe-href";/,
    "must import safeHref from lib/safe-href",
  );
  hasSource(
    /const detailHref = \(l: Listing\): string \| null => safeHref\(l\.url\) \?\? null;/,
    "detailHref must route l.url through safeHref",
  );
  lacksSource(/return l\.url;/, "no path may return the raw CMS url");
  lacksSource(/href=\{[^}]*\.url\b/, "no <a href> may take a raw .url");
});
