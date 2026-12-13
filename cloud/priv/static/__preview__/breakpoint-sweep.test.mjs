// breakpoint-sweep.test.mjs — the PURE half of the continuous responsive sweep,
// pinned. Zero dependencies, no browser, no port: node --test only.
//
// WHAT THIS FILE IS FOR, AND WHAT IT IS NOT FOR. The sweep's judgement about
// PIXELS lives in headless Chrome and cannot be asserted here — reading the
// probe source and declaring it correct is exactly the mistake charter GR118
// records (a source regex tests a story about the pixels). What CAN be pinned
// hermetically is the PARSER and the COVERAGE ALGEBRA: comment-stripping, range
// syntax, min-width polarity, the refusal to guess at an unreadable width, the
// boundary walk, and the fact that the refusal reads the sweep's OWN tables.
// Those are the parts that decide whether the instrument has a blind spot.
//
// Every negative case here is a MUTATION of a positive one, so each assertion
// is demonstrably able to fail rather than able to be satisfied by an empty set.

import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

import {
  stripCssComments, boundaryOf, parseWidthClause, parseMediaBreakpoints,
  parseViewIds, boundaryWalk, coverageReport, selectCells,
  parseHeightClause, parseThemeMembers, accentIdentities, axisCoverage,
  familyOf, scenarioReport,
  BREAKPOINTS, WIDTHS, CELLS, COVERED_VIEWS, FOLD_FRACTION, cellUrl,
  SHELL_CHROME_SELECTORS, SHELL_CHROME_CEILING, CHROME_PIN_ROW, foldVerdict,
  HIDING_UTILITIES, THEMES, HEIGHTS, HEIGHT_REASONS, RENDER_HEIGHT,
  RENDER_HEIGHTS_DEFAULT, heightDriveReport, cueAxisOfMask, cueStuckVerdict,
  selectNames, ascendingViolation, nonAscendingRefusal,
  SCENARIO_RESIDUE, RESIDUE_FAMILY_REASONS,
  RESIDUE_VERDICTS, residueFamily, residueVerdictProblem, residueVerdictReport,
} from "./breakpoint-sweep.mjs";
import { SCENARIOS, SCENARIO_NAMES } from "./scenarios.mjs";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(HERE, "..");
const APP_CSS = fs.readFileSync(path.join(ROOT, "app.css"), "utf8");
const INDEX_HTML = fs.readFileSync(path.join(ROOT, "index.html"), "utf8");

// ── comment stripping ────────────────────────────────────────────────────────

test("stripCssComments removes a comment and keeps the rules around it", () => {
  assert.equal(stripCssComments("a{x:1} /* note */ b{y:2}").replace(/\s+/g, " "),
    "a{x:1} b{y:2}");
});

test("a breakpoint mentioned INSIDE a comment contributes no axis — the load-bearing case", () => {
  const css = "/* the `@media (max-width: 720px)` shell fold */\n@media (max-width: 900px){.a{b:c}}";
  const r = parseMediaBreakpoints(css);
  assert.deepEqual(r.breakpoints, [900]);
  assert.equal(r.preludes.length, 1, "the commented @media must not count as a block");
  // the MUTATION: uncomment it and the axis grows — proving the assertion above
  // is not satisfied by a parser that simply never sees 720
  const uncommented = css.replace("/* the `", "").replace("` shell fold */", "{.z{y:1}}");
  assert.deepEqual(parseMediaBreakpoints(uncommented).breakpoints, [720, 900]);
});

test("an UNTERMINATED comment swallows the rest of the file rather than inventing rules", () => {
  assert.deepEqual(parseMediaBreakpoints("@media (max-width: 900px){.a{b:c}}\n/* oops\n@media (max-width: 500px){}").breakpoints, [900]);
});

// ── one comparison → one boundary ────────────────────────────────────────────

test("boundaryOf resolves each comparison to the last width on its low side", () => {
  assert.equal(boundaryOf("max", 720, "px"), 720);   // (max-width: 720px)
  assert.equal(boundaryOf("lt", 720, "px"), 719);    // (width < 720px)
  assert.equal(boundaryOf("min", 720, "px"), 719);   // (min-width: 720px) flips AT 720
  assert.equal(boundaryOf("gt", 720, "px"), 720);    // (width > 720px)
});

test("boundaryOf REFUSES a unit it will not guess at, and a fractional px", () => {
  assert.equal(boundaryOf("max", 50, "em"), null);
  assert.equal(boundaryOf("max", 30, "rem"), null);
  assert.equal(boundaryOf("max", 899.98, "px"), null);
});

// ── clause parsing ───────────────────────────────────────────────────────────

test("max-width and the equivalent range syntax resolve to ONE breakpoint", () => {
  assert.deepEqual(parseWidthClause("(max-width: 812px)").boundaries, [812]);
  assert.deepEqual(parseWidthClause("(width <= 812px)").boundaries, [812]);
});

test("min-width and its range twin agree, and land one BELOW the declared value", () => {
  assert.deepEqual(parseWidthClause("(min-width: 813px)").boundaries, [812]);
  assert.deepEqual(parseWidthClause("(width >= 813px)").boundaries, [812]);
  assert.deepEqual(parseWidthClause("(813px <= width)").boundaries, [812]);
});

test("a two-sided range yields BOTH edges", () => {
  assert.deepEqual(parseWidthClause("(400px <= width <= 800px)").boundaries.sort((a, b) => a - b), [399, 800]);
});

test("a non-width query is not width-bearing and is not an error", () => {
  const r = parseWidthClause("(prefers-reduced-motion: reduce)");
  assert.deepEqual(r.boundaries, []);
  assert.deepEqual(r.unresolved, []);
});

test("an UNREADABLE width is REFUSED, never silently dropped", () => {
  // This is the regression that shipped in the first draft: the parser CONSUMED
  // the token it could not resolve, so `(max-width: 50em)` produced an empty
  // boundary list AND an empty unresolved list — a whole breakpoint vanished
  // and the sweep exited 0.
  for (const clause of ["(max-width: 50em)", "(width <= 40rem)", "(min-width: calc(100% - 2px))"]) {
    const r = parseWidthClause(clause);
    assert.deepEqual(r.boundaries, [], `${clause} must contribute no boundary`);
    assert.equal(r.unresolved.length, 1, `${clause} must be REPORTED as unparseable`);
  }
});

test("a comma-separated prelude is judged clause by clause", () => {
  const r = parseMediaBreakpoints("@media (max-width: 620px), (min-width: 901px) {.a{b:c}}");
  assert.deepEqual(r.breakpoints, [620, 900]);
  assert.deepEqual(r.unresolved, []);
});

// ── the boundary walk ────────────────────────────────────────────────────────

test("boundaryWalk straddles every breakpoint and does NOT de-duplicate 899/900", () => {
  assert.deepEqual(boundaryWalk([768]), [767, 768, 769]);
  const w = boundaryWalk([899, 900]);
  assert.deepEqual(w, [898, 899, 900, 901]);
  assert.ok(w.includes(899) && w.includes(900),
    "adjacent breakpoints MERGE their walks without losing a width: 899 and 900 " +
    "one apart still yield 898/899/900/901, four widths, not three. That is the " +
    "property this assertion actually holds, and it is why dropping 900 from " +
    "BREAKPOINTS costs only the width 901 — 900 survives as 899+1. " +
    "(The reason this said until cch-w16-s8 — 'at exactly 900 the tier grid has " +
    "folded and the detail grid has not' — was FALSE when written: driven on " +
    "origin/main the tier grid computed TWO tracks at 899 (282.5/282.5), 900 " +
    "(283/283) AND 901 (283.5/283.5). It folded nowhere near 900.)");
});

// ── the artifact today ───────────────────────────────────────────────────────

test("app.css's declared axis is exactly the sweep's BREAKPOINTS, with nothing unreadable", () => {
  const r = parseMediaBreakpoints(APP_CSS);
  assert.deepEqual(r.breakpoints, BREAKPOINTS);
  assert.deepEqual(r.unresolved, []);
  // 21 widths. cch-w16-s8 dropped 900 from BREAKPOINTS with the CSS rule that
  // declared it — the ONLY width that left is 901, since 900 is still walked as
  // 899+1 — taking this to 12. W17-S6 then added `@media (max-width: 830px)`
  // for the past-due money message, which brings 829/830/831 and takes it to 15.
  // W20-S8 added `@media (min-width: 621px) and (max-width: 740px)` for that
  // SAME message in the shell-fold band, which brings 739/740/741 and takes it
  // to 18 — the prelude's lower edge costs nothing, since 620 was already
  // declared and 621 is walked as 620+1. cch-w18-bl then re-derived the W20-S9
  // attention-name band's upper edge from 899 to 904 — the old edge was driven
  // against a fixture string the control plane does not write, and on the real
  // "Health unknown · Agent offline" the name column is cut from 900 through 904
  // — which brings 903/904/905 and takes it to 21. 903 and 905 are genuinely
  // new; 904 is not walked as 903+1 because 903 is itself only 904-1.
  // THIS LITERAL IS THE POINT: a CSS slice that adds or removes a breakpoint has
  // to come here and say which widths it moved. Leg A refuses either way, and it
  // DID refuse W17-S6's first draft ("UNCOVERED breakpoint 830px") and W20-S8's
  // ("UNCOVERED breakpoint 740px — the boundary walk is missing 739, 740, 741").
  assert.deepEqual(WIDTHS, [619, 620, 621, 719, 720, 721, 739, 740, 741, 767, 768, 769, 829, 830, 831, 898, 899, 900, 903, 904, 905]);
});

test("the raw grep over-counts @media — comment-stripping is why the parser does not", () => {
  const raw = (APP_CSS.match(/@media/g) || []).length;
  const stripped = parseMediaBreakpoints(APP_CSS).preludes.length;
  assert.ok(raw > stripped, `raw grep ${raw} must exceed the parsed block count ${stripped} (app.css names a breakpoint inside a comment: grep -n 'NOT TOUCHED, DELIBERATELY' app.css)`);
});

test("index.html's registered screens are exactly the screens CELLS drives", () => {
  const views = parseViewIds(INDEX_HTML);
  assert.equal(views.length, 12);
  assert.deepEqual([...views].sort(), COVERED_VIEWS);
});

test("parseViewIds counts section.view only — a nested non-view <section> is not a screen", () => {
  assert.deepEqual(
    parseViewIds('<section class="view" id="view-a"><section class="archives-panel" id="nope"></section></section>'),
    ["view-a"],
  );
});

// ── the coverage algebra, and its refusals ───────────────────────────────────

test("coverageReport is clean on today's artifact", () => {
  const r = coverageReport({ css: APP_CSS, html: INDEX_HTML });
  assert.equal(r.ok, true);
  assert.equal(r.cells, CELLS.length);
});

test("a NEW breakpoint the walk does not straddle is REFUSED, naming the missing widths", () => {
  const r = coverageReport({ css: APP_CSS + "\n@media (max-width: 812px){.p{c:r}}", html: INDEX_HTML });
  assert.equal(r.ok, false);
  assert.deepEqual(r.uncoveredBreakpoints, [{ b: 812, missing: [811, 812, 813] }]);
});

test("a NEW screen with no cell is REFUSED by name", () => {
  const r = coverageReport({ css: APP_CSS, html: INDEX_HTML + '<section class="view" id="view-fake"></section>' });
  assert.equal(r.ok, false);
  assert.deepEqual(r.uncoveredViews, ["view-fake"]);
});

test("a screen the sweep still drives after index.html DROPS it is refused as a phantom", () => {
  // cch-w53-bl env-var Option A: this leg used to mutate `view-env`, which the
  // team env-var deletion removed from index.html — a `.replace` whose needle
  // is gone is a SILENT no-op, so the mutation is asserted to have APPLIED
  // before the refusal is read. `view-members` is the sibling settings screen
  // and is cell-driven exactly as `view-env` was.
  const NEEDLE = '<section class="view" id="view-members" hidden>';
  assert.ok(INDEX_HTML.includes(NEEDLE), "the mutation's needle must exist, or this leg proves nothing");
  const mutated = INDEX_HTML.replace(NEEDLE, '<section class="gone" hidden>');
  assert.notEqual(mutated, INDEX_HTML, "the mutation must actually change the artifact");
  const r = coverageReport({ css: APP_CSS, html: mutated });
  assert.equal(r.ok, false);
  assert.deepEqual(r.phantomViews, ["view-members"]);
});

test("THE IMPORT PROOF: the refusal reads the widths the sweep DRIVES, not a second literal", () => {
  // Shrink the real loop and the SAME artifact stops being covered. If the
  // refusal held its own copy of the axis, this would stay green.
  const shrunk = WIDTHS.filter((w) => w < 767 || w > 769);
  const r = coverageReport({ css: APP_CSS, html: INDEX_HTML, widths: shrunk });
  assert.equal(r.ok, false);
  assert.deepEqual(r.uncoveredBreakpoints, [{ b: 768, missing: [767, 768, 769] }]);
  // and the unshrunk table is genuinely clean, so the failure above is the
  // mutation talking and not a permanently-red assertion
  assert.equal(coverageReport({ css: APP_CSS, html: INDEX_HTML }).ok, true);
});

test("an unreadable width in the stylesheet REFUSES the whole run", () => {
  const r = coverageReport({ css: APP_CSS + "\n@media (max-width: 50em){.p{c:r}}", html: INDEX_HTML });
  assert.equal(r.ok, false);
  assert.equal(r.unresolved.length, 1);
});

// ── the cell table's own invariants ──────────────────────────────────────────

test("every cell carries a scenario, a route, a view and a SENTINEL", () => {
  for (const c of CELLS) {
    for (const k of ["name", "scen", "view", "sentinel"]) {
      assert.ok(c[k] && String(c[k]).length, `cell ${c.name}: missing ${k}`);
    }
    // task-197a30115b0d8a7d: a cell OUTSIDE the shell (/new) routes by its
    // pathname and declares `shell: false`; every other cell still routes by
    // hash, and ?scen= alone renders #overview.
    if (c.shell === false) {
      assert.ok(typeof c.pathname === "string" && c.pathname.startsWith("/") && c.pathname !== "/",
        `cell ${c.name}: shell:false must name the document's pathname`);
      assert.equal(SCENARIOS[c.scen].pathname, c.pathname, `cell ${c.name}: the pathname is the scenario's own`);
    } else {
      assert.ok(typeof c.hash === "string" && c.hash.startsWith("#"), `cell ${c.name}: the hash is what ROUTES — ?scen= alone renders #overview`);
      assert.equal(c.pathname, undefined, `cell ${c.name}: a shell cell loads the SPA root`);
    }
  }
  // cellUrl carries pathname, search and hash in the order the SPA reads them.
  // (One arm, not a new test: console-harness.yml pins this file's count
  // EXACTLY, and a route arm belongs beside the route invariant it checks.)
  assert.equal(cellUrl({ scen: "fleet", hash: "#fleet" }, "dark", "http://h"), "http://h/?scen=fleet&theme=dark#fleet");
  assert.equal(cellUrl({ scen: "b", hash: "#billing", search: "?billing=portal" }, "light", "http://h"),
    "http://h/?billing=portal&scen=b&theme=light#billing");
  assert.equal(cellUrl({ scen: "t", pathname: "/new", search: "?template=x&bp=1" }, "light", "http://h"),
    "http://h/new?template=x&bp=1&scen=t&theme=light");
  // every committed cell's URL, parsed back, carries its own scenario and theme
  for (const c of CELLS) {
    const u = new URL(cellUrl(c, "dark"));
    assert.equal(u.searchParams.get("scen"), c.scen);
    assert.equal(u.searchParams.get("theme"), "dark");
    assert.equal(u.pathname, c.pathname || "/");
  }
});

// ── --cell selection, and the typo it must not swallow ───────────────────────
//
// RE-PROSED (cch-w16-s2). This test used to read "--cell must select exactly
// one", which stopped being true the moment `--cell a,b,c` shipped. Uniqueness
// is still the invariant that makes a NAME a key; what changed is that a filter
// now names a SET, and the interesting failure moved from "matches nothing" to
// "matches SOME of what you asked for".

test("cell names are unique — a name is a KEY, so --cell selects by name without ambiguity", () => {
  assert.equal(new Set(CELLS.map((c) => c.name)).size, CELLS.length);
});

test("--cell selects several cells, in the order asked, collapsing duplicates", () => {
  const r = selectCells(CELLS, "billing-trial,fleet,billing-trial");
  assert.deepEqual(r.cells.map((c) => c.name), ["billing-trial", "fleet"]);
  assert.deepEqual(r.unknown, []);
});

test("no --cell at all selects the whole table", () => {
  assert.equal(selectCells(CELLS, null).cells.length, CELLS.length);
});

