// design/ladder-refusal-conformance.test.mjs — THE CONFORMANCE TABLE for the
// type-ladder derivation's REFUSAL CONTRACT.
// Zero-dep (node:test + node:assert). Run: node design/ladder-refusal-conformance.test.mjs
//
// THE IMPLEMENTATIONS. design/ladder-refusal-fixture.json's `implementations` is
// the roster: emit.mjs typeLadderFrom (design/emit/vocab.mjs), validate.mjs
// chromeLadderAscending and web/__tests__/type-ladder-emitted.test.ts ladderFrom.
// The census arm at the bottom finds every copy by its SHAPE (the tie-refusal
// line), not by name: a name-keyed grep for `*Ladder*` functions also hits
// derive.mjs neutralLadder/chromeLadder, which are OKLCH colour ladders.
//
// WHY A CONFORMANCE TABLE AND NOT A SHARED MODULE. Two grounds:
// (1) validate.mjs is dependency-free by contract, and emit.mjs calls
//     typeLadderFrom at module scope, so importing it would make a malformed
//     type.chrome throw inside the import and the validator would die with a
//     stack trace instead of printing its numbered problem report.
// (2) The three agree only on WHICH inputs must be refused. emit.mjs sorts
//     descending and throws; validate.mjs sorts ascending and returns { err }
//     (a throw would hide the rest of its report); the web copy is TypeScript
//     across a tree boundary with its own path-escape declaration.
// So the duplication stays, and this file pins the REFUSAL DECISION: for each
// malformed family in the fixture, does each implementation refuse? That needs
// no import and is transport-independent. Without it, validate.mjs's refusal
// arms are fed nothing: on a well-formed tokens.json there is no tie to refuse,
// and the cross-file census compares only the lists.
import { test } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, cpSync, readFileSync, writeFileSync, rmSync, readdirSync } from "node:fs";
import { tmpdir } from "node:os";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";

import { typeLadderFrom, LADDER_REFUSE } from "./emit.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const repoRoot = join(here, "..");
const FIXTURE_NAME = "ladder-refusal-fixture.json";
const fixture = JSON.parse(readFileSync(join(here, FIXTURE_NAME), "utf8"));
const CASES = fixture.cases;
const ROSTER = fixture.implementations;
const SENTINEL = fixture.sentinel;

// The fixture must not be able to go blind either: a fixture that lost its cases
// would leave every loop below iterating nothing and this whole file would pass
// vacuously — the exact defect it exists to prevent, re-entered through the fix.
test("the fixture itself declares something to measure", () => {
  assert.equal(SENTINEL, LADDER_REFUSE,
    `${FIXTURE_NAME} declares sentinel ${JSON.stringify(SENTINEL)} but design/emit.mjs exports LADDER_REFUSE=${JSON.stringify(LADDER_REFUSE)}`);
  assert.ok(CASES.length >= 4, `${FIXTURE_NAME} carries only ${CASES.length} malformed case(s); the four families are missing / non-object / zero-rung / tied`);
  assert.ok(ROSTER.length >= 3, `${FIXTURE_NAME} rosters only ${ROSTER.length} implementation(s)`);
  for (const id of ["missing-family", "non-object-family", "zero-rung-family", "tied-size-family"])
    assert.ok(CASES.some((c) => c.id === id), `${FIXTURE_NAME} has no case "${id}"`);
});

/** Build a whole tokens-shaped doc whose type.chrome is this case's family. */
function docFor(c) {
  return c.kind === "omit" ? { type: {} } : { type: { chrome: c.family } };
}

// ---------------------------------------------------------------------------
// ARM 1 — design/emit.mjs typeLadderFrom, in-process.
// ---------------------------------------------------------------------------
test("emit: typeLadderFrom REFUSES every malformed family in the fixture", () => {
  for (const c of CASES) {
    let refused = null;
    let got;
    try {
      got = typeLadderFrom(docFor(c), "chrome");
    } catch (e) {
      refused = String(e && e.message);
    }
    assert.ok(
      refused !== null,
      `IMPLEMENTATION "emit" (design/emit.mjs typeLadderFrom) DIVERGED on ${FIXTURE_NAME} case "${c.id}": it returned ${JSON.stringify(got)} instead of refusing. ${c.why}`,
    );
    assert.ok(
      refused.includes(SENTINEL),
      `IMPLEMENTATION "emit" refused case "${c.id}" without the sentinel "${SENTINEL}": ${refused}`,
    );
  }
});

test("emit: the POSITIVE CONTROL — the real tokens.json still derives a ladder", () => {
  const tokens = JSON.parse(readFileSync(join(here, "tokens.json"), "utf8"));
  const ladder = typeLadderFrom(tokens, "chrome");
  assert.ok(ladder.length >= 4,
    `derived only ${ladder.length} chrome rung(s) from the real tokens.json — the arm above would refuse everything and prove nothing`);
});