test("THE TYPO MUST NOT NARROW SILENTLY: one unknown name in the list is REPORTED BY NAME", () => {
  // The disease this fix exists for: a comma split that keeps the old
  // `if (!cells.length)` guard leaves `--cell fleet,fleeet` selecting ONE cell
  // and printing `verdict clean`, exit 0 — a green for a sweep the operator
  // never asked for. The unknown set, not the selection's emptiness, is the
  // signal, and it must name the offender rather than the whole filter.
  const r = selectCells(CELLS, "fleet,fleeet");
  assert.deepEqual(r.unknown, ["fleeet"], "the unknown name must be reported individually");
  assert.equal(r.cells.length, 1, "and the naive split really would have narrowed to one — that is what makes this mutation real");
  // the positive twin, so the assertion above is the typo talking and not a
  // permanently-red check
  assert.deepEqual(selectCells(CELLS, "fleet,billing-trial").unknown, []);
});

test("a blank member is not an unknown cell called \"\"", () => {
  const r = selectCells(CELLS, "fleet, ,");
  assert.deepEqual(r.unknown, []);
  assert.deepEqual(r.cells.map((c) => c.name), ["fleet"]);
});

// ── THE GATE'S OWN COMMENT ABOUT `--cell`, PINNED TO THE FLAG IT DESCRIBES ───
// cch-w24-bl-console-harness-comment-lies-about-cell-flag. console-harness.yml
// told a reader that `--cell` was single-name-only and that a comma list exits
// 2. The tests directly above are what REFUTED it — selectCells has split on
// commas since the typo fix, and the workflow's own roster phone-band leg drives
// `--cell members,members-member` on every push. So the COMMENT was the wrong
// half, not the code, and a behavioural test cannot catch prose: nothing in this
// suite would have reddened while that sentence sat in the gating file.
//
// The remedy is not a better sentence. It is a sentence that CANNOT be true on
// its own: the workflow now QUOTES the sweep's own RUN usage line, and these two
// tests hold the quote to its source and refuse the retracted claim's return.
// Both read the real repository files, and both assert they actually READ
// something before asserting anything is absent — an empty read must never pass
// for agreement.
const REPO_ROOT = path.resolve(HERE, "..", "..", "..", "..");
const CONSOLE_WF = path.join(REPO_ROOT, ".github", "workflows", "console-harness.yml");

// `#`/`//` comment marker off, runs of whitespace collapsed. The same sentence
// wears YAML indentation in one file and a JS comment in the other; what must
// agree is the COMMAND, not the gutter it is printed in.
function commentText(line) {
  return line.replace(/^\s*(#|\/\/)\s?/, "").replace(/\s+/g, " ").trim();
}

test("the gate's `--cell` comment QUOTES the sweep's own usage line rather than restating it", () => {
  assert.ok(fs.existsSync(CONSOLE_WF),
    "REFUSING TO MEASURE: " + CONSOLE_WF + " is not there. A missing workflow must red this guard, never satisfy it by giving it nothing to disagree with.");
  const wf = fs.readFileSync(CONSOLE_WF, "utf8");
  const sweepSrc = fs.readFileSync(path.join(HERE, "breakpoint-sweep.mjs"), "utf8");
  assert.ok(wf.length > 0 && sweepSrc.length > 0, "both files must be non-empty before either is searched");

  // The usage line is the SOURCE of truth, and it is found by the flag it
  // documents — not by a line number, which is the drift this row is about.
  const usage = sweepSrc.split("\n").map(commentText)
    .filter((t) => t.startsWith("node ") && t.includes("--cell") && t.includes(","));
  assert.equal(usage.length, 1,
    "breakpoint-sweep.mjs must carry exactly ONE comma-list usage line for --cell; found " + usage.length + ": " + JSON.stringify(usage));

  const quoted = wf.split("\n").map(commentText).filter((t) => t === usage[0]);
  assert.equal(quoted.length, 1,
    "console-harness.yml must quote that usage line verbatim, once. Wanted:\n  " + usage[0] +
    "\nIf you changed the sweep's RUN block, change the quote in the workflow in the SAME commit — the two are one statement.");
});

test("no console-harness comment claims `--cell` refuses a comma list", () => {
  assert.ok(fs.existsSync(CONSOLE_WF), "REFUSING TO MEASURE: " + CONSOLE_WF + " is not there.");
  const lines = fs.readFileSync(CONSOLE_WF, "utf8").split("\n");
  // POSITIVE CONTROL FIRST. An absence proves nothing until the haystack is
  // shown to contain the thing the claim would be ABOUT.
  assert.ok(lines.some((l) => l.includes("--cell")),
    "control failed: the workflow mentions no --cell at all, so a clean scan here would measure nothing");

  const retracted = /exact-match SINGLE-NAME|comma list exits 2|single-name only/i;
  const offenders = lines.map((l, i) => [i + 1, l]).filter(([, l]) => retracted.test(l));
  assert.deepEqual(offenders, [],
    "the retracted claim is back in the gating file. It was REFUTED BY RUN: `--render --widths 320 --cell members,members-member` renders 2 cells x 2 themes = 4 and exits 0, while `--cell members,nosuchcell` exits 2 naming the one bad member. Offenders: " + JSON.stringify(offenders));
  // ...and prove the detector can still say YES, so the deepEqual above is not
  // a regex that stopped matching anything at all.
  assert.ok(retracted.test("# `--cell` is exact-match SINGLE-NAME on main: a comma list exits 2."),
    "the detector no longer recognises the very sentence it exists to refuse");
});

test("no sentinel is merely the screen's own container", () => {
  // A container-only sentinel is satisfied by an EMPTY state, which is the
  // precise false green clause 3 exists to kill.
  const containers = ["#overview-body", "#fleet-body", "#notif-body", "#sites-body",
    "#activity-body", "#token-list", "#members-body", "#env-body", "#operator-body",
    "#instance-body", "#site-body", "#instance-tabpanel", "#archives-body"];
  for (const c of CELLS) {
    assert.ok(!containers.includes(c.sentinel.trim()),
      `cell ${c.name}: "${c.sentinel}" is a container, not a populated-content sentinel`);
  }
});

// ── Q3's bar, and the shape that clears it ───────────────────────────────────
//
// THE PIN THAT USED TO LIVE HERE IS DELETED (cch-w15-s1). It allowed 745.88px —
// 2.27x this budget — at every width the shell fold owns, so Q3 was inert
// exactly where the defect was. Deleting it alone would have left FOLD_FRACTION
// referenced by NOTHING but the import: mutation-proven on the pre-deletion
// tree, `FOLD_FRACTION = 0.99` was green in this suite, green in Leg A, and it
// SILENCES the folded-shell reds. These two tests are the replacement, and both
// red under that mutation.

// The shell fold's cap, read from the shipped bytes rather than restated. The
// fold is the 720px block that stacks .app-shell into a column (charter D153:
// there is exactly one such rule, and the fold is never raised).
function foldCap() {
  const anchor = APP_CSS.indexOf(".app-shell { flex-direction: column; }");
  assert.ok(anchor > 0, "the shell-fold block must exist");
  const at = APP_CSS.lastIndexOf("@media (max-width: 720px)", anchor);
  const block = APP_CSS.slice(at, APP_CSS.indexOf("\n}\n", at) + 3);
  const m = block.match(/max-height:\s*calc\(\s*(\d+(?:\.\d+)?)vh\s*-\s*(\d+(?:\.\d+)?)px\s*\)/);
  assert.ok(m, "the folded strip must be capped by a vh-minus-topbar calc — a bare Nvh cap cannot be an identity");
  return { vh: Number(m[1]) / 100, minus: Number(m[2]) };
}

// The topbar the cap has to cancel, READ FROM THE SHIPPED BYTES rather than
// restated (review fix, cch-w15-s1-r). The identity below is `cap - TOPBAR = 4`;
// a hard-coded 56 would keep the test green while a taller topbar — a banner, a
// second chip row — silently ate the whole 4px margin the driven run measured.
// Deriving it means the growth reds HERE, in the cheap unit leg, instead of
// only in a browser leg nobody runs on every push.
function topbarHeight() {
  const at = APP_CSS.indexOf("\n.topbar {");
  assert.ok(at > 0, "the .topbar rule must exist — the fold cap is defined against its height");
  const block = APP_CSS.slice(at, APP_CSS.indexOf("\n}\n", at) + 3);
  const m = block.match(/height:\s*(\d+(?:\.\d+)?)px/);
  assert.ok(m, "the topbar must declare a fixed px height — a fluid topbar makes the fold cap unprovable here");
  return Number(m[1]);
}

test("the folded shell clears the fold bar at EVERY height, as an identity — not at one lucky phone", () => {
  const { vh, minus } = foldCap();
  // Driven in Chrome (--render, both themes): contentTop = cap + TOPBAR exactly.
  // That makes a bare `Nvh` cap a FRACTION of `N + TOPBAR/H`, worst at the
  // SMALLEST height — which is why the shipped 34vh read 0.4836 of H at
  // landscape 390 while passing casual inspection at 800.
  const TOPBAR = topbarHeight();
  const contentTop = (H) => vh * H - minus + TOPBAR;
  // 390 is the BINDING height (landscape 720x390), not 800.
  for (const H of [800, 667, 390]) {
    assert.ok(contentTop(H) <= FOLD_FRACTION * H,
      `contentTop ${contentTop(H)} exceeds the ${FOLD_FRACTION} bar (${FOLD_FRACTION * H}) at H=${H}`);
  }
  // Measured on the shipped shape: 316/320 @800, 262.8/266.8 @667, 152/156 @390 —
  // a CONSTANT 4px of margin, which only holds because the calc cancels the
  // topbar. Restate that as the identity, so a cap that merely happens to fit
  // one height cannot satisfy this test.
  assert.equal(minus - TOPBAR, 4, `the cap must cancel the topbar (calc(${vh * 100}vh - ${minus}px) over a ${TOPBAR}px bar), leaving a height-independent 4px margin — if the topbar grew, the cap must grow with it`);
  assert.equal(vh, FOLD_FRACTION, "the cap's fraction IS the bar — any other value makes the margin drift with height");
});

test("the fold bar is a real bar: it still REFUSES the 34vh shape this slice replaced", () => {
  // Anti-vacuity. A bar loose enough to pass everything is not a bar, and the
  // deletion above removed the only other thing that referenced FOLD_FRACTION.
  // The pre-fix shipped shape put .content at 0.34H + 56; at the binding height
  // that is 188.6px against a 156px budget. If FOLD_FRACTION ever loosens to
  // where that passes, Q3 has stopped measuring the defect it was built for.
  const oldShape = (H) => 0.34 * H + 56;
  for (const H of [800, 667, 390]) {
    assert.ok(oldShape(H) > FOLD_FRACTION * H,
      `FOLD_FRACTION ${FOLD_FRACTION} would ACCEPT the 34vh nav wall at H=${H} (${oldShape(H)} <= ${FOLD_FRACTION * H}) — the bar has gone inert`);
  }
  // And the pin's own number must never be acceptable again: 745.88 was the
  // measured wall, and it is 2.27x the budget at H=800.
  assert.ok(745.88 > FOLD_FRACTION * 800,
    "the nav wall the deleted pin allowed must still be a Q3 defect");
});

// ── Q3 MEASURES THE SCREEN; THE FOLDED SHELL IS PINNED SEPARATELY ────────────
//
// cch-w24-bl-q3-fold-budget-is-a-shell-property-at-320. The two tests above are
// about the CSS shape at the widths the boundary walk drives (619 and up). At
// 320 — a width the walk does not reach, and the one people actually hold — the
// SHIPPED numbers are these, measured on origin/main @327ffd96b with
// `--render --widths 320 --cell sites,billing-trial,overview-fleet`:
//
//   cell            aside.sidebar   header.topbar   .content   view-head
//   sites             0 → 260        260 → 344.5      344.5      368.5
//   overview-fleet    0 → 260        260 → 344.5      344.5      368.5
//   billing-trial     0 → 260        260 → 378.5      378.5      402.5
//
// `.content`'s top IS the topbar's bottom, to the pixel. So the old Q3 — the raw
// `.content` offset against 0.4H = 320 — was measuring the SHELL, was over
// budget on every screen tried, and no screen could have passed it.
const W24_AT_320 = {
  sites:          { chromeBottom: 344.5, contentTop: 344.5, anchorTop: 368.5 },
  "overview-fleet": { chromeBottom: 344.5, contentTop: 344.5, anchorTop: 368.5 },
  "billing-trial":{ chromeBottom: 378.5, contentTop: 378.5, anchorTop: 402.5 },
};
const V = (m, over = {}) => foldVerdict({ vh: 800, ...m, ...over });

test("THE ROW'S DEFECT: the OLD Q3 shape is unreachable at 320 on every screen measured", () => {
  // Anti-vacuity for everything below: if this ever passes, the split stopped
  // being a fix and started being a loosening.
  for (const [name, m] of Object.entries(W24_AT_320)) {
    assert.ok(m.contentTop > FOLD_FRACTION * 800,
      `${name}: the raw .content offset ${m.contentTop} must still bust the ${FOLD_FRACTION * 800}px budget — that IS the defect this row filed`);
  }
});

test("Q3 now measures the SCREEN: the same cells clear the budget with room, and the shell is what was over", () => {
  for (const [name, m] of Object.entries(W24_AT_320)) {
    const v = V(m);
    assert.equal(v.screenTop, 24, `${name}: the screen's first box starts 24px below the folded chrome at 320`);
    assert.equal(v.foldOver, false, `${name}: a 24px screen contribution must not read as below the fold`);
    assert.equal(v.budget, 320);
  }
  // At 900 the sidebar is a left COLUMN, so nothing is stacked above .content
  // and the chrome is the 56px topbar: measured screenTop 32.
  const wide = V({ chromeBottom: 56, contentTop: 56, anchorTop: 88 });
  assert.equal(wide.screenTop, 32);
  assert.equal(wide.foldOver, false);
  assert.equal(wide.chromeOver, false, "one ceiling covers the whole width axis — the unfolded chrome is far under it");
});

test("MUTATION — push a screen's first box past the budget and Q3 REDS", () => {
  // The browser-side mutation is `.view-head { margin-top: 400px }`; this is the
  // same arithmetic without a Chrome. 344.5 + 24 + 400 = 768.5.
  const pushed = V({ ...W24_AT_320.sites, anchorTop: 768.5 });
  assert.equal(pushed.screenTop, 424);
  assert.equal(pushed.foldOver, true, "a screen that puts 424px above its own first box must be a Q3 defect");
  assert.equal(pushed.chromeOver, false, "and it must NOT be blamed on the shell — the chrome did not move");
  // The bar is where it is claimed to be, on both sides of the edge.
  assert.equal(V({ ...W24_AT_320.sites, anchorTop: 344.5 + 320 }).foldOver, false, "exactly at budget is not over");
  assert.equal(V({ ...W24_AT_320.sites, anchorTop: 344.5 + 320.5 }).foldOver, true, "half a pixel over IS over");
});

test("MUTATION — grow the shell and the CHROME PIN reds, at the pixel", () => {
  // The browser-side mutation is `.topbar { padding-block: 8px }`; here it is
  // the number. The pin sits exactly ON the worst value origin/main prints, in
  // the FLEET_ROW_RESIDUAL shape this file already cites: it reds if the number
  // GROWS, by any amount.
  assert.equal(V({ ...W24_AT_320["billing-trial"], chromeBottom: SHELL_CHROME_CEILING }).chromeOver, false,
    "the shipped worst must be exactly AT the pin, not under it — slack is a shell that can grow unwatched");
  assert.equal(V({ ...W24_AT_320["billing-trial"], chromeBottom: SHELL_CHROME_CEILING + 0.5 }).chromeOver, true,
    "half a pixel of shell growth must red the pin");
  assert.equal(V({ ...W24_AT_320["billing-trial"], chromeBottom: SHELL_CHROME_CEILING + 16 }).chromeOver, true);
});

test("THE PIN IS THE WORST PRINTED NUMBER, NOT THE ONE THE FILING QUOTED", () => {
  // What the filing got wrong: it quotes 344.5 as "the folded chrome cost at
  // 320". That is the NARROWER of the two shipped values — billing-trial prints
  // 378.5 at the same width. A 344.5 pin would red billing-trial on the first
  // run, re-creating the unreachable-budget defect this row exists to remove.
  const printed = Object.values(W24_AT_320).map((m) => m.chromeBottom);
  assert.equal(Math.max(...printed), SHELL_CHROME_CEILING,
    "the ceiling must BE a value the instrument printed on origin/main — never arithmetic, never the narrower one");
  for (const [name, m] of Object.entries(W24_AT_320)) {
    assert.equal(V(m).chromeOver, false, `${name}: no shipped cell may be over the pin on the day it lands`);
    assert.equal(foldVerdict({ vh: 800, ...m, ceiling: 344.5 }).chromeOver, name === "billing-trial",
      `pinning at the filing's 344.5 would have refused billing-trial — which is why it is not the pin`);
  }
});

test("a probe that loses the chrome reports a WORSE number, never a better one", () => {
  // chromeBottom 0 is what a renamed .topbar/.sidebar produces. The verdict then
  // degenerates to the raw offset the old Q3 read — 402.5 at 320, over budget —
  // so the failure mode of the measurement is a RED, not a silent green.
  const blind = V({ ...W24_AT_320["billing-trial"], chromeBottom: 0 });
  assert.equal(blind.screenTop, 402.5);
  assert.equal(blind.foldOver, true, "losing the chrome must not be able to look like a pass");
});

test("the chrome selectors and the pin's row are NAMED, so the number can be re-derived", () => {
  assert.deepEqual(SHELL_CHROME_SELECTORS, ["aside.sidebar", "header.topbar"],
    "the folded chrome is an enumerated list — a class regex would sweep in a screen's own header");
  assert.equal(CHROME_PIN_ROW, "cch-w24-bl-q3-fold-budget-is-a-shell-property-at-320",
    "a pin without the row that set it is a number nobody can move deliberately");
});

// ── Q2's named lists ─────────────────────────────────────────────────────────

test("hiding utilities are ENUMERATED, so a class merely containing 'hidden' is not skipped", () => {
  assert.ok(HIDING_UTILITIES.includes("visually-hidden"));
  assert.ok(!HIDING_UTILITIES.includes("is-hidden-until-hover"));
  assert.equal(HIDING_UTILITIES.some((u) => u.includes("*")), false, "no globs — a regex is what over-skips");
});

// ── CUE_STUCK asks the CUE'S OWN AXIS ────────────────────────────────────────
//
// NOT A SOURCE REGEX, AND NOT A SECOND IMPLEMENTATION. cueStuckVerdict and
// cueAxisOfMask are the very functions the probe injects with .toString(), so
// these arms drive the code headless Chrome runs. What is asserted is the
// DECISION, on numbers that came off a real render — the mistake GR118 records
// is testing a story ABOUT the pixels, and the antidote is to feed the real
// decision function the real measurements.
//
// THE MEASUREMENT, DRIVEN (breakpoint-sweep.mjs --render --cell operator
// --widths 720 --theme light --height 800):
//   aside.sidebar.is-nav-clipped 40px vertical — clipped on y
//   (scrollHeight 503 > clientHeight 259) — the cue is telling the truth
// The same run on origin/main printed:
//   note CUE_STUCK operator/light@720: aside.sidebar.is-nav-clipped shows a
//   40px edge cue while it FITS

// The masks as the STYLESHEET authors them, read out of app.css rather than
// typed here — flip a `to bottom` to a `to right` in the artifact and this
// test moves with it.
const MASK_DECLS = [...APP_CSS.matchAll(/(?:^|[\s;{])mask-image:\s*([^;]+);/g)].map((m) => m[1].trim());

test("cueAxisOfMask reads the axis off every mask app.css actually ships", () => {
  assert.ok(MASK_DECLS.length >= 2, `expected the shipped masks; found ${MASK_DECLS.length}`);
  const axes = MASK_DECLS.map(cueAxisOfMask);
  assert.ok(axes.every((a) => a === "x" || a === "y"),
    `every shipped mask must resolve to ONE axis; got ${JSON.stringify(axes)} for ${JSON.stringify(MASK_DECLS)}`);
  // The two shapes this sweep has to tell apart, named by the property they carry.
  const navFade = MASK_DECLS.filter((d) => d.includes("--nav-fade"));
  const matrixFade = MASK_DECLS.filter((d) => d.includes("--set-matrix-fade"));
  assert.ok(navFade.length && matrixFade.length, "both cue masks must still be in app.css for this arm to mean anything");
  for (const d of navFade) assert.equal(cueAxisOfMask(d), "y", "--nav-fade is a VERTICAL mask — this is the defect's whole point");
  for (const d of matrixFade) assert.equal(cueAxisOfMask(d), "x", "--set-matrix-fade is a HORIZONTAL mask");
});

test("cueAxisOfMask reads the COMPUTED forms too — Chrome drops the default `to bottom`", () => {
  assert.equal(cueAxisOfMask("linear-gradient(rgb(0, 0, 0) calc(100% - 40px), rgba(0, 0, 0, 0))"), "y",
    "a gradient with NO direction token IS `to bottom` — reading it as unknown would make the vertical case guess");
  assert.equal(cueAxisOfMask("linear-gradient(to right, rgb(0, 0, 0) calc(100% - 48px), rgba(0, 0, 0, 0))"), "x");
  assert.equal(cueAxisOfMask("linear-gradient(90deg, rgb(0, 0, 0), rgba(0, 0, 0, 0))"), "x");
  assert.equal(cueAxisOfMask("linear-gradient(180deg, rgb(0, 0, 0), rgba(0, 0, 0, 0))"), "y");
  assert.equal(cueAxisOfMask("linear-gradient(to bottom right, rgb(0, 0, 0), rgba(0, 0, 0, 0))"), "both");
  // Unreadable — and unreadable must mean QUIETER, never louder (the caller
  // then asks BOTH axes, so it can never note about an axis it did not measure).
  assert.equal(cueAxisOfMask("none"), null);
  assert.equal(cueAxisOfMask(""), null);
  assert.equal(cueAxisOfMask("radial-gradient(circle, rgb(0,0,0), rgba(0,0,0,0))"), null);
});

// The folded sidebar as measured at 720x800, in one object, so every arm below
// is a MUTATION of one real render rather than four inventions.
const FOLDED_SIDEBAR = {
  cue: 40,
  maskImage: "linear-gradient(to bottom, rgb(0, 0, 0) calc(100% - 40px), rgba(0, 0, 0, 0))",
  scrollW: 720, clientW: 720,   // fits horizontally — which is ALL the old gate asked
  scrollH: 503, clientH: 259,   // and is 244px short vertically, which is why the cue is live
};

test("THE DEFECT: a VERTICALLY clipped strip with a VERTICAL cue is not stuck", () => {
  const v = cueStuckVerdict(FOLDED_SIDEBAR);
  assert.equal(v.note, false, "the cue is telling the truth — 503 does not fit in 259");
  assert.equal(v.axis, "y");
  assert.match(v.why, /scrollHeight 503 > clientHeight 259/);
  // THE OLD GATE, RESTATED, so this arm proves the AXIS changed the verdict and
  // not the numbers: a horizontal-only fit test says "it fits" on these very
  // measurements, which is the note origin/main printed 78 times.
  const oldGateSaysStuck = FOLDED_SIDEBAR.cue > 0 && !(FOLDED_SIDEBAR.scrollW > FOLDED_SIDEBAR.clientW + 1);
  assert.equal(oldGateSaysStuck, true,
    "if the horizontal-only gate did NOT fire on these numbers this arm is vacuous — it would be asserting a fix for a case that never reached the old code");
});

test("MUTATION: the note still fires on a cue live over something that FITS on the cue's own axis", () => {
  const fitsVertically = { ...FOLDED_SIDEBAR, scrollH: 259, clientH: 259 };
  const v = cueStuckVerdict(fitsVertically);
  assert.equal(v.note, true, "a 40px vertical fade over a strip that fits vertically IS stuck — the note must not have gone inert");
  assert.equal(v.axis, "y");
});

test("the HORIZONTAL twin decides on x, in both directions", () => {
  const matrix = {
    cue: 48,
    maskImage: "linear-gradient(to right, rgb(0, 0, 0) calc(100% - 48px), rgba(0, 0, 0, 0))",
    scrollW: 1029, clientW: 1000, scrollH: 300, clientH: 300,
  };
  assert.equal(cueStuckVerdict(matrix).note, false, "clipped on x with an x cue — honest");
  assert.equal(cueStuckVerdict({ ...matrix, scrollW: 1000 }).note, true, "fits on x with an x cue — stuck");
  // AND THE CROSS-AXIS CASE, which is the whole bug in one line: a HORIZONTAL
  // cue over a box clipped only VERTICALLY is stuck, and a vertical-only gate
  // would be exactly as wrong in that direction.
  assert.equal(cueStuckVerdict({ ...matrix, scrollW: 1000, scrollH: 900 }).note, true);
});

test("a cue the element does not OWN is not its note — the 78 descendant copies", () => {
  // svg.nav-ico inside the folded strip: --nav-fade is registered
  // `@property { inherits: false }`, so the child computes 0px. The 40px the
  // old arm reported came from the probe's own ancestor walk.
  assert.equal(cueStuckVerdict({ ...FOLDED_SIDEBAR, cue: 0, scrollW: 16, clientW: 16, scrollH: 16, clientH: 16 }).note, false);
  assert.match(APP_CSS, /@property\s+--nav-fade\s*\{[^}]*inherits:\s*false/,
    "this arm's premise IS the artifact: if --nav-fade ever starts inheriting, a descendant really does carry the cue and the ownership rule is wrong");
  assert.match(APP_CSS, /@property\s+--set-matrix-fade\s*\{[^}]*inherits:\s*false/);
});

test("an UNREADABLE mask asks BOTH axes — quieter, never louder", () => {
  const noMask = { cue: 12, maskImage: "none", scrollW: 100, clientW: 100, scrollH: 100, clientH: 100 };
  assert.equal(cueStuckVerdict(noMask).note, true, "fits on both axes with a live cue — still a note");
  assert.equal(cueStuckVerdict(noMask).axis, "both");
  assert.equal(cueStuckVerdict({ ...noMask, scrollH: 400 }).note, false, "clipped on EITHER axis is enough to silence an unnamed axis");
  assert.equal(cueStuckVerdict({ ...noMask, scrollW: 400 }).note, false);
});

// ── the HEIGHT axis, both halves ─────────────────────────────────────────────
//
// The derived half is VACUOUSLY GREEN on today's app.css — it refuses nothing,
// because there is nothing to refuse. Two things follow, and both are pinned
// here: the vacuity must be TRUE (zero height-bearing @media, not "the parser
// missed them"), and the refusal must fire the moment one appears.

test("the height half of a prelude is no longer eaten by the width half", () => {
  // THE DEFECT, RESTATED AS A TEST. `(max-width: 720px) and (max-height: 400px)`
  // used to lose its height clause with NO unresolved entry: the width eater
  // consumed the only `width` token before the residue check, and the parser
  // was never asked about height at all.
  const clause = "(max-width: 720px) and (max-height: 400px)";
  assert.deepEqual(parseWidthClause(clause).boundaries, [720]);
  assert.deepEqual(parseWidthClause(clause).unresolved, []);
  assert.deepEqual(parseHeightClause(clause).boundaries, [400], "the height half must survive the width pass");
  const r = parseMediaBreakpoints(`@media ${clause} {.a{b:c}}`);
  assert.deepEqual(r.breakpoints, [720]);
  assert.deepEqual(r.heights, [400]);
});

test("a height query is not a width query, and vice versa", () => {
  assert.deepEqual(parseHeightClause("(max-width: 812px)").boundaries, []);
  assert.deepEqual(parseHeightClause("(max-width: 812px)").unresolved, []);
  assert.deepEqual(parseWidthClause("(max-height: 600px)").boundaries, []);
  assert.deepEqual(parseHeightClause("(max-height: 600px)").boundaries, [600]);
  assert.deepEqual(parseHeightClause("(height <= 600px)").boundaries, [600]);
});

test("an UNREADABLE height is REFUSED too, on the same terms as a width", () => {
  const r = parseMediaBreakpoints("@media (max-height: 40rem){.a{b:c}}");
  assert.deepEqual(r.heights, []);
  assert.equal(r.heightUnresolved.length, 1);
});

test("THE VACUITY IS REAL: app.css declares ZERO height-bearing @media today", () => {
  // If this ever stops being true the derived refusal stops being vacuous, and
  // the header line that SAYS it is vacuous has to change with it.
  const r = parseMediaBreakpoints(APP_CSS);
  assert.deepEqual(r.heights, [], "a height-bearing @media appeared — legA's 'VACUOUSLY GREEN' line is now a lie");
  assert.deepEqual(r.heightUnresolved, []);
});

test("a height-bearing @media the declared set does not carry is REFUSED by value", () => {
  const r = coverageReport({ css: APP_CSS + "\n@media (max-height: 600px){.p{c:r}}", html: INDEX_HTML });
  assert.equal(r.ok, false);
  assert.deepEqual(r.heights.uncovered, [600]);
  // and a height the set DOES carry is fine — the refusal is about coverage,
  // not about the mere existence of a height query
  assert.equal(coverageReport({ css: APP_CSS + "\n@media (max-height: 390px){.p{c:r}}", html: INDEX_HTML }).heights.uncovered.length, 0);
});

test("every declared HEIGHT carries a written reason, landscape 390 among them", () => {
  for (const h of HEIGHTS) {
    assert.ok(HEIGHT_REASONS[h] && HEIGHT_REASONS[h].length > 40, `height ${h} needs a written reason, not a number`);
  }
  assert.ok(HEIGHTS.includes(390), "390 is the BINDING height for the fold bar — a set without it cannot see the defect it was built for");
  assert.ok(HEIGHTS.includes(RENDER_HEIGHT), "the height Leg B actually renders at must be a member of the declared axis");
  assert.equal(Object.keys(HEIGHT_REASONS).length, HEIGHTS.length, "a reason for a height that is not declared is rot");
});

// ── the height axis is DRIVEN, not merely declared ───────────────────────────
//
// cch-w16-bl-legb-drives-one-of-three-heights: HEIGHTS declared [390,667,800]
// and Leg B pinned setDeviceMetricsOverride to RENDER_HEIGHT, so two thirds of
// the declared axis was a wish. `--height a,b,c` drives them, refuses an
// undeclared value by name, and the run reconciles what it ASKED for against
// the window.innerHeight the cells REPORTED.
//
// DRIVEN (--render --cell operator --widths 720 --height 390,667,800):
//   ✓ heights — 3/3 declared height(s) DRIVEN and read back from
//     window.innerHeight: 390, 667, 800
//   ✓ Q3 fold — worst .content top per height: 390px -> 152 against a 156px
//     budget · 667px -> 262.8 against a 267px budget · 800px -> 316 / 320

test("--height selects declared heights BY NAME, in the order asked", () => {
  const r = selectNames(HEIGHTS.map(String), "800,390");
  assert.deepEqual(r.selected, ["800", "390"]);
  assert.deepEqual(r.unknown, []);
});

test("THE TYPO MUST NOT NARROW SILENTLY HERE EITHER: an undeclared height is REPORTED BY NAME", () => {
  const r = selectNames(HEIGHTS.map(String), "390,500,667");
  assert.deepEqual(r.unknown, ["500"], "the refusal has to be able to NAME 500 — 'no match' over the whole list is what lets a typo shrink a run");
  assert.deepEqual(r.selected, ["390", "667"], "and the two that matched are known, so the refusal can say what it is refusing INSTEAD of");
  // the MUTATION: declare 500 and the same call stops refusing — proving the
  // arm reads HEIGHTS rather than a second literal of it
  assert.deepEqual(selectNames([...HEIGHTS.map(String), "500"], "390,500,667").unknown, []);
});

test("the DEFAULT loop is ONE height, and the decision carries its own render counts", () => {
  assert.deepEqual(RENDER_HEIGHTS_DEFAULT, [RENDER_HEIGHT], "the default loop is a DECISION, and it is one height");
  assert.ok(HEIGHTS.includes(RENDER_HEIGHTS_DEFAULT[0]), "the default must be a member of the declared axis");
  // THE COST IS RECOUNTED FROM THE TABLES, not read off the prose. This is the
  // criterion "the default render-loop cost is stated with a number": the two
  // numerals in HEIGHT_REASONS are the ones CELLS/THEMES/WIDTHS/HEIGHTS
  // actually multiply out to, so a table that grows makes the sentence red
  // instead of quietly stale.
  const one = CELLS.length * THEMES.length * 1 * WIDTHS.length;
  const all = CELLS.length * THEMES.length * HEIGHTS.length * WIDTHS.length;
  // task-197a30115b0d8a7d (2026-09-24): 26 -> 36 cells moved these from
  // 1092/3276, RE-DERIVED from the tables (36 x 2 x 21, then x3), and the
  // HEIGHT_REASONS sentence below was re-written to the new pair.
  assert.equal(one, 1512);
  assert.equal(all, 4536);
  const reason = HEIGHT_REASONS[RENDER_HEIGHT];
  assert.ok(reason.includes(String(one)), `HEIGHT_REASONS[${RENDER_HEIGHT}] must state the default-loop render count ${one}`);
  assert.ok(reason.includes(String(all)), `HEIGHT_REASONS[${RENDER_HEIGHT}] must state what walking all ${HEIGHTS.length} heights costs (${all})`);
  assert.ok(/--height/.test(reason), "and it must name the flag that opts in, or the decision is a dead end");
});

test("heightDriveReport is clean only when every ASKED height was MEASURED", () => {
  const ok = heightDriveReport({ asked: HEIGHTS, seen: new Set(HEIGHTS) });
  assert.equal(ok.ok, true);
  assert.deepEqual(ok.driven, [390, 667, 800]);
  assert.deepEqual(ok.undriven, []);
});

test("MUTATION — DROP ONE HEIGHT FROM THE DRIVE AND IT REFUSES BY VALUE", () => {
  // This IS the shipped defect, in the shape the run would now catch: the loop
  // asks for three and the viewport only ever became 800.
  const r = heightDriveReport({ asked: HEIGHTS, seen: new Set([800]) });
  assert.equal(r.ok, false, "asking for three heights and measuring one must NOT be reportable as covered");
  assert.deepEqual(r.undriven, [390, 667], "and it has to name WHICH — 390 is the binding height for the fold bar");
  assert.deepEqual(r.driven, [800]);
  // the origin/main shape exactly: --height 390 asked, RENDER_HEIGHT measured
  const pinned = heightDriveReport({ asked: [390], seen: new Set([800]) });
  assert.equal(pinned.ok, false);
  assert.deepEqual(pinned.undriven, [390]);
  assert.deepEqual(pinned.unasked, [800], "a viewport nobody asked for is its own refusal — the override did not take");
});

test("the Q3 fold budget is met at EVERY driven height, including landscape 390", () => {
  // The driven numbers above, re-derived rather than retyped: the shipped
  // `max-height: calc(40vh - 60px)` makes contentTop = 0.4H - 4 an identity,
  // so the margin is 4px at every height and the bar is FOLD_FRACTION * H.
  const measured = { 390: 152, 667: 262.8, 800: 316 };
  for (const h of HEIGHTS) {
    assert.ok(measured[h] != null, `height ${h} has no driven Q3 number quoted here`);
    assert.ok(measured[h] <= FOLD_FRACTION * h,
      `driven contentTop ${measured[h]} at H=${h} exceeds the ${FOLD_FRACTION} bar (${FOLD_FRACTION * h})`);
    assert.ok(Math.abs(measured[h] - (FOLD_FRACTION * h - 4)) < 1.5,
      `the identity contentTop = ${FOLD_FRACTION}H - 4 must hold at H=${h}: expected ~${FOLD_FRACTION * h - 4}, drove ${measured[h]}`);
  }
  // NOT VACUOUS: the 34vh shape this slice's predecessor replaced fails the
  // same comparison at the same heights.
  for (const h of HEIGHTS) assert.ok(0.34 * h + 56 > FOLD_FRACTION * h, `the old shape must still bust the bar at H=${h}`);
});

// ── the THEME axis, and the trap that would red it on day one ────────────────

test("the theme census is exactly 2, read from BOTH artifacts", () => {
  const members = parseThemeMembers(APP_CSS, INDEX_HTML);
  assert.deepEqual(members, ["dark", "light"]);
  assert.deepEqual(members, THEMES);
  // `light` is declared ONLY in the shell — app.css has no light selector — so
  // a CSS-only derivation would report a ONE-member axis and drive half of it.
  assert.deepEqual(parseThemeMembers(APP_CSS, "<html></html>"), ["dark"]);
});

test("THE DAY-ONE TRAP: data-bp-theme identity is NOT the theme axis", () => {
  // The console carries a second, orthogonal switch with FIVE values. A
  // derivation written as "any data-*theme* selector" derives SEVEN members and
  // reds on an untouched tree. This assertion is what stops that rewrite.
  const accents = accentIdentities(APP_CSS);
  assert.deepEqual(accents, ["charple", "ember", "evergreen", "fjord", "iris", "neutral"]);
  for (const a of accents) {
    assert.ok(!parseThemeMembers(APP_CSS, INDEX_HTML).includes(a), `accent identity ${a} must not leak into the theme axis`);
  }
  // index.html's root carries BOTH attributes; only data-theme is a theme
  assert.deepEqual(parseThemeMembers("", '<html data-theme="light" data-bp-theme="evergreen">'), ["light"]);
});

test("the theme axis refuses in BOTH directions", () => {
  const added = coverageReport({ css: APP_CSS + '\n[data-theme="sepia"] .p{c:r}', html: INDEX_HTML });
  assert.equal(added.ok, false);
  assert.deepEqual(added.themes.uncovered, ["sepia"]);
  // removed: `light` lives only in the shell, so dropping it there is the whole
  // mutation — and it is why the sweep grew a BREAKPOINT_SWEEP_HTML seam
  const dropped = coverageReport({ css: APP_CSS, html: INDEX_HTML.replace(' data-theme="light"', "") });
  assert.equal(dropped.ok, false);
  assert.deepEqual(dropped.themes.phantom, ["light"]);
});

// ── axisCoverage, and the removed-breakpoint hole it pays ────────────────────

test("axisCoverage names both directions and is empty on an agreeing pair", () => {
  assert.deepEqual(axisCoverage([1, 2], [1, 2]), { uncovered: [], phantom: [] });
  assert.deepEqual(axisCoverage([1, 2, 3], [1, 2]).uncovered, [3]);
  assert.deepEqual(axisCoverage([1], [1, 2]).phantom, [2]);
});

test("A BREAKPOINT THE STYLESHEET DROPS IS REFUSED — the hole cch-w15-bl-lega-cannot-refuse-removed-breakpoint named", () => {
  // Before this, the sweep kept driving 899/900/901 against a rule that no
  // longer existed and printed four DERIVED breakpoints against a thirteen-width
  // walk under a green tick. cch-w16-s8 then reached that state for real by
  // deleting app.css's `max-width: 900px` tier rule, and this refusal caught it
  // (Leg A exit 2, `PHANTOM breakpoint 900px`).
  //
  // RE-ARMED ON 620, AND THE OBVIOUS RE-ARM IS VACUOUS. This used to mutate the
  // 900px declarations. With the tier rule gone the only 900 left in app.css is
  // `@media (min-width: 900px)`, and re-pointing at it PROVES NOTHING: 899 is
  // declared THREE times (`max-width: 899px` twice, plus that block), so the
  // axis reads [620,720,768,899] before AND after and `r.ok` comes back TRUE. A
  // byte-diff clamp (`assert.notEqual(css, APP_CSS)`) passes on that no-op too,
  // which is exactly the shape of guard this wave exists to stop shipping.
  //
  // So mutate BY VALUE onto an EXISTING breakpoint: X -> Y removes X from the
  // derived axis without inventing a new one, and BREAKPOINTS still declares it
  // — a phantom, by construction.
  //
  // RE-ARMED AGAIN ON 740 (W20-S8), AND THE 620 RE-ARM WENT VACUOUS EXACTLY THE
  // WAY 900 DID. W20-S8's block is `@media (min-width: 621px) and (max-width:
  // 740px)`, and a `min-width: N` prelude parses as the boundary N-1 — the same
  // rule that keeps 899 alive through `@media (min-width: 900px)`. So 620 became
  // DOUBLY declared: mutating every `max-width: 620px` to 720 now leaves the
  // derived axis UNCHANGED at [620,720,740,768,830,899] and `r.ok` comes back
  // TRUE (driven, before this re-arm: this test failed on `r.ok` alone). 740 is
  // declared exactly ONCE in app.css, so `max-width: 740px` -> `max-width: 768px`
  // removes it and invents nothing. THE LESSON IS THE STANDING ONE: a mutation
  // aimed at a value some other rule ALSO declares proves nothing, and only
  // re-driving it says which value that is today.
  const css = APP_CSS.replace(/max-width: 740px/g, "max-width: 768px");
  // THE CLAMP IS A POST-CONDITION, NOT A BYTE DIFF: assert the property the
  // mutation was for — that no 620px declaration survives it — so a regex that
  // silently stops matching cannot leave this test asserting about unmutated
  // bytes. IF THIS LINE REDS, DO NOT DELETE IT: it means app.css grew a 620
  // declaration in a syntax this replace misses (range syntax `(width <= 620px)`,
  // a `min-width: 620px` complement, a different space run). Widen the mutation
  // to cover it; the clamp reding IS the guard working. It also reds on a
  // COMMENT that merely mentions 620px — the parser strips comments and this
  // count does not — and that is the one case where the fix is to reword the
  // comment (app.css's own `NOT TOUCHED, DELIBERATELY` line is the standing
  // precedent for a breakpoint named inside one — grep -n it).
  assert.equal((css.match(/740px/g) || []).length, 0,
    "the 740px mutation left a 740px occurrence behind — app.css names 740 in a form " +
    "`max-width: 740px` does not match (range syntax `(width <= 740px)`, a `min-width` " +
    "complement, a different space run, or a comment), so the phantom below would be " +
    "proving nothing. Widen the mutation, never remove this clamp.");
  const r = coverageReport({ css, html: INDEX_HTML });
  assert.equal(r.ok, false);
  assert.deepEqual(r.phantomBreakpoints, [740]);
  assert.deepEqual(r.breakpoints, [620, 720, 768, 830, 899, 904], "the mutation really did remove it — otherwise the refusal above is vacuous");
  // and the unmutated tree is clean, so this is the mutation talking
  assert.deepEqual(coverageReport({ css: APP_CSS, html: INDEX_HTML }).phantomBreakpoints, []);
});

// ── the SCENARIO axis: a committed literal that can actually lose ────────────

// cch-w16-s4 moved this census by one: `sites-on-instance` is the 100th
// scenario and the 75th residue entry. That is the point of a typed-out
// literal — a slice that adds a scenario has to come here and say so.
// cch-w21-s3 moved it again: `fleet-cruel-content` was the 101st scenario and
// the 76th residue entry. THAT EDIT WAS FORCED, NOT OPTIONAL — the bare sweep
// exited 2 with `UNLISTED scenario "fleet-cruel-content"` and this test exited
// 1 on 100/75, which is exactly the "come here and say so" the literal exists
// to compel. Four numbers moved and every one of them is derived from
// `scenarioReport`, never typed from memory.
// cch-w25-s3 moved it, and both halves refused again:
// `site-deploy-rail-failed` — the first fixture in this harness to carry a
// deploy-rail STAGE entry — is the 102nd scenario and the 77th residue entry,
// and the sweep exited 2 while this test exited 1 on 101/76. The numbers below
// are `scenarioReport`'s, re-read after the entry landed.
// cch-w34-s6 REVIEW moved it: `overview-never-reported` — the
// first fixture for the never-reported state the slice made reachable — is the
// 103rd scenario and the 78th residue entry. It refused exactly as designed:
// this test exited 1 on 102/77 before these four numbers were re-read from
// `scenarioReport`, which is the literal doing its job on a REVIEW edit rather
// than a builder one.
// cch-w37-s6 moved it: `operator-me-unreadable` — the first fixture that can
// fail the /v1/me READ while keeping the account present, and therefore the
// first one to reach meState()=="failed" at all — is the 104th scenario and
// the 79th residue entry. It refused exactly as designed: the bare sweep
// exited 2 with `UNLISTED scenario "operator-me-unreadable" (family
// hash:#operator)` and this test exited 1 on 103/78 before the four numbers
// below were RE-READ from `scenarioReport` (charter D413 — cch-w35-s4's brief
// carried target numbers that were wrong; these are derived, never copied).
// cch-w38-s1 moved it: `panel-overview-member` — the first plain-member
// fixture outside GR33's settings scope, and the BEFORE/AFTER pin for the
// instance rail's authority answer — is the 105th scenario and the 80th
// residue entry. All three guards refused first, by name: the sweep exited 2
// on `UNLISTED scenario "panel-overview-member"`, smoke on `CENSUS: 1
// committed scenario(s) have NO expectation`, and this file failed FOUR tests
// (17, 21, 44, 47) on 104/79. The numbers below are `scenarioReport`'s,
// re-read after the entry landed.
// cch-w39-s1 moved it: `billing-me-unreadable` — the first fixture that fails
// the /v1/me read on a screen that makes a ROLE CLAIM (an owner told "Only
// the team owner can manage billing.") — is the 106th scenario and the 81st
// residue entry. It refused exactly as designed: the bare sweep exited 2 with
// `UNLISTED scenario "billing-me-unreadable" (family hash:#billing)` and this
// test exited 1 on 105/80 before the four numbers below were RE-READ from
// `scenarioReport` on the merged tree, never carried from the brief.
// cch-w45-s1 moved it by TWO: `members-admin-actor` and
// `members-peer-owner` — the first fixtures whose acting principal is not the
// roster's row 0, and so the first that can ask a rank-relative predicate about
// a row the actor does NOT outrank — are the 107th and 108th scenarios and the
// 82nd and 83rd residue entries. It refused exactly as designed: the bare sweep
// exited 2 with `UNLISTED scenario "members-admin-actor" (family hash:#settings)`
// (and the twin on the next line) and this test exited 1 on 106/81 before the
// five numbers below were RE-READ from `scenarioReport` on that slice's own
// merge base, never carried from the brief. (That sha is deliberately not
// spelled here: a merge base is stale the day after it is written, and this is
// the file that exists to stop typed numerals rotting.)
// cch-w29-bl-deploy-rail-live-site-open-still-nowrap moved it by ONE:
// `site-deploy-rail-live` — the first fixture in this harness able to render
// `.deploy-rail-live`, the rail's OTHER footer, and so the first that can measure
// the site URL inside it — is the 117th scenario and the 92nd residue entry. It
// refused exactly as designed: the bare sweep exited 2 with `UNLISTED scenario
// "site-deploy-rail-live" (family hash:#site)` and this test exited 1 on 119/93
// before the numbers below were RE-READ from `scenarioReport`. (It LANDED as the
// 120th/94th; cch-w53-bl's env-var Option A then deleted three scenarios and two
// residue entries beneath it — a chronicle ordinal is a landing SLOT, and the
// ceiling arm below re-reads the census rather than trusting the slot.) They are NOT
// 109/84: several scenarios landed between the block above and this one without
// writing a chronicle block, so the last typed ordinal is never the next slot —
// only the measured census is.
//
// cch-w47-s4 (D527) DERIVED THE TITLE. It used to carry the same five integers
// as a second copy that "no assertion can red" — true, and the reason the
// prescribed fix was a test that parses its own `t.name`. Building the title
// from `scenarioReport` instead DELETES the copy: there is no integer left to
// parse, no parser to maintain, and the harness prints the identical line. The
// five asserts below stay — they are what makes the derived title mean
// something rather than merely echo itself.
//
// task-9b96d39e0fa3d9e5 DELETED the "moved it a Nth time" counters from every
// block above and from the bare sweep's twins: the counter was a second copy
// of a fact the block ORDER already carries, and it rotted twice — two blocks
// both claiming "a fifth time", then an eighth with no sixth — which is D527's
// argument for deleting the title's integer copy, applied to prose. The
// ordinals that remain ("the Nth scenario and the Mth residue entry") are no
// longer unguarded: the chronicle arm below the residue parsers reads these
// bytes and reds on a duplicate landing slot, an out-of-order block, or an
// ordinal past the measured census.
//
// ── THE TYPED-COUNTER OWNERSHIP TABLE ────────────────────────────────────────
//
// Read this before you move ANY global integer in the console harness. It
// answers one question — "which single file do I edit, and what re-derives the
// number?" — because the failure this table exists to stop is a builder moving
// a copy and leaving the owner, or moving the owner and leaving a copy.
//
// THIRTEEN typed global counters live across TWO owner files. (The row that
// asked for this table said NINE, measured 2026-08-23; that count is stale on
// both ends — see the two footnotes.) Each number below names exactly ONE
// owner. Anchors are FUNCTION NAMES AND GREPPABLE STRINGS, never line numbers:
// under cloud/priv/static a `<file>:<digits>` citation rots within days and
// reds the Console gate's E11 clause.
//
// OWNER 1 — cloud/priv/static/__preview__/breakpoint-sweep.test.mjs, in the
//   test whose title is BUILT from scenarioReport (grep: `the census
//   reconciles:`). Six numbers, all from ONE measurement:
//
//     r.total            134   grep `assert.equal(r.total, 134)`
//     r.cells             25   grep `assert.equal(r.cells, 25)`
//     r.distinctCovered   24   grep `mixed-fleet is used twice`
//     r.residue          110   grep `110 is the RESIDUE, not the census`
//     r.families          14   grep `assert.equal(r.families, 14)`
//     SCENARIO_RESIDUE   110   grep `the COMMITTED literal, counted from the
//                              committed bytes` — this is residue typed a
//                              SECOND time, deliberately, against the committed
//                              bytes rather than the report. Move BOTH or the
//                              file contradicts itself.
//
//   THIS TABLE IS ITSELF UNGUARDED, and cch-w36-bl found it stale rather than
//   wrong-by-one: on origin/main it read 125 / 101 / 13 while the same tree's
//   own `>> scenarios` line printed 132 · 108 · 13, so it had been carrying a
//   seven-scenario, seven-residue drift under a fully green harness. No arm in
//   this file parses these bytes — the coverage walk above covers the ownership
//   map in breakpoint-sweep.mjs, NOT this table — which is the same shape the
//   census five were in before D527, and it deserves the same remedy. Until an
//   arm reads it, treat every numeral here as a hint and the `>> scenarios`
//   line as the fact.
//
//   RE-DERIVE, never increment: `node cloud/priv/static/__preview__/breakpoint-sweep.mjs`
//   prints the whole set on its `>> scenarios` line —
//   `134 scenarios · 24 distinct covered by 25 cells · 110 residue over 14
//   families (committed literal)`. Read that line and copy from it.
//
// OWNER 2 — cloud/priv/static/__binding_census.mjs (NOT under __preview__, and
//   NOT a node --test file: it is a script that exits 2). Seven numbers in two
//   separate pins:
//
//     EXPECT.total          80   grep `FAIL(2): the PIN no longer sums`
//     EXPECT.elevated       39   (same pin)
//     EXPECT.predicated     34   (same pin)
//     EXPECT.unpredicated    5   (same pin)
//
//     EXPECT_POPULATIONS.reachable      0   grep `FAIL(2m): the unpredicated
//     EXPECT_POPULATIONS.omitted        1   population no longer splits`
//     EXPECT_POPULATIONS.unobservable   4
//
//   RE-DERIVE: `node cloud/priv/static/__binding_census.mjs`. Exit 0 means all
//   seven agree with the artifact; exit 2 prints `expected …` beside `found …`
//   for whichever pin moved. Copy from `found`.
//
// NOT PINNED ANYWHERE, and do not go looking for a literal to move: the unit
// count, the smoke count and the me-envelope count. smoke.mjs builds its
// sentence from `names.length`; .github/workflows/console-harness.yml pins NO
// counter at all — every integer in that file is comment prose and can be
// stale without redding anything.
//
// FOOTNOTE A (why the table is not "five in this file"): the five integers
// used to be typed a SIXTH time in this test's TITLE prose. cch-w47-s4 (D527)
// deleted that copy by BUILDING the title from `scenarioReport` — which is why
// the `test(\`…\`)` line above is a template literal. There is no sixth copy to
// keep in step, and re-introducing a literal title would re-create one.
//
// FOOTNOTE B (why seven and not four in the census): EXPECT_POPULATIONS did
// not exist when the ownership row was filed. It is a second, independent pin
// over the same PIN rows, and it reds on its own die2 with its own `FAIL(2m)`
// prefix. A builder who moves EXPECT and stops has moved half the owner.
//
const census = scenarioReport({ scenarios: SCENARIOS });
test(`the census reconciles: ${census.total} scenarios, ${census.distinctCovered} distinct covered by ${census.cells} cells, ${census.residue} residue over ${census.families} families`, () => {
  const r = scenarioReport({ scenarios: SCENARIOS });
  assert.equal(r.total, SCENARIO_NAMES.length);
  // cch-w53-bl env-var Option A (ruled 2026-09-02): 121 -> 118 scenarios
  // (`env-populated`, `env-write-once-409`, `env-member` deleted with the team
  // env-var feature) and 27 -> 25 cells (the `env` cell, plus the `env-editor`
  // cell that drove the SITE env-blob scenario at the now-deleted
  // `#settings/env` route). Residue 95 -> 94: two env entries left, `env-editor`
  // joined `hash:#site`, the family its own deepLink names. Every integer here
  // was RE-DERIVED after the rebase onto origin/main by running
  // `scenarioReport({scenarios: SCENARIOS})` against the merged tree and reading
  // what it printed — main had moved the census to 121/27/26/95 while this
  // branch was in flight, so the pre-rebase 117/25/24/93 was stale arithmetic.
  // cch-w50-s4 moved it by TWO in ONE commit: `billing-free-owner` (the
  // UNSUBSCRIBED owner — the first fixture ever to reach renderPlanState's
  // upsell arm) and `billing-support-plus` (the first `support_plus` fixture the
  // corpus has held at all). Total 118 -> 120, residue 94 -> 96. CELLS (25),
  // distinctCovered (24) and families (13) are DELIBERATELY UNMOVED: both land
  // in the residue, not a cell, so no cell is added and no scenario changes
  // which cell renders it; and `hash:#billing` already had five members, so two
  // more cannot create a 14th family — a family is created only by a residue
  // scenario whose `familyOf` is new, and both of these are `hash:#billing`.
  // Every integer here was RE-DERIVED at THIS branch's merge base by running
  // `scenarioReport({scenarios: SCENARIOS})` and reading the `>> scenarios`
  // line, never carried from the filing — whose 110->112 / 85->87 / 26 cells /
  // 25 distinct were all stale against a base that already measured
  // 118/25/24/94.
  // cch-w12-followup-login-fixture-gap moves it by ONE: `activity-identity-change`,
  // the corpus's ONLY fixture that answers POST /v1/auth/login with a session —
  // until it, route()'s own `status < 400` login branch was unreachable from
  // every committed scenario and no drive in this harness had ever completed a
  // sign-in. Total 120 -> 121, residue 96 -> 97. CELLS (25), distinctCovered
  // (24) and families (13) are DELIBERATELY UNMOVED: it lands in the residue,
  // not a cell, and its `familyOf` is `hash:#overview` — a family that already
  // had eleven members, so it cannot create a 14th. Its deepLink is #overview
  // and NOT #activity on purpose: `hash:#activity` is one of the two ZERO-residue
  // families this file names by hand ("the two ZERO-residue families are named"),
  // and a fixture landing there would silently retire that arm's subject. The
  // Activity screen it ends on is reached by a warm hash navigation inside
  // smoke.mjs, which is what the drive is measuring anyway.
  // Both integers were RE-DERIVED by RUNNING `node breakpoint-sweep.mjs` on this
  // branch and reading what it PRINTED, never by adding one.
  // cch-w49-s7 moves it by ONE: `billing-unconfigured`, the corpus's first
  // fixture to carry D554's `billing_capability` on the /v1/subscription 200 —
  // so the first from which the console's consumption of that key can be
  // asserted from rendered bytes rather than assumed. Total 121 -> 122, residue
  // 97 -> 98. CELLS (25), distinctCovered (24) and families (13) are
  // DELIBERATELY UNMOVED: it lands in the residue, not a cell, and its familyOf
  // is `hash:#billing` — a family that already had seven members, so it cannot
  // create a 14th. Both integers were RE-DERIVED by RUNNING `node
  // breakpoint-sweep.mjs` on this branch and reading the `>> scenarios` line it
  // PRINTED, never by adding one to the line above.
  // cch-w50-bl moves it by ONE: `billing-forever`, the corpus's first fixture on
  // the admin-granted `forever` comp tier — a plan the server CAN mint
  // (Billing.Subscription's @plans, Billing.grant_forever/1) that no scenario had
  // ever booted, which is why planName painting its raw slug and the
  // Manage-billing section silently vanishing were both invisible here. Total
  // 123 -> 124, residue 99 -> 100. CELLS (25), distinctCovered (24) and families
  // (13) are DELIBERATELY UNMOVED: it lands in the residue, not a cell, and its
  // familyOf is `hash:#billing` — a family that already had eight members, so it
  // cannot create a 14th. Both integers were RE-DERIVED by RUNNING `node
  // breakpoint-sweep.mjs` on this branch and reading the `>> scenarios` line it
  // PRINTED (`124 scenarios · 24 distinct covered by 25 cells · 100 residue over
  // 13 families`), never by adding one to the line above.
  // cch-w39-s2-fu adds `account-modal-me-unreadable`: the account modal in front
  // of a /v1/me that never lands, so modal-oracle can measure #a2f-retry's
  // reachability in a browser. Total 124 -> 125, residue 100 -> 101. CELLS (25),
  // distinctCovered (24) and families (13) are DELIBERATELY UNMOVED: it lands in
  // the residue (modal geometry is modal-oracle's question, not this sweep's)
  // and its familyOf is `no-deeplink`, a family that already had six members, so
  // it cannot create a 14th. Both integers were RE-DERIVED by RUNNING `node
  // breakpoint-sweep.mjs` on this branch and reading the `>> scenarios` line it
  // PRINTED (`125 scenarios · 24 distinct covered by 25 cells · 101 residue over
  // 13 families`), never by adding one to the line above.
  // cch-w38-s1-fu (task-8cf413b005cbcd40) moves it by THREE in ONE commit:
  // `instance-behind-member`, `instance-remove-failed-member` and
  // `instance-failed-member` — the MEMBER arm of the three instance states
  // cch-w45-bl added as owners. Until them, member-authority-sweep.mjs (the
  // console's only rendered-bytes member instrument) could not reach ANY of the
  // three offer sites #12996 fenced: measured on origin/main 661e87d9f3, it
  // exited 0 with 0 findings over both the fenced tree and a tree with #12996's
  // three app.js hunks reverted. Total 125 -> 128, residue 101 -> 104. CELLS
  // (25), distinctCovered (24) and families (13) are DELIBERATELY UNMOVED: all
  // three land in the residue, not a cell, and their familyOf is
  // `hash:#instance` — a family that already had 26 members, so three more
  // cannot create a 14th. Both moved integers were RE-DERIVED by RUNNING `node
  // breakpoint-sweep.mjs` on this branch and reading the `>> scenarios` line it
  // PRINTED (`128 scenarios · 24 distinct covered by 25 cells · 104 residue over
  // 13 families`), never by adding three to the line above.
  // cch-w48-s1-followup added `new-launch-me-unreadable`: the /new launch step in
  // front of a /v1/me that 500s, so the funnel's own [data-me-retry] — until then
  // a string asserted in node and rendered by nothing — is instrumented. That
  // took the corpus 128 -> 129 and the residue 104 -> 105 on main.
  // cch-r16-w11 moves it by THREE more, in ONE commit (the strict:false hazard
  // the 104->105 precedent names): `theater-ready-github`,
  // `theater-ready-github-member` and `theater-failed-member` — the first
  // fixtures to put ANY actor on the /new ready screen with GitHub connected,
  // and the first to put a plain MEMBER on either theater screen at all, so
  // the first able to measure the launch wizard's own team-admin writes both
  // ways. Total 129 -> 132, residue 105 -> 108. CELLS (25), distinctCovered
  // (24) and families (13) are DELIBERATELY UNMOVED: all three land in the
  // residue, not a cell, and their familyOf is `path:/new` — a family that
  // already had five members, so three more cannot create a 14th. Both moved
  // integers were RE-DERIVED, AFTER the rebase onto the main that carries
  // #18064, by RUNNING `node breakpoint-sweep.mjs` on this branch and reading
  // the `>> scenarios` line it PRINTED (`132 scenarios · 24 distinct covered by
  // 25 cells · 108 residue over 13 families`), never by adding three to the
  // line above.
  // cch-w36-bl moves it by ONE, and it is the first block in this chronicle to
  // move the FAMILY count: `activity-denied` — a plain MEMBER on #activity whose
  // /v1/audit is refused, so the first fixture in this corpus able to reach
  // loadActivity's refusal arm at all — is the corpus's first residue entry in
  // the `hash:#activity` family. Total 132 -> 133, residue 108 -> 109, families
  // 13 -> 14. CELLS (25) and distinctCovered (24) are DELIBERATELY UNMOVED: it
  // lands in the residue, not a cell.
  //
  // THE SECOND-ORDER REFUSAL, WHICH THIS BLOCK EXISTS TO WRITE DOWN. Adding the
  // SCENARIO_RESIDUE entry alone does NOT clear the sweep: `hash:#activity` was
  // a FOURTEENTH family over a RESIDUE_FAMILY_REASONS that held thirteen keys,
  // so the sweep went on exiting 2 with `UNEXPLAINED residue family
  // hash:#activity` until a written reason landed beside the entry — and that
  // reason is pinned at MORE THAN 60 CHARACTERS by "every residue family has a
  // written reason". A family-creating residue entry is therefore TWO edits in
  // breakpoint-sweep.mjs, never one, and the sweep names neither until the
  // other is done.
  //
  // AND IT MOVED A THIRD THING NO EARLIER BLOCK HAD TO. `hash:#activity` was one
  // of the two ZERO-residue families named by hand below; gaining an entry left
  // exactly ONE, so the arm's typed pair, this file's regex over the ownership
  // map's bullet, and that bullet's own wording all moved together. Six tests in
  // this file refused before these numbers were re-read — 66, 68, 71, 72, 73 and
  // 76 — alongside the bare sweep (exit 2, twice, for two different reasons) and
  // smoke.mjs (exit 1, `CENSUS: 1 committed scenario(s) have NO expectation`).
  // Every integer here was RE-DERIVED by RUNNING `node breakpoint-sweep.mjs` on
  // this branch and reading the `>> scenarios` line it PRINTED (`133 scenarios ·
  // 24 distinct covered by 25 cells · 109 residue over 14 families`), never by
  // adding one to the line above.
  //
  // cch-w34-bl-preview-scenario-for-a-failed-sites-read moved it by ONE:
  // `instance-sites-unreadable` — the first fixture in this corpus able to FAIL
  // the /v1/sites read — is the 134th scenario and the 110th residue entry
  // (family `hash:#instance`). The cell count does NOT move: it paints the
  // instance-detail layout the five hash:#instance cells already walk at all 18
  // widths, and what it carries that no width can score is driven by
  // overflow-guard.mjs's W34-sites-read-failed-bounded leg instead. The three
  // numerals below were RE-DERIVED, not incremented, by RUNNING the bare sweep
  // on this branch and reading what it PRINTED: `134 scenarios · 24 distinct
  // covered by 25 cells · 110 residue over 14 families (committed literal)`.
  // The sweep refused at exit 2 (`UNLISTED scenario "instance-sites-unreadable"
  // (family hash:#instance)`) and smoke.mjs at exit 1 (`CENSUS: 1 committed
  // scenario(s) have NO expectation`) until both were taught — the literal
  // doing its job, not friction.
  //
  // cch-w45-followup-self-row-chip-reads-the-roster-not-the-authority moved it
  // by ONE: `members-self-role-drift` — the acting owner whose OWN roster row
  // carries a role its resolved `team_authority` disagrees with, the first
  // fixture in this corpus in which those two values differ at all — is the
  // 135th scenario and the 111th residue entry (family `hash:#settings`). The
  // cell count does NOT move: it is the `members` cell's own roster with one
  // role string changed, so it paints the same .set-row the settings cells
  // already walk at all 18 widths, and the thing it carries that no width can
  // score — WHICH of the two values the role chip is painted from — is driven
  // by smoke.mjs's `members-self-role-drift` expectation instead. The three
  // numerals below were RE-DERIVED, not incremented, by RUNNING the bare sweep
  // on this branch and reading what it PRINTED: `137 scenarios · 24 distinct
  // covered by 25 cells · 113 residue over 14 families (committed literal)`.
  // The sweep refused at exit 2 (`UNLISTED scenario "members-self-role-drift"
  // (family hash:#settings)`) until the entry was written — the literal doing
  // its job, not friction. cch-w45-s5-fu moved it by two: the /v1/me-unreadable
  // fixtures on a suspended and on a behind box are the 136th and 137th
  // scenarios and the 112th and 113th residue entries (family hash:#instance),
  // and the sweep refused the same way until both entries were written.
  // cch-w20-bl moved it by one: `overview-attention-long-name` — the first
  // fixture in this corpus to give `.attention-name` a string its column cannot
  // seat, and so the first able to make that ellipsis ENGAGE — is the 138th
  // scenario and the 114th residue entry (family hash:#overview), and the sweep
  // refused the same way until the entry was written.
  // cch-w47-rv-bl moved it by one: `fleet-archives-member` — the first fixture
  // to render the archives panel as a plain MEMBER — is the 139th scenario and
  // the 115th residue entry (family hash:#fleet), and the sweep refused the
  // same way until the entry was written.
  // task-5ffdec2b609404bc moved it by two, and for a reason no earlier mover
  // had: the modal seam stopped being a NAME CONVENTION in shoot.sh and became
  // a scenarios.mjs `modal` field, so a scenario can finally ask for a dialog
  // other than the account modal. `tokens-revoke-confirm` (the confirm-sheet
  // shape, family hash:#settings) and `cmdk-palette` (the .modal-root:has(.cmdk)
  // arm, family hash:#fleet) are the 140th and 141st scenarios and the 116th and
  // 117th residue entries. Each is its HOST scenario's fixture deep-copied plus
  // one field, so what they add to THIS sweep's axis is nothing — the tables
  // beneath them are the ones the `tokens`/`fleet` cells already walk at all 18
  // widths — and the sweep refused at exit 2 (`UNLISTED scenario
  // "tokens-revoke-confirm"`) until both entries were written.
  // task-499cab525e65018b moved it by two more, for the reason the seam above
  // exists: `instance-pin-version` and `instance-update-conflict` (both family
  // hash:#instance) are the first scenarios to reach `openPinModal` and
  // `openUpdateConflictModal` — the two openModal call sites PR #19581's
  // enumeration filed as having NO scenario at all. They are the 142nd and
  // 143rd scenarios and the 118th and 119th residue entries; the sweep refused
  // at exit 2 (`UNLISTED scenario "instance-pin-version" (family
  // hash:#instance)`) until both entries were written.
  // pdf-bl-fleet-group-route moves it by ONE, and unlike the last several it
  // moves the CELL axis: `fleet-group-view` is the 144th scenario and the FIRST
  // to reach the PDF-D11 group tab (`#instance/<main>/group`), which the parent
  // slice shipped with no route at all. It gets a CELL, not a residue entry,
  // because `.group-table` is a five-column grid collapsing to two at 640 —
  // geometry none of the 23 hash:#instance residue entries shares, and its
  // sentinel exists only after the browser-direct roster read lands, so the
  // cell also walks the route's async paint. Total 143 -> 144, cells 25 -> 26,
  // distinctCovered 24 -> 25. Residue (119) and families (14) are DELIBERATELY
  // UNMOVED: a cell is not residue, and a cell creates no family. Every integer
  // was RE-DERIVED by RUNNING `node breakpoint-sweep.mjs` and reading the
  // `>> scenarios` line it PRINTED, never by adding one.
  // task-679663d0bee42b15 moves it by TWO, both residue (family path:/new):
  // `new-launch-limit-reached` and `new-launch-forbidden`, the Launch press's
  // two 403 refusals. Total 144 -> 146, residue 119 -> 121; cells (26),
  // distinctCovered (25) and families (14) are DELIBERATELY UNMOVED — path:/new
  // already had eight members. RE-DERIVED by RUNNING `node breakpoint-sweep.mjs`
  // and reading what it PRINTED (`146 scenarios · 25 distinct covered by 26
  // cells · 121 residue over 14 families`), never by adding two.
  // task-197a30115b0d8a7d (2026-09-24) moves it by TEN, and it moves
  // the residue DOWN without deleting a scenario: the five
  // media gaps task-1ac954ba0db927cb measured became ten cells (provisioning,
  // fleet-support-provisioning, offload-working, site-deploy-rail-live,
  // billing-portal-return, inst-usage, account-modal, account-modal-2fa-
  // badcode, theater-midflight, theater-ready), and the `promoted` refusal took
  // their entries out of the literal. Total (146) and families (14) are
  // DELIBERATELY UNMOVED; cells 26 -> 36, distinctCovered 25 -> 35, residue
  // 121 -> 111. RE-DERIVED by RUNNING `node breakpoint-sweep.mjs` and reading
  // what it PRINTED (`146 scenarios · 35 distinct covered by 36 cells · 111
  // residue over 14 families`), never by subtracting ten.
  assert.equal(r.total, 146);
  assert.equal(r.cells, 36);
  assert.equal(r.distinctCovered, 35, "mixed-fleet is used twice — 36 cells cover 35 DISTINCT scenarios");
  assert.equal(r.residue, 111, "111 is the RESIDUE, not the census");
  assert.equal(r.families, 14);
  assert.equal(r.ok, true);
  assert.equal(Object.keys(SCENARIO_RESIDUE).length, 111, "the COMMITTED literal, counted from the committed bytes");
});

test("familyOf reads the artifact: pathname, else the deepLink head, else no-deeplink", () => {
  assert.equal(familyOf({ pathname: "/activate", deepLink: "#overview" }), "path:/activate");
  assert.equal(familyOf({ deepLink: "#instance/abc/timeline" }), "hash:#instance");
  assert.equal(familyOf({ deepLink: "#/invitations/accept?token=x" }), "hash:#");
  assert.equal(familyOf({}), "no-deeplink");
  // and every committed entry still agrees with the artifact it describes
  // task-1ac954ba0db927cb: an entry is { family, verdict, why, … } now; the
  // family is read through residueFamily, the one reader of either shape.
  for (const [name, entry] of Object.entries(SCENARIO_RESIDUE)) {
    const family = residueFamily(entry);
    assert.equal(familyOf(SCENARIOS[name]), family, `residue entry ${name} records ${family}`);
  }
});

test("every residue family has a written reason, and no reason outlives its family", () => {
  const used = new Set(Object.values(SCENARIO_RESIDUE).map(residueFamily));
  assert.equal(used.size, 14);
  for (const f of used) assert.ok(RESIDUE_FAMILY_REASONS[f] && RESIDUE_FAMILY_REASONS[f].length > 60, `family ${f} needs a written reason`);
  assert.deepEqual(Object.keys(RESIDUE_FAMILY_REASONS).filter((f) => !used.has(f)), []);
});

// ── RESIDUE VERDICTS (task-1ac954ba0db927cb) ─────────────────────────────────
// Every SCENARIO_RESIDUE entry carries a CONTENT verdict (adjudicated /
// superseded / genuinely-uncovered) with its reason at its own line. No count
// is typed below: the population is Object.keys(SCENARIO_RESIDUE) read at run
// time, and every title that shows a number builds it from the report.

const RV = residueVerdictReport();

test(`every residue entry carries a content verdict: ${RV.verdicted} verdicts over a derived population of ${RV.population}`, () => {
  assert.equal(RV.population, Object.keys(SCENARIO_RESIDUE).length, "the population is the literal's own keys");
  assert.deepEqual(RV.unverdicted, [], "every entry is a verdict, not a bare family");
  assert.equal(RV.verdicted, RV.population, "the verdicted count EQUALS the derived population");
  assert.equal(RESIDUE_VERDICTS.reduce((a, v) => a + RV.counts[v], 0), RV.population, "the distribution sums to the population");
  assert.equal(RV.ok, true);
  // and the sweep's own report carries it, so the bare run refuses on it
  const r = scenarioReport({ scenarios: SCENARIOS });
  assert.deepEqual(r.verdicts, RV);
});

test("a residue entry added WITHOUT a verdict reds by name — in the verdict report and in scenarioReport", () => {
  // MUTATION: the pre-verdict shape, a bare family string, on a scenario that
  // exists (so no other refusal fires first).
  const probe = "probe-unverdicted";
  const scenarios = { ...SCENARIOS, [probe]: { ...SCENARIOS.empty } };
  const residue = { ...SCENARIO_RESIDUE, [probe]: "hash:#overview" };
  const v = residueVerdictReport({ residue });
  assert.equal(v.ok, false);
  assert.equal(v.population, Object.keys(residue).length);
  assert.equal(v.verdicted, v.population - 1);
  assert.deepEqual(v.unverdicted.map((u) => u.name), [probe]);
  const r = scenarioReport({ scenarios, residue });
  assert.deepEqual(r.unlisted, [], "the entry is LISTED — only the verdict refusal may fire");
  assert.deepEqual(r.drift, [], "the bare string's family is still read correctly while it is refused");
  assert.equal(r.ok, false, "an unverdicted entry must red the sweep's scenario report");
  assert.deepEqual(r.verdicts.unverdicted.map((u) => u.name), [probe]);
});

test("a verdict is a judgment with a reason: each missing part is refused, by name, with what is missing", () => {
  const base = { family: "hash:#overview" };
  const cases = [
    [{ ...base, why: "x".repeat(60) }, /not one of/],
    [{ ...base, verdict: "adjudicated" }, /no written `why`/],
    [{ ...base, verdict: "adjudicated", why: "short" }, /no written `why`/],
    [{ ...base, verdict: "superseded", why: "x".repeat(60) }, /`by` names nothing/],
    [{ ...base, verdict: "superseded", by: "no-such-cell", why: "x".repeat(60) }, /neither a cell nor a genuinely-uncovered/],
    [{ ...base, verdict: "genuinely-uncovered", why: "x".repeat(60) }, /`cover` does not name/],
  ];
  for (const [entry, re] of cases) {
    const got = residueVerdictProblem("probe", entry, { residue: SCENARIO_RESIDUE });
    assert.match(String(got), re, `${JSON.stringify(entry)} should be refused with ${re}`);
  }
  // `by` may not chain through a SUPERSEDED entry — only a cell, or the
  // genuinely-uncovered entry whose gap it shares, so each gap is counted once.
  const chained = Object.keys(SCENARIO_RESIDUE).find((n) => SCENARIO_RESIDUE[n].verdict === "superseded");
  assert.ok(chained, "no superseded entry to chain through — this arm went vacuous");
  assert.match(String(residueVerdictProblem("probe", { ...base, verdict: "superseded", by: chained, why: "x".repeat(60) }, { residue: SCENARIO_RESIDUE })),
    /neither a cell nor a genuinely-uncovered/);
  assert.match(String(residueVerdictProblem("probe", { ...base, verdict: "superseded", by: "probe", why: "x".repeat(60) }, { residue: { probe: {} } })),
    /superseded by itself/);
});

test("every superseded entry resolves its `by`, and every genuinely-uncovered entry names its cover", () => {
  const cellNames = new Set(CELLS.map((c) => c.name));
  const sup = Object.entries(SCENARIO_RESIDUE).filter(([, e]) => e.verdict === "superseded");
  const unc = Object.entries(SCENARIO_RESIDUE).filter(([, e]) => e.verdict === "genuinely-uncovered");
  // RE-READ, NOT KEPT GREEN (task-197a30115b0d8a7d): this line demanded BOTH
  // classes non-empty, and genuinely-uncovered went to ZERO by design — each of
  // its eleven entries either became a cell or (`failed`) is superseded by one.
  // An empty uncovered class is the goal state, not a lost class, so it is no
  // longer required; the `cover` loop below is vacuous today and says so here.
  // What still guards the degenerate case is the uniform-verdict refusal, which
  // reds a literal that says one word for every entry.
  assert.ok(sup.length > 0, "the superseded class went empty — re-read, do not keep this green");
  for (const [name, e] of sup) {
    assert.ok(cellNames.has(e.by) || (SCENARIO_RESIDUE[e.by] && SCENARIO_RESIDUE[e.by].verdict === "genuinely-uncovered"),
      `${name} is superseded by "${e.by}", which is neither a cell nor a genuinely-uncovered entry`);
  }
  for (const [name, e] of unc) assert.ok(typeof e.cover === "string" && e.cover.length >= 10, `${name} names no cover`);
  assert.deepEqual(RV.uncovered, unc.map(([n]) => n), "the report's uncovered list is the literal's, in literal order");
});

test("one verdict stamped on every entry is refused as a label, not a judgment", () => {
  const stamped = Object.fromEntries(Object.entries(SCENARIO_RESIDUE).map(([n, e]) =>
    [n, { family: e.family, verdict: "adjudicated", why: e.why }]));
  const v = residueVerdictReport({ residue: stamped });
  assert.deepEqual(v.unverdicted, [], "each stamped entry is individually well-formed");
  assert.equal(v.uniform, true);
  assert.equal(v.ok, false);
  // and the committed literal is NOT uniform
  assert.equal(RV.uniform, false);
  assert.ok(RESIDUE_VERDICTS.filter((k) => RV.counts[k] > 0).length > 1);
});

// ── the residue's TYPED numerals: 21 of them, none of which could lose ───────
//
// WHAT THESE THREE ARMS OWN (charter D527). The census five were asserted above
// as a DERIVED report (and their two typed copies in breakpoint-sweep.mjs's
// prose only from cch-w48-bl onward — D527 wrote that they were owned while
// they were not, which is how they came to read 120/25/24/96/13 against a
// measured 125/25/24/101/13 under four green harnesses); what was NOT asserted
// by D527 is every OTHER typed
// number the residue carries — the 13 `// <family> — N` group headers inside
// the SCENARIO_RESIDUE literal, the 8 `These N` clauses inside
// RESIDUE_FAMILY_REASONS, and the two ZERO-residue family names in
// breakpoint-sweep.mjs's own header prose. TWO OF THEM WERE FALSE ON MAIN when
// these arms were written, and both were found BY these arms, not by reading:
// `// hash:#billing — 3` sat over FOUR entries (the sibling reason 142 lines
// above already said "These 4"), and the `hash:#overview` reason said "These 9"
// over TEN. The sweep RUNNER exits 0 under both — it derives its own report
// from the object, never from the comments above it, so it structurally cannot
// own this. Console gate runs THIS file, which is why the arms live here.
//
// WHY PARSE THE COMMITTED BYTES AT ALL. A comment is invisible to the module
// system: importing SCENARIO_RESIDUE gives the 83 pairs and nothing about the
// headers. The only way a header can be made to lose is to read the file as
// text — which is why the range clamp below is load-bearing rather than
// decorative.

const SWEEP_SRC = fs.readFileSync(path.join(HERE, "breakpoint-sweep.mjs"), "utf8");

// The bytes of the SCENARIO_RESIDUE literal, with each family header carried
// alongside its 1-based line number in breakpoint-sweep.mjs so a failure names
// the line to open.
function residueGroupHeaders(src = SWEEP_SRC) {
  const start = src.indexOf("export const SCENARIO_RESIDUE");
  assert.ok(start >= 0, "breakpoint-sweep.mjs no longer exports SCENARIO_RESIDUE as a literal — this parser has no range to read");
  const end = src.indexOf("\n};", start);
  assert.ok(end > start, "the SCENARIO_RESIDUE literal has no bare `};` terminator — the parse range is unbounded");
  const body = src.slice(start, end);
  const lineBase = src.slice(0, start).split("\n").length;
  const headers = [];
  for (const line of body.split("\n").entries()) {
    const [i, text] = line;
    const m = /^\s*\/\/\s+(\S+)\s+—\s+(\d+)\s*$/.exec(text);
    if (m) headers.push({ family: m[1], typed: Number(m[2]), line: lineBase + i });
  }
  return headers;
}

function derivedFamilyCounts(residue = SCENARIO_RESIDUE) {
  const counts = new Map();
  for (const family of Object.values(residue).map(residueFamily)) counts.set(family, (counts.get(family) || 0) + 1);
  return counts;
}

test("every `// <family> — N` header inside SCENARIO_RESIDUE is recounted from the literal itself", () => {
  const headers = residueGroupHeaders();
  const derived = derivedFamilyCounts();
  // THE REFORMAT TRIPWIRE, AND IT IS NOT DECORATION. The parser reads the bytes
  // between `export const SCENARIO_RESIDUE` and the FIRST bare `};`. A prettier
  // pass that collapses the object, or a nested literal that introduces an
  // earlier `};`, silently SHRINKS that range — every surviving header still
  // agrees, the loop still runs, and the arm goes vacuous-green over a fraction
  // of the file. Pinning the header COUNT against the derived family count is
  // what makes a shrunk range fatal instead of quiet. IF THIS REDS, the fix is
  // never to delete it: either a family lost its header, or the range moved.
  assert.equal(headers.length, derived.size,
    `parsed ${headers.length} group headers but the literal holds ${derived.size} families — ` +
    "either a family has no `// <family> — N` header, or the parse range shrank " +
    "(a reformat, or a nested `};` inside the literal) and this arm is reading a fraction of the file");
  for (const h of headers) {
    assert.ok(derived.has(h.family),
      `breakpoint-sweep.mjs:${h.line} heads a group for family ${h.family}, which no residue entry uses`);
    assert.equal(h.typed, derived.get(h.family),
      `breakpoint-sweep.mjs:${h.line} types \`// ${h.family} — ${h.typed}\` over ${derived.get(h.family)} entries`);
  }
  const summed = headers.reduce((a, h) => a + h.typed, 0);
  assert.equal(summed, Object.keys(SCENARIO_RESIDUE).length,
    `the ${headers.length} typed group headers sum to ${summed} against a literal of ${Object.keys(SCENARIO_RESIDUE).length} entries`);
  // and every family the literal uses is headed exactly once
  assert.deepEqual([...new Set(headers.map((h) => h.family))].sort(), [...derived.keys()].sort());
});

test("every `These N` clause in RESIDUE_FAMILY_REASONS is recounted from the literal", () => {
  const derived = derivedFamilyCounts();
  // HONEST COVERAGE, STATED RATHER THAN IMPLIED: this arm checks only the
  // reasons that actually SPELL a count. Six families phrase their reason
  // without one ("Routes whose head is a bare `#`…", the modal family,
  // /activate, /new, #signup, and cch-w36-bl's #activity — a one-entry family
  // whose reason names the fixture instead of counting it) and are SKIPPED here
  // — untouched by this arm, not
  // proven by it. Their membership is still pinned, but by the header arm
  // above, which covers all 14. A reason that GAINS a `These N` joins this arm
  // automatically; one that loses it silently leaves — which is the honest cost
  // of guarding prose, and the reason the header arm is the one that counts
  // families.
  const checked = [];
  const skipped = [];
  for (const [family, reason] of Object.entries(RESIDUE_FAMILY_REASONS)) {
    const m = /These (\d+)/.exec(reason);
    if (!m) { skipped.push(family); continue; }
    checked.push(family);
    assert.equal(Number(m[1]), derived.get(family),
      `RESIDUE_FAMILY_REASONS["${family}"] says "These ${m[1]}" over ${derived.get(family)} entries`);
  }
  assert.equal(checked.length + skipped.length, Object.keys(RESIDUE_FAMILY_REASONS).length);
  assert.ok(checked.length > 0, "no reason spells a count any more — this arm has gone vacuous and should be retired, not kept green");
});

test("the ONE ZERO-residue family is named, and 15 families over all scenarios is not 14", () => {
  // breakpoint-sweep.mjs's header prose is the ONE place a reader learns that
  // `familyOf` over all scenarios gives 15 while the residue spans 14. It was
  // asserted by nothing. These three lines are that assertion.
  // cch-w36-bl: this arm USED to name two — `hash:#activity` and `hash:#sites`.
  // `activity-denied` gave the first of them its first residue entry, and the
  // typed pair below refused, by name, before it was re-read. That refusal is
  // the arm working: a family leaving this list is exactly the event it exists
  // to catch.
  const allFamilies = new Set(Object.values(SCENARIOS).map((s) => familyOf(s)));
  const residueFamilies = derivedFamilyCounts();
  assert.equal(allFamilies.size, 15, "familyOf over every committed scenario");
  const zeroResidue = [...allFamilies].filter((f) => !residueFamilies.has(f)).sort();
  assert.deepEqual(zeroResidue, ["hash:#sites"],
    "the families every one of whose scenarios is rendered by a cell");
  // the relation, derived rather than typed: 15 - 14 IS the one above
  assert.equal(allFamilies.size - residueFamilies.size, zeroResidue.length);
});

// ── the OWNERSHIP-MAP arms: the block that CLAIMS ownership was itself unowned ─
//
// (cch-w48-bl-the-scenario-census-five-numerals-cannot-lose.) The block headed
// "WHICH ARM OWNS WHICH NUMERAL" in breakpoint-sweep.mjs wrote "Every numeral in
// this block is now named by the arm that reds when it drifts" — and the census
// five printed one bullet under that sentence were named by NOTHING. They proved
// it on main, not in theory: both typed copies (that bullet and "THE CENSUS THIS
// RECONCILES AGAINST:" above it) read 120 / 25 / 24 / 96 / 13 while
// `scenarioReport` derived 125 / 25 / 24 / 101 / 13, and the bare sweep exited 0
// while PRINTING 125/101 on its own `>> scenarios` line, and this suite reported
// 76 pass / 0 fail, over the gap. The census test above asserts the DERIVED
// report; the header-census arm below owns ONE line of prose; neither reads
// these two sites.
//
// FOUR ARMS, AND THE LAST IS THE POINT. Three recount values (the census five at
// both sites; the map's own family numerals; its `exits N` against `refuse`).
// The fourth walks EVERY integer in the block and reds on any one no owning
// regex consumed — so the next number typed into this block is unowned until an
// arm claims it, rather than silently inheriting the block's claim of total
// coverage. Numerals
// that MUST NOT track today's census (the 104/79 double-claim, the 99/74
// precedent) sit below an explicit HISTORICAL rule and are COUNTED rather than
// recounted: the block states how many it is not guarding, and that count is
// derived by the same walk.

const SWEEP_PROSE = SWEEP_SRC.replace(/^[ \t]*\/\/ ?/gm, "");

// Both committed copies of the census five, each with the axis each numeral
// spells, so a failure names the numeral AND the site rather than a line number
// that drifts on every reflow.
const CENSUS_PROSE_SITES = [
  {
    site: '"THE CENSUS THIS RECONCILES AGAINST:"',
    re: /THE CENSUS THIS RECONCILES AGAINST:\s+(\d+)\s+scenarios\s+·\s+(\d+)\s+cells\s+over\s+(\d+)\s+DISTINCT\s+scenarios[^·]*·\s+residue exactly\s+(\d+)\s+·\s+(\d+)\s+families/g,
    axes: ["total", "cells", "distinctCovered", "residue", "families"],
  },
  {
    site: 'the ownership map\'s "N / N / N / N / N" bullet',
    re: /\*\s+(\d+)\s+\/\s+(\d+)\s+\/\s+(\d+)\s+\/\s+(\d+)\s+\/\s+(\d+)\s+—\s+"the census five/g,
    axes: ["total", "cells", "distinctCovered", "residue", "families"],
  },
];

test("the census five in breakpoint-sweep.mjs's prose are recounted from the derived report", () => {
  const r = scenarioReport({ scenarios: SCENARIOS });
  for (const { site, re, axes } of CENSUS_PROSE_SITES) {
    const matches = [...SWEEP_PROSE.matchAll(re)];
    // MATCH-COUNT FLOOR, same law as the header-census and chronicle arms: a
    // wording drift that slid out from under this regex would leave the arm
    // vacuous-green over the exact rot it exists to catch. Re-point the regex at
    // the wording on disk; never lower the floor, never delete the site.
    assert.equal(matches.length, 1,
      `match-count floor: ${site} in breakpoint-sweep.mjs matched ${matches.length} times, expected exactly 1 — ` +
      "the census-five wording drifted out from under this regex (or a second copy appeared); re-point it at the bytes on disk");
    axes.forEach((axis, i) => {
      assert.equal(Number(matches[0][i + 1]), r[axis],
        `breakpoint-sweep.mjs, ${site}: types ${axis}=${matches[0][i + 1]}; scenarioReport derives ${r[axis]}`);
    });
  }
});

// The ownership-map block as bytes: from its own heading to the literal it sits
// above, comment markers stripped so a numeral split across a hard wrap still
// reads as prose.
function ownershipMapBlock(src = SWEEP_SRC) {
  const start = src.indexOf("// WHICH ARM OWNS WHICH NUMERAL");
  assert.ok(start >= 0,
    "breakpoint-sweep.mjs no longer carries a `// WHICH ARM OWNS WHICH NUMERAL` heading — this parser has no range to read");
  const end = src.indexOf("export const SCENARIO_RESIDUE", start);
  assert.ok(end > start,
    "the ownership-map block is no longer terminated by `export const SCENARIO_RESIDUE` — the parse range is unbounded");
  return src.slice(start, end).replace(/^[ \t]*\/\/ ?/gm, "");
}

// A standalone integer: `cch-w47-s4`, `D527` and `#8849` are identifiers, not
// numerals, and `104/79` is TWO.
const BLOCK_NUMERAL = /(?<![\w#.-])\d+(?![\w-])/g;

// Every regex that OWNS a live numeral inside the block, and the arm that reds
// when it drifts. The coverage walk below consumes these ranges; anything left
// over above the HISTORICAL rule is, by definition, unowned.
const OWNED_BLOCK_SITES = [
  { what: "the census five bullet", owner: "the census five in breakpoint-sweep.mjs's prose are recounted from the derived report", re: /\*\s+\d+\s+\/\s+\d+\s+\/\s+\d+\s+\/\s+\d+\s+\/\s+\d+\s+—\s+"the census five/g },
  { what: "the ZERO-residue bullet's family total", owner: "the ownership map's own family numerals are recounted from the literal", re: /\*\s+(\d+), and the ONE ZERO-residue name/g },
  { what: 'the quoted "N families over all scenarios is not N"', owner: "the ownership map's own family numerals are recounted from the literal", re: /(\d+)\s+families over all\s+scenarios is not\s+(\d+)/g },
  { what: "the header arm's family span", owner: "the ownership map's own family numerals are recounted from the literal", re: /which spans all\s+(\d+)/g },
  { what: "the `exits N` refusal claim", owner: "the ownership map's `exits N` claim is read from the sweep's refusal helper", re: /exits\s+(\d+)\s+—/g },
  { what: "the count of HISTORICAL numerals", owner: "every numeral in the ownership-map block is owned by a named arm, or sits below the HISTORICAL rule", re: /(\d+)\s+numerals sit below the rule/g },
];

const HISTORICAL_RULE = "HISTORICAL — FROZEN QUOTES OF PAST STATES";

test("the ownership map's own family numerals are recounted from the literal", () => {
  const block = ownershipMapBlock();
  const allFamilies = new Set(Object.values(SCENARIOS).map((s) => familyOf(s)));
  const residueFamilies = derivedFamilyCounts();
  const lead = [...block.matchAll(/\*\s+(\d+), and the ONE ZERO-residue name/g)];
  assert.equal(lead.length, 1,
    "match-count floor: the ownership map's ZERO-residue bullet lead matched " +
    `${lead.length} times, expected exactly 1 — re-point this regex at the wording on disk`);
  assert.equal(Number(lead[0][1]), allFamilies.size,
    `the ownership map's ZERO-residue bullet leads with ${lead[0][1]} families over all scenarios; familyOf derives ${allFamilies.size}`);
  const quoted = [...block.matchAll(/(\d+)\s+families over all\s+scenarios is not\s+(\d+)/g)];
  assert.equal(quoted.length, 1,
    `match-count floor: the quoted "N families over all scenarios is not N" matched ${quoted.length} times, expected exactly 1`);
  assert.equal(Number(quoted[0][1]), allFamilies.size,
    `the ownership map quotes ${quoted[0][1]} families over all scenarios; familyOf derives ${allFamilies.size}`);
  assert.equal(Number(quoted[0][2]), residueFamilies.size,
    `the ownership map quotes "is not ${quoted[0][2]}" for the residue families; the literal holds ${residueFamilies.size}`);
  const span = [...block.matchAll(/which spans all\s+(\d+)/g)];
  assert.equal(span.length, 1,
    `match-count floor: the header arm's "spans all N" matched ${span.length} times, expected exactly 1`);
  assert.equal(Number(span[0][1]), residueFamilies.size,
    `the ownership map says the header arm spans all ${span[0][1]} families; the literal holds ${residueFamilies.size}`);
  // and the names, which are the reason that bullet exists at all
  for (const family of [...allFamilies].filter((f) => !residueFamilies.has(f))) {
    assert.ok(block.includes(`\`${family}\``),
      `${family} has ZERO residue entries but the ownership map does not name it`);
  }

  // ── the ZERO-residue bullet's NAMES, in the direction nobody guarded ───────
  //
  // cch-w36-bl. The loop directly above walks the DERIVED zero-residue families
  // and asserts the bullet names each one. That is ONE direction, and it is the
  // direction that cannot rot: a family with zero residue entries is not going
  // anywhere. The other direction was open — a family the bullet NAMES as
  // zero-residue, which has since GAINED its first residue entry, was invisible
  // to every arm in this file. The bullet went on asserting, in prose, a
  // property the literal no longer had, and the sweep exits 0 over it:
  // `scenarioReport` derives its report from the object and structurally cannot
  // read the comment above it. The forward loop cannot catch it either — it
  // simply stops asking about a family that left its set.
  //
  // That is not hypothetical. It is exactly what `activity-denied` does: the
  // FIRST residue entry in the `hash:#activity` family, a family this bullet had
  // named as zero-residue since the bullet was written. MEASURED, not argued:
  // with the entry committed and the bullet left naming both families, the
  // assertions below are the ONLY ones in this file that red — the other 81 arms
  // stay green, including every census pin, because none of them reads the
  // bullet's names. The rule generalises past this wave: it is the same refusal
  // for every family-creating residue entry after this one.
  //
  // THE PARSE IS SCOPED TO THE BULLET'S LEAD — the segment between the words
  // `ZERO-residue name(s)` and the first em dash — because the prose AFTER that
  // dash legitimately discusses families that are no longer zero-residue (this
  // wave's own clause names `hash:#activity` as the family that just left). A
  // parser that swept the whole bullet would red on its own explanation.
  // THE MATCH-COUNT FLOOR IS LOAD-BEARING, same law as every other arm here: a
  // wording drift that slid out from under this regex would leave these
  // assertions vacuous-green over a bullet nothing reads. If the floor reds,
  // re-point the regex at the wording on disk — never lower the floor, and never
  // delete the arm.
  //
  // IT LIVES INSIDE THIS TEST RATHER THAN BESIDE IT ON PURPOSE: this file's test
  // count is pinned EXACTLY (two-sided) at 89 in .github/workflows/
  // console-harness.yml, and the assertions belong to the bullet this test
  // already owns. A separate `test()` would have been a clearer failure NAME at
  // the cost of a workflow bump in a file this change has no business touching.
  const leads = [...block.matchAll(/ZERO-residue names?\s+([\s\S]*?)\s+—/g)];
  assert.equal(leads.length, 1,
    `match-count floor: the ZERO-residue bullet's lead segment matched ${leads.length} times, expected exactly 1 — ` +
    "re-point this regex at the wording on disk, never lower the floor");
  const named = [...leads[0][1].matchAll(/`([^`]+)`/g)].map((m) => m[1]);
  assert.ok(named.length > 0,
    "the ZERO-residue bullet's lead names no family at all — this arm has gone vacuous and should be re-pointed, not kept green");

  // THE DIRECTION THIS ARM EXISTS FOR: nothing the bullet names may carry residue.
  for (const family of named) {
    assert.ok(!residueFamilies.has(family),
      `the ownership map's ZERO-residue bullet names ${family} as having no residue entries, but SCENARIO_RESIDUE now carries ` +
      `${residueFamilies.get(family)} of them — the bullet is asserting a property the literal lost. Re-read the bullet ` +
      "(and the singular/plural wording, and the arm title that quotes it) from the literal.");
  }

  // …and the set is EXACT in both directions, so neither a name that outlived
  // its property nor one that was never added can hide behind the other.
  assert.deepEqual(
    [...named].sort(),
    [...allFamilies].filter((f) => !residueFamilies.has(f)).sort(),
    "the families the ZERO-residue bullet names are not the families that HAVE zero residue entries");

  // every name it does carry is a real family, never a typo that would make the
  // deepEqual above red for the wrong reason
  for (const family of named) {
    assert.ok(allFamilies.has(family),
      `the ZERO-residue bullet names ${family}, which familyOf derives for no committed scenario`);
  }
});

test("the ownership map's `exits N` claim is read from the sweep's refusal helper", () => {
  const block = ownershipMapBlock();
  const helper = [...SWEEP_SRC.matchAll(/const refuse = \([^)]*\) => \{[\s\S]*?process\.exit\((\d+)\)/g)];
  assert.equal(helper.length, 1,
    `match-count floor: breakpoint-sweep.mjs's \`refuse\` helper matched ${helper.length} times, expected exactly 1 — ` +
    "the refusal helper was renamed or reshaped; re-point this regex, never delete the arm");
  const claim = [...block.matchAll(/exits\s+(\d+)\s+—/g)];
  assert.equal(claim.length, 1,
    `match-count floor: the ownership map's \`exits N\` claim matched ${claim.length} times, expected exactly 1`);
  assert.equal(Number(claim[0][1]), Number(helper[0][1]),
    `the ownership map says a stale residue entry exits ${claim[0][1]}; \`refuse\` calls process.exit(${helper[0][1]})`);
});

test("every numeral in the ownership-map block is owned by a named arm, or sits below the HISTORICAL rule", () => {
  const block = ownershipMapBlock();
  const rule = block.indexOf(HISTORICAL_RULE);
  assert.ok(rule > 0,
    `the ownership-map block no longer carries its "${HISTORICAL_RULE}" rule — without it this arm cannot tell a live numeral from a frozen quote`);
  assert.equal(block.split(HISTORICAL_RULE).length - 1, 1,
    "the HISTORICAL rule appears more than once in the ownership-map block — the live/frozen split is ambiguous");

  // consume every range an owning regex claims, and refuse a regex that claims none
  const covered = [];
  for (const { what, owner, re } of OWNED_BLOCK_SITES) {
    const hits = [...block.matchAll(re)];
    assert.equal(hits.length, 1,
      `match-count floor: ${what} matched ${hits.length} times inside the ownership-map block, expected exactly 1 — ` +
      `the wording drifted out from under "${owner}", which would leave that arm vacuous-green; re-point the regex at the bytes on disk`);
    assert.ok(hits[0].index < rule,
      `${what} was found BELOW the HISTORICAL rule — an owned numeral cannot sit in the frozen section`);
    covered.push([hits[0].index, hits[0].index + hits[0][0].length, what, owner]);
  }

  const live = [];
  const frozen = [];
  for (const m of block.matchAll(BLOCK_NUMERAL)) {
    (m.index < rule ? live : frozen).push(m);
  }
  assert.ok(live.length > 0,
    "no live numerals parsed out of the ownership-map block at all — this arm has gone vacuous and should be re-pointed, not kept green");

  for (const m of live) {
    const owner = covered.find(([from, to]) => m.index >= from && m.index < to);
    const context = block.slice(Math.max(0, m.index - 70), m.index + 70).replace(/\s+/g, " ");
    assert.ok(owner,
      `the ownership-map block types the numeral ${m[0]} at block offset ${m.index}, and NO arm owns it: …${context}… ` +
      "— either give it an owning arm (add its regex to OWNED_BLOCK_SITES) or move it below the HISTORICAL rule, where it is counted rather than recounted. " +
      "A numeral inside the sentence that claims total coverage is exactly the rot this arm exists to end.");
  }

  const declared = [...block.matchAll(/(\d+)\s+numerals sit below the rule/g)];
  assert.equal(declared.length, 1,
    `match-count floor: the ownership map's HISTORICAL count matched ${declared.length} times, expected exactly 1`);
  assert.equal(Number(declared[0][1]), frozen.length,
    `the ownership map states that ${declared[0][1]} numerals sit below the HISTORICAL rule; ${frozen.length} do ` +
    `(${frozen.map((m) => m[0]).join(", ")}) — the block is overstating or understating its own uncovered set`);
});

// ── the HEADER-CENSUS arm: the sweep's own summary line can actually lose ────
// (cchi-w22-bl-breakpoint-sweep-prose-says-75.) The `SCENARIO  N scenarios,
// N rendered, N in a COMMITTED residue literal` line at the top of
// breakpoint-sweep.mjs carried 100/75 for a wave after the census moved to
// 101/76 — three typed numbers, four lines above a paragraph written to make
// exactly this staleness fatal, and no arm read them. The census test above
// asserts the DERIVED report against typed constants in THIS file; nothing
// asserted the sweep's own header. This arm reads that line from the committed
// bytes and recounts every numeral from scenarioReport. THE MATCH-COUNT FLOOR
// IS LOAD-BEARING (same law as the chronicle arm below): a wording drift that
// slid out from under the regex would leave this arm vacuous-green — if the
// floor reds, re-point the regex at the new wording, never delete the arm.
test("the sweep's SCENARIO header line is recounted from the derived report", () => {
  const r = scenarioReport({ scenarios: SCENARIOS });
  const matches = [...SWEEP_SRC.matchAll(/SCENARIO\s+(\d+) scenarios, (\d+) rendered, (\d+) in a COMMITTED residue literal/g)];
  assert.equal(matches.length, 1,
    "match-count floor: the SCENARIO header wording slid out from under this regex " +
    "(or a second copy appeared) — re-point the regex at the wording on disk, never lower the floor");
  const [, total, rendered, residue] = matches[0];
  assert.equal(Number(total), r.total,
    `the header says ${total} scenarios; scenarioReport derives ${r.total}`);
  assert.equal(Number(rendered), r.distinctCovered,
    `the header says ${rendered} rendered; scenarioReport derives ${r.distinctCovered} distinct covered`);
  assert.equal(Number(residue), r.residue,
    `the header says ${residue} in the residue literal; scenarioReport derives ${r.residue}`);
});

// ── the CHRONICLE arm: the census history's ordinals can actually lose ───────
// For fifteen days the chronicle above the census test — and its twin in
// breakpoint-sweep.mjs — carried TWO blocks claiming the SAME landing slot
// (104/79: one true, one an ort-resolution artifact), and every harness stayed
// green: no assertion read the prose, and D527 had deleted the title's integer
// copy on purpose. A comment cannot be derived — but it CAN be read. This arm
// cannot recount history (no run can learn which fixture landed in which
// slot), so it asserts the three properties every true chronicle has and the
// rotted one lacked: per file, scenario ordinals strictly increase, residue
// ordinals strictly increase, and no ordinal exceeds the measured census.
// Strict increase is also the prose half of the 104->105 precedent: two green
// PRs each chronicling the same next slot now red the union instead of merging
// silently. THE MATCH-COUNT FLOOR IS LOAD-BEARING: a wording drift that slid
// out from under these regexes would otherwise leave the arm vacuous-green,
// which is the exact failure mode it exists to end. If the floor reds,
// re-point the regex at the new wording — never lower the floor below the
// blocks already on disk.
const TEST_SRC = fs.readFileSync(fileURLToPath(import.meta.url), "utf8");
function chronicleOrdinals(src) {
  // the chronicle is hard-wrapped comment prose; join continuation lines so an
  // ordinal split across a line break ("the 104th\n// scenario") still matches
  const flat = src.replace(/\n\s*\/\/ ?/g, " ");
  const out = { scenario: [], residue: [] };
  for (const m of flat.matchAll(/\b(?:is|was|are) the (\d+)(?:st|nd|rd|th)(?: and (\d+)(?:st|nd|rd|th))? scenarios?\b/g)) {
    out.scenario.push(Number(m[1]));
    if (m[2]) out.scenario.push(Number(m[2]));
  }
  for (const m of flat.matchAll(/\bthe (\d+)(?:st|nd|rd|th)(?: and (\d+)(?:st|nd|rd|th))? residue entr(?:y|ies)\b/g)) {
    out.residue.push(Number(m[1]));
    if (m[2]) out.residue.push(Number(m[2]));
  }
  return out;
}
test("the chronicle's ordinals strictly increase and stay inside the census — in this file and the bare sweep", () => {
  const r = scenarioReport({ scenarios: SCENARIOS });
  for (const [file, src] of [["breakpoint-sweep.test.mjs", TEST_SRC], ["breakpoint-sweep.mjs", SWEEP_SRC]]) {
    const ordinals = chronicleOrdinals(src);
    // THE RESIDUE CEILING IS THE SCENARIO TOTAL, NOT TODAY'S RESIDUE
    // (task-197a30115b0d8a7d). A residue ordinal is the slot an entry landed in
    // WHEN IT WAS WRITTEN; the residue SHRINKS when an entry gains a cell (ten
    // did here, 121 -> 111), so the live residue count stopped being a bound on
    // history — a true chronicle block naming residue slot 119 would read as a
    // lie. Every residue entry is a scenario, so the total still bounds it. This
    // is a WEAKER ceiling than the one it replaces, stated rather than hidden;
    // the strict-increase half of this arm is untouched.
    for (const [axis, ords, ceiling] of [["scenario", ordinals.scenario, r.total], ["residue", ordinals.residue, r.total]]) {
      assert.ok(ords.length >= 9,
        `${file}: only ${ords.length} ${axis} ordinals matched (floor 9) — the chronicle wording drifted out from under this arm; re-point the regex, never lower the floor`);
      for (let i = 1; i < ords.length; i += 1) {
        assert.ok(ords[i] > ords[i - 1],
          `${file}: ${axis} ordinal ${ords[i]} does not follow ${ords[i - 1]} — either two blocks claim the same landing slot (the 104/79 rot) or a block sits out of landing order`);
      }
      assert.ok(ords[ords.length - 1] <= ceiling,
        `${file}: the chronicle claims ${axis} ordinal ${ords[ords.length - 1]} but the measured census ceiling is ${ceiling}`);
    }
  }
});

test("A 101st SCENARIO IS REFUSED BY NAME — and a self-derived allowlist would not have", () => {
  const grown = { ...SCENARIOS, "probe-hundredth": { label: "probe", deepLink: "#fleet", data: {} } };
  const r = scenarioReport({ scenarios: grown });
  assert.equal(r.ok, false);
  assert.deepEqual(r.unlisted, ["probe-hundredth"]);
  // THE VACUITY, DEMONSTRATED RATHER THAN ASSERTED: an allowlist computed from
  // the current residue absorbs this mutation silently, because it grows with
  // the artifact. That is why the 74 entries are typed out.
  const selfDerived = Object.fromEntries(
    Object.keys(grown).filter((n) => !CELLS.some((c) => c.scen === n)).map((n) => [n, familyOf(grown[n])]));
  assert.equal(scenarioReport({ scenarios: grown, residue: selfDerived }).unlisted.length, 0,
    "a computed allowlist can never refuse anything — it looks itemised and is 100% vacuous");
});

test("STALENESS IS FATAL: an entry naming a deleted scenario refuses, never logs", () => {
  const shrunk = { ...SCENARIOS };
  delete shrunk["fleet-v4"];
  const r = scenarioReport({ scenarios: shrunk });
  assert.equal(r.ok, false);
  assert.deepEqual(r.stale, ["fleet-v4"]);
});

test("a residue scenario that GAINS a cell refuses — the entry's reason has expired", () => {
  const cells = [...CELLS, { name: "probe-v4", scen: "fleet-v4", hash: "#fleet", view: "view-fleet", sentinel: ".fleet-row" }];
  const r = scenarioReport({ scenarios: SCENARIOS, cells });
  assert.equal(r.ok, false);
  assert.deepEqual(r.promoted, ["fleet-v4"]);
});

test("a residue entry whose route MOVED refuses — its reason is about a different screen now", () => {
  const moved = { ...SCENARIOS, "fleet-v4": { ...SCENARIOS["fleet-v4"], deepLink: "#operator" } };
  const r = scenarioReport({ scenarios: moved });
  assert.equal(r.ok, false);
  assert.deepEqual(r.drift, [{ name: "fleet-v4", was: "hash:#fleet", now: "hash:#operator" }]);
});

test("a cell pointed at a scenario that no longer exists refuses", () => {
  const r = scenarioReport({
    scenarios: SCENARIOS,
    cells: [...CELLS, { name: "probe", scen: "not-a-scenario", hash: "#fleet", view: "view-fleet", sentinel: ".fleet-row" }],
  });
  assert.equal(r.ok, false);
  assert.deepEqual(r.phantomCells, ["not-a-scenario"]);
});

// ─────────────────────────────────────────────────────────────────────────────
//  THE ORDER PIN (cch-w15-bl-target-reuse-ascending-order-pin)
// ─────────────────────────────────────────────────────────────────────────────
//  Target reuse across the WIDTH axis makes the width ORDER part of the
//  measurement: a reused document carries the previous width's settled
//  geometry into the next probe. These pin the predicate and the sentence; the
//  browser half is proven by running the leg both ways and diffing the raw
//  Q1/Q2/Q3 records byte-for-byte.

test("the shipped width axis is strictly ascending, and boundaryWalk asserts it rather than leaving it to be inferred", () => {
  assert.equal(ascendingViolation(WIDTHS), null);
  assert.equal(ascendingViolation(boundaryWalk(BREAKPOINTS)), null);
});

test("a DESCENDING width list is a violation, named by position and pair", () => {
  // The exact mutation the row names: `--widths 900,619` under reuse.
  assert.deepEqual(ascendingViolation([900, 619]), { index: 1, prev: 900, next: 619 });
  // And the positive control it is a mutation OF — the same two widths, sorted.
  assert.equal(ascendingViolation([619, 900]), null);
});

test("EQUAL neighbours violate too — the same width twice measures the second against the first's settled state", () => {
  assert.deepEqual(ascendingViolation([619, 720, 720, 830]), { index: 2, prev: 720, next: 720 });
  assert.equal(ascendingViolation([619, 720, 721, 830]), null);
});

test("a single width, and an empty list, are vacuously ascending — reuse has nothing to inherit from", () => {
  assert.equal(ascendingViolation([901]), null);
  assert.equal(ascendingViolation([]), null);
  // The two lists console-harness.yml actually drives, pinned as ACCEPTED:
  // a pin that refused a committed CI invocation would red the harness.
  assert.equal(ascendingViolation([320, 390, 620]), null);
});

test("the dip in the MIDDLE is caught, not just a reversed pair at the end", () => {
  assert.deepEqual(ascendingViolation([619, 720, 700, 830, 900]), { index: 2, prev: 720, next: 700 });
});

test("the refusal PRINTS the list it read and names the escape hatch", () => {
  const widths = [900, 619];
  const msg = nonAscendingRefusal(widths, ascendingViolation(widths));
  assert.match(msg, /--widths 900,619/);            // the offending list, verbatim
  assert.match(msg, /position 1 goes 900 -> 619/);  // where it broke
  assert.match(msg, /--fresh-targets/);             // how to drive any order anyway
  // MUTATION: the sentence is built from the list, not typed. A different list
  // must produce a different sentence, or the assertions above are satisfied by
  // a constant string.
  const other = [830, 720];
  assert.match(nonAscendingRefusal(other, ascendingViolation(other)), /--widths 830,720/);
  assert.doesNotMatch(nonAscendingRefusal(other, ascendingViolation(other)), /900/);
});

// ── cch-w23-bl-real-hetzner-remediation-scenario ─────────────────────────
// THE CONNECT-REMEDIATION MIRROR LOCK.
//
// `connect_remediation/1` lives in cloud/lib/barkpark_cloud/failure_copy.ex and
// its sentences also appear as LITERALS in scenarios.mjs, because a module the
// browser loads cannot read the Elixir source at run time. Before this arm the
// two sides were an UNLOCKED MIRROR: two hand-typed copies of one truth with no
// shared fixture, each well covered by its own suite. Reword the server and
// every suite on both sides stays green while the preview corpus certifies a
// string the server stopped sending — which is exactly how a 168-character
// "hetzner" sentence that NO clause has ever produced lived in the corpus for a
// whole wave, and got driven by overflow-guard.mjs's W23 leg as the short cell.
//
// NOTHING BELOW IS A HAND-TYPED EXPECTATION. The clauses are extracted from
// failure_copy.ex; the corpus side is read out of the imported SCENARIOS
// literal; the assertion is set membership between the two. Re-word the Elixir
// and this arm probes the NEW wording.
//
// IT REFUSES RATHER THAN PASSING. An unreadable or clause-less failure_copy.ex
// throws by name instead of yielding an empty set that every corpus string
// would then trivially fail — and, more dangerously, an empty CORPUS side is
// caught by its own floor, because a rename of `providerConnect` would
// otherwise leave this lock quiet, and quiet reads exactly like agreement.
const FAILURE_COPY_EX = path.resolve(ROOT, "..", "..", "lib", "barkpark_cloud", "failure_copy.ex");

// A `def connect_remediation("<kind>") do` (or `(_kind)`) head whose whole body
// is one string literal on the next line. A clause whose body is anything else
// is simply not extracted — this reader claims only what it can read.
const CONNECT_CLAUSE_RE =
  /def\s+connect_remediation\(\s*(?:"([a-z0-9_]+)"|_kind)\s*\)\s+do\s*\n\s*"((?:[^"\\]|\\.)*)"\s*\n\s*end/g;

function connectRemediationClauses() {
  const src = fs.readFileSync(FAILURE_COPY_EX, "utf8");
  if (!src.trim()) {
    throw new Error("REFUSED: cloud/lib/barkpark_cloud/failure_copy.ex read empty — " +
      "the connect-remediation mirror cannot be derived, so this lock will not green");
  }
  const out = {};
  CONNECT_CLAUSE_RE.lastIndex = 0;
  let m;
  while ((m = CONNECT_CLAUSE_RE.exec(src))) {
    out[m[1] || "_kind"] = m[2].replace(/\\"/g, '"').replace(/\\\\/g, "\\");
  }
  if (Object.keys(out).length === 0) {
    throw new Error("REFUSED: no connect_remediation/1 clause matched in failure_copy.ex — " +
      "the clause shape changed and this reader went blind");
  }
  return out;
}

// Every `remediation` string any scenario can answer POST /v1/providers with,
// across BOTH fixture shapes: the flat { status, body } response and the
// per-kind map cch-w23-bl-real-hetzner-remediation-scenario added.
function corpusConnectRemediations(scenarios) {
  const rows = [];
  for (const [name, scen] of Object.entries(scenarios)) {
    const pc = scen && scen.data && scen.data.providerConnect;
    if (!pc || typeof pc !== "object") continue;
    const arms = "status" in pc ? { "": pc } : pc;
    for (const [key, res] of Object.entries(arms)) {
      const text = res && res.body && res.body.remediation;
      if (typeof text === "string") rows.push({ name, key, text });
    }
  }
  return rows;
}

test("cch-w23: every connect remediation in the corpus is a VERBATIM connect_remediation/1 clause, and the real hetzner one is among them", () => {
  const server = connectRemediationClauses();

  // POSITIVE CONTROL ON THE SERVER READ, and it fails DIFFERENTLY from the
  // comparison below: this is the extraction going blind, not the two sides
  // disagreeing. The two kinds the console can actually connect
  // (app.js's `available: true` providers) plus the fallback must all resolve.
  for (const kind of ["hetzner", "azure", "_kind"]) {
    assert.equal(typeof server[kind], "string",
      `failure_copy.ex has no literal connect_remediation(${JSON.stringify(kind)}) clause — ` +
      "the server side of this mirror is not speaking, and a lock that cannot read must RED");
    assert.ok(server[kind].length > 40,
      `the extracted ${kind} clause is ${server[kind].length} characters — the regex is matching something that is not the sentence`);
  }
  // The clauses must DISCRIMINATE, or set membership below is vacuous: a
  // failure_copy.ex that had collapsed to one sentence would make every corpus
  // string "match" whatever it was copied from.
  assert.equal(new Set(Object.values(server)).size, Object.keys(server).length,
    "two connect_remediation/1 clauses are byte-identical — per-kind copy has collapsed server-side");

  const rows = corpusConnectRemediations(SCENARIOS);

  // FLOOR ON THE CORPUS READ. A rename of `providerConnect`, or a fixture
  // restructure, would empty this list and leave the loop below iterating
  // nothing — green, and blind. Two is the honest floor: `providers-empty`'s
  // flat response and at least one arm of `providers-unverified`'s kind map.
  assert.ok(rows.length >= 2,
    `only ${rows.length} providerConnect remediation(s) found in the corpus — this lock has gone blind, ` +
    "re-point corpusConnectRemediations() at the fixture shape on disk rather than accepting the green");

  const known = new Set(Object.values(server));
  for (const row of rows) {
    assert.ok(known.has(row.text),
      `scenario "${row.name}" (providerConnect${row.key ? "." + row.key : ""}) answers a remediation string ` +
      "that NO connect_remediation/1 clause produces — the corpus is certifying copy the server has never " +
      `sent:\n  corpus: ${JSON.stringify(row.text)}`);
  }

  // A named kind must answer ITS OWN clause, not merely SOME clause: a map that
  // gave hetzner the azure sentence would pass set membership alone.
  for (const row of rows) {
    if (row.key && row.key !== "_default" && server[row.key] !== undefined) {
      assert.equal(row.text, server[row.key],
        `scenario "${row.name}" answers the WRONG clause for kind "${row.key}"`);
    }
  }

  // THE CRITERION ITSELF: the real hetzner clause is IN the corpus. Before this
  // row it was not — the corpus carried azure verbatim and a paraphrase for
  // hetzner — so this assertion is the one that fails on origin/main's fixture.
  assert.ok(rows.some((r) => r.text === server.hetzner),
    "no scenario answers connect_remediation(\"hetzner\") verbatim — the server's real Hetzner remediation " +
    "is not in the preview corpus, which is the whole subject of cch-w23-bl-real-hetzner-remediation-scenario");

  // NON-VACUITY: the membership rule must actually REJECT. One character off the
  // real clause — the shape a paraphrase has — must not be accepted.
  assert.equal(known.has(server.hetzner.slice(0, -1)), false,
    "the membership set accepts a truncated clause — this lock cannot lose");
  assert.equal(known.has("We couldn't verify this token. In the Hetzner Cloud console open Security → API tokens, " +
    "revoke the old token, then generate a fresh Read & Write token for this project."), false,
    "the membership set accepts the retracted 168-character paraphrase — this lock cannot lose");
});