// ---------------------------------------------------------------------------
// ARM 2 — design/validate.mjs chromeLadderAscending, through the REAL CLI.
//
// It cannot be imported: validate.mjs is a script that reads tokens.json and
// calls process.exit at module scope, and chromeLadderAscending is deliberately
// not exported (ground (1) above). Its observable refusal IS the CLI's exit code
// and problem report, so that is what is driven — exactly the shape
// design/validate-life-fence.test.mjs already uses for the lifecycle half, and
// it touches validate.mjs' dependency contract not at all.
// ---------------------------------------------------------------------------
function runValidateWithChrome(mutate) {
  const dir = mkdtempSync(join(tmpdir(), "bp-ladder-refusal-"));
  try {
    cpSync(here, dir, { recursive: true });
    const tp = join(dir, "tokens.json");
    const t = JSON.parse(readFileSync(tp, "utf8"));
    mutate(t);
    writeFileSync(tp, JSON.stringify(t, null, 2) + "\n");
    const r = spawnSync(process.execPath, [join(dir, "validate.mjs")], { encoding: "utf8" });
    const out = `${r.stdout}${r.stderr}`;
    // The LADDER_PAIR_FLOOR assertion in validate.mjs also carries the sentinel,
    // so the sentinel ALONE does not discriminate. A ladder refusal is a line
    // that carries the sentinel AND names type.chrome; the control below proves
    // that pair returns 0 on an unmutated tree.
    const ladderLines = out.split("\n").filter((l) => l.includes(SENTINEL) && l.includes("type.chrome"));
    return { status: r.status, out, ladderLines };
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

test("validate: chromeLadderAscending REFUSES every malformed family in the fixture", () => {
  for (const c of CASES) {
    const { status, out, ladderLines } = runValidateWithChrome((t) => {
      if (c.kind === "omit") delete t.type.chrome;
      else t.type.chrome = c.family;
    });
    assert.notEqual(
      status, 0,
      `IMPLEMENTATION "validate" (design/validate.mjs chromeLadderAscending) DIVERGED on ${FIXTURE_NAME} case "${c.id}": the validator exited 0. ${c.why}\n${out}`,
    );
    assert.ok(
      ladderLines.length >= 1,
      `IMPLEMENTATION "validate" DIVERGED on ${FIXTURE_NAME} case "${c.id}": it exited ${status} but printed no "${SENTINEL}" line naming type.chrome, so the ladder derivation went blind and something ELSE failed the run. ${c.why}\n${out}`,
    );
  }
});

test("validate: the CONTROL — an unmutated copy exits 0 and prints no ladder refusal", () => {
  const { status, out, ladderLines } = runValidateWithChrome(() => {});
  assert.equal(status, 0, `expected exit 0 on an unmutated copy, got ${status}\n${out}`);
  assert.equal(ladderLines.length, 0,
    `the unmutated copy printed a ladder refusal, so the arm above measures the copy step, not the mutation\n${out}`);
});

// ---------------------------------------------------------------------------
// ARM 3 — ENROLMENT. The web implementation is TypeScript; the doc-gates design
// job runs Node 20, which cannot execute it, so its driver lives in the web
// suite and reads THIS fixture. What this arm holds is that it is still enrolled:
// a web driver deleted or unhooked from the fixture reds here, naming "web".
// This is a source census, and it is only as good as its control — so the same
// predicate is run against a file that must NOT satisfy it.
// ---------------------------------------------------------------------------
// THE PREDICATE READS CODE, NOT PROSE: comments are stripped first, because a
// comment naming the fixture above a repointed read would keep a de-enrolled
// driver green. The stripper has its own control below.
function stripComments(src) {
  let out = "";
  let i = 0;
  const n = src.length;
  let quote = null; // '"' | "'" | "`" when inside a string/template
  while (i < n) {
    const c = src[i];
    const d = src[i + 1];
    if (quote) {
      if (c === "\\") { out += c + (d ?? ""); i += 2; continue; }
      if (c === quote) quote = null;
      out += c; i += 1; continue;
    }
    if (c === "/" && d === "/") { while (i < n && src[i] !== "\n") i += 1; continue; }
    if (c === "/" && d === "*") { i += 2; while (i < n && !(src[i] === "*" && src[i + 1] === "/")) i += 1; i += 2; continue; }
    if (c === '"' || c === "'" || c === "`") { quote = c; out += c; i += 1; continue; }
    out += c; i += 1;
  }
  return out;
}

const FIXTURE_REL_FROM_WEB = "../../design/" + FIXTURE_NAME;

function enrolsCode(sourcePath) {
  const code = stripComments(readFileSync(join(repoRoot, sourcePath), "utf8"));
  return code.includes(FIXTURE_REL_FROM_WEB) && /\.cases\b/.test(code);
}

test("web: the web driver is still enrolled against this fixture", () => {
  const web = ROSTER.find((i) => i.id === "web");
  assert.ok(web, `${FIXTURE_NAME} no longer rosters the "web" implementation`);

  // CONTROL A — THE STRIPPER ACTUALLY STRIPS. A stripper that returned its input
  // unchanged would restore the prose-matching bug this arm exists to avoid, and
  // would do it silently. This sentence appears ONLY inside a comment in the web
  // file, so it must survive the raw read and NOT survive the strip.
  const rawWeb = readFileSync(join(repoRoot, web.file), "utf8");
  const PROSE_ONLY = "THE WEB ARM OF THE LADDER-REFUSAL CONFORMANCE TABLE";
  assert.ok(rawWeb.includes(PROSE_ONLY),
    `${web.file} no longer carries the marker sentence this arm's stripper control keys on; update the control rather than deleting it`);
  assert.equal(stripComments(rawWeb).includes(PROSE_ONLY), false,
    "stripComments left a comment-only sentence behind — the enrolment predicate is reading prose again and a repointed read would pass unnoticed");

  // CONTROL B — THE STRIPPER DOES NOT EAT CODE. A stripper that over-stripped
  // would red this arm on a perfectly enrolled file.
  assert.ok(stripComments(rawWeb).includes("readFileSync"),
    "stripComments removed executable code — the enrolment verdict below would be a false red");

  assert.ok(
    enrolsCode(web.file),
    `IMPLEMENTATION "web" (${web.file} ${web.symbol}) IS NO LONGER ENROLLED: no executable line in it reads ${FIXTURE_REL_FROM_WEB} and iterates its cases, so the refusal contract is pinned for ${ROSTER.length - 1} of ${ROSTER.length} implementations and the web copy can relax its tie-refusal unobserved.`,
  );

  // CONTROL C — the predicate discriminates between files. design/emit/vocab.mjs is an
  // implementation and does NOT enrol (it is driven from here instead), so a
  // predicate that said "yes" to everything would be caught.
  assert.equal(enrolsCode("design/emit/vocab.mjs"), false,
    "the enrolment predicate returned true for design/emit/vocab.mjs, which does not read the fixture — it is matching everything and proves nothing");
});

// ---------------------------------------------------------------------------
// ARM 4 — THE CENSUS. The count MOVES; a fourth copy must not arrive unenrolled.
// Keyed on the SHAPE (the tie-refusal line), not on a name: a name-keyed sweep
// over these trees returns six, three of them colour ladders.
// ---------------------------------------------------------------------------
// Assembled from two halves so THIS file's own source does not contain the
// literal it searches for — a census that matches itself counts one too many and
// hides the direction it was built to catch.
const TIE_SHAPE = "new Set(steps.map((" + "[, size]) => size))";

function censusFiles() {
  const hits = [];
  const roots = [
    { dir: join(repoRoot, "design"), rel: "design", exts: [".mjs"] },
    // the emitter's modules: typeLadderFrom lives in design/emit/vocab.mjs
    { dir: join(repoRoot, "design", "emit"), rel: "design/emit", exts: [".mjs"] },
    { dir: join(repoRoot, "web", "__tests__"), rel: "web/__tests__", exts: [".ts"] },
  ];
  for (const root of roots) {
    for (const name of readdirSync(root.dir)) {
      if (!root.exts.some((e) => name.endsWith(e))) continue;
      const rel = `${root.rel}/${name}`;
      if (readFileSync(join(root.dir, name), "utf8").includes(TIE_SHAPE)) hits.push(rel);
    }
  }
  return hits.sort();
}

test("census: every derivation in the tree is on the roster, and this file is not one of them", () => {
  const found = censusFiles();
  // SELF-MATCH CONTROL. A census whose regex matches its own source over-counts
  // by one and the extra hit looks exactly like a real fourth copy.
  assert.ok(
    !found.includes("design/ladder-refusal-conformance.test.mjs"),
    "the census matched its own source; TIE_SHAPE has been reassembled into a contiguous literal and the count is one too high",
  );
  // FLOOR. A census that stopped matching would find nothing and this arm would
  // agree with an empty roster.
  assert.ok(found.length >= 3,
    `the census found only ${found.length} derivation site(s) [${found.join(", ")}] — the shape it keys on has been reformatted away and its silence is not evidence that no copy exists`);
  const rostered = ROSTER.map((i) => i.file).sort();
  assert.deepEqual(
    found, rostered,
    `the ladder-derivation census and ${FIXTURE_NAME}'s roster disagree.\n  in the tree: [${found.join(", ")}]\n  on the roster: [${rostered.join(", ")}]\n` +
    "A site in the tree and not on the roster is a copy of the refusal contract that nothing drives. A site on the roster and not in the tree was derived away — retire the row and say where it went.",
  );
});
