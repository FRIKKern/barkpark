// design/emit-fence.test.mjs — the standing regression test for the `--write`
// ATTRIBUTION FENCE in design/emit.mjs (charter cloud-console-hardening D21/D41).
// Zero-dep (node:test + node:assert). Run: node design/emit-fence.test.mjs
//
// WHY THIS FILE EXISTS. emit.mjs' `--write` refuses to replace a generated region
// whose SHA-256 does not match design/emit-manifest.json: the fence that stops a
// regeneration silently deleting hand-written CSS placed inside a marker. The
// fence's helpers (attribute/lostLines) are tested through design/check.mjs; this
// suite drives the REAL emit.mjs CLI against a throwaway copy of the tree it
// reads, so run()'s refusal itself can fail. Deleting the `--write` pre-flight
// block from run() turns tests (a)/(b) red; the "does not over-fire" test (d)
// pins the opposite failure, a fence that refuses a legitimate token edit.

import { test } from "node:test";
import assert from "node:assert/strict";
import { spawn, spawnSync } from "node:child_process";
import {
  mkdtempSync, mkdirSync, cpSync, copyFileSync, readFileSync, writeFileSync, realpathSync,
  rmSync, readdirSync, statSync, utimesSync, existsSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";
import { ARTIFACTS, AUDIT_ACTIONS_PATH, MARKS_SPEC_PATH, parseSpecMarks } from "./emit.mjs";
import { evaluateMirror, SURFACE_PATH, BUNDLE_PATH, MIRROR_NAME } from "./paper-editor-mirror.mjs";
import { assembledText } from "../api/assets/paper-editor/scripts/source-assets.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const repoRoot = join(here, "..");

// A CSS custom-property line that emit.mjs will NEVER regenerate — so it reads as
// UNATTRIBUTED hand-written content the moment it lands inside a marker, and
// lostLines() reports it verbatim (it is non-empty, the property that clears the
// blank-line filter). This stands in for the 33 `.bp-lc-*` rules of 1d928b3bf.
const CSS_SENTINEL = "  --bp-hand-authored-sentinel-DO-NOT-DELETE: 1;";
// A whole-file (Go) artifact's region IS the entire file, so any hand-written line
// makes its digest miss the ledger. A trailing comment is enough and never compiles.
const GO_SENTINEL = "// bp-hand-authored-sentinel-DO-NOT-DELETE";
const RAW_SINK = "api/assets/paper-surface/paper-surface.css";

// Build a throwaway copy of EXACTLY the tree emit.mjs reads: all of design/ (its
// own source + tokens.json + themes + derive + the mirror module + the manifest)
// plus every ARTIFACTS path and the paper-editor mirror's two files. emit.mjs
// derives repoRoot from its OWN location, so running the COPY makes the temp dir
// the repo root — no env override needed, and the real tree is never touched.
function makeTree() {
  // realpath the temp root: on macOS $TMPDIR lives under a /var → /private/var
  // symlink, and emit.mjs' CLI self-detection compares process.argv[1] against
  // fileURLToPath(import.meta.url) (which node realpaths). A raw /var path would
  // silently skip run() — the subprocess would exit 0 having done nothing.
  const root = realpathSync(mkdtempSync(join(tmpdir(), "emit-fence-")));
  tempRoots.push(root);
  cpSync(join(repoRoot, "design"), join(root, "design"), { recursive: true });
  const files = new Set([
    ...ARTIFACTS.map((a) => a.path), SURFACE_PATH, BUNDLE_PATH, AUDIT_ACTIONS_PATH,
    // An artifact built from a file outside design/ (the mark table: the block spec) names it.
    ...ARTIFACTS.flatMap((a) => (a.source ? [a.source] : [])),
    "api/assets/paper-editor/src/paper-surface/00-foundation-type.css",
    "api/assets/paper-editor/src/paper-surface/02-chat-code-story-layout.css",
    "api/assets/paper-editor/src/paper-surface/03-data-viz-forms-media.css",
    "api/assets/paper-editor/scripts/source-assets.mjs",
    "api/assets/paper-editor/scripts/sync-barkpark.mjs",
  ]);
  for (const rel of files) {
    const dst = join(root, rel);
    mkdirSync(dirname(dst), { recursive: true });
    copyFileSync(join(repoRoot, rel), dst);
  }
  // The raw sink, made from this tree's own fragments so it starts in step whatever the
  // real tree holds. emit --check reports a tree without it.
  mkdirSync(join(root, dirname(RAW_SINK)), { recursive: true });
  writeFileSync(join(root, RAW_SINK), assembledText("paper-surface", { root: join(root, "api/assets/paper-editor") }));
  return root;
}

// Every makeTree() root is removed when the process exits: each case copies
// ~10 MB into $TMPDIR, which macOS never cleans. The exit hook (not per-test
// teardown) keeps the trees inspectable while the run is alive.
const tempRoots = [];
function removeTempRoots() {
  for (const root of tempRoots.splice(0)) {
    try {
      rmSync(root, { recursive: true, force: true });
    } catch {
      // exit handler: nothing sane to do, and the stale sweep below takes
      // any straggler on the next run.
    }
  }
}
process.on("exit", removeTempRoots);

// A KILLED RUN NEVER REACHES `exit`: node's default action for SIGTERM/SIGINT/
// SIGHUP terminates without running `exit` listeners. Handling the signal turns
// it into process.exit(), which does run the hook above, with the conventional
// 128+n status so the caller still sees a killed run.
for (const [signal, n] of [["SIGINT", 2], ["SIGTERM", 15], ["SIGHUP", 1]]) {
  process.on(signal, () => process.exit(128 + n));
}

// SIGKILL cannot be caught by anything, so every run also sweeps emit-fence-*
// dirs that a PREVIOUS run left behind. The age bar keeps a concurrent run's
// live trees safe: a whole run takes seconds, so a tree older than this has no
// owner left.
const STALE_TREE_MS = 6 * 60 * 60 * 1000;
function sweepStaleTrees(dir = tmpdir(), now = Date.now()) {
  let swept = 0;
  let names = [];
  try {
    names = readdirSync(dir);
  } catch {
    return 0;
  }
  for (const name of names) {
    if (!name.startsWith("emit-fence-")) continue;
    const path = join(dir, name);
    try {
      if (now - statSync(path).mtimeMs > STALE_TREE_MS) {
        rmSync(path, { recursive: true, force: true });
        swept += 1;
      }
    } catch {
      // raced with another sweeper, or not ours to stat: leave it
    }
  }
  return swept;
}

// Child modes for the cleanup tests at the bottom of this file. Each one
// returns before any test is registered, so a child never recurses.
if (process.env.EMIT_FENCE_CHILD === "sweep") {
  console.log(`swept ${sweepStaleTrees()}`);
  process.exit(0);
}
if (process.env.EMIT_FENCE_CHILD === "hold") {
  makeTreeForChild();
  console.log("tree-made");
  setInterval(() => {}, 1000);
  // Top-level await: module evaluation stops here, so no test is registered.
  await new Promise(() => {});
}
sweepStaleTrees();

function makeTreeForChild() {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "emit-fence-")));
  tempRoots.push(root);
  writeFileSync(join(root, "marker"), "held by a child the test will SIGTERM\n");
  return root;
}

function emit(root, args) {
  const r = spawnSync(process.execPath, [join(root, "design", "emit.mjs"), ...args], {
    encoding: "utf8",
  });
  return { code: r.status, out: r.stdout ?? "", err: r.stderr ?? "" };
}

const readIn = (root, rel) => readFileSync(join(root, rel), "utf8");
const writeIn = (root, rel, text) => writeFileSync(join(root, rel), text);

// Splice a sentinel line into the FIRST line inside a css artifact's tokens marker,
// simulating a developer hand-editing rules inside the generated block.
function injectInsideMarker(root, rel) {
  const before = readIn(root, rel);
  const after = before.replace(
    /(BEGIN GENERATED: tokens[^\n]*\n)/,
    `$1${CSS_SENTINEL}\n`,
  );
  assert.notEqual(after, before, `could not find the tokens marker in ${rel} to inject into`);
  writeIn(root, rel, after);
}

const MARKER_CSS = "cloud/priv/static/app.css";       // css: tokens-marker surface
const WHOLE_FILE = "internal/taskboard/tokens_gen.go"; // go: whole-file artifact

// ── harness sanity: a faithful copy passes --check clean ─────────────────────
// If this fails the temp tree is not a faithful mirror and every fence assertion
// below is meaningless. Deleting run()'s write-fence does NOT affect --check, so
// this stays green under the mutation — it is the control, not the tripwire.
test("harness: a fresh copy of the tree passes `emit --check` (exit 0)", () => {
  const root = makeTree();
  const r = emit(root, ["--check"]);
  assert.equal(r.code, 0, `--check should be clean on a faithful copy\n${r.out}\n${r.err}`);
});

// ── (a) REFUSE an unattributed MARKER-SPAN write ─────────────────────────────
test("fence REFUSES an unattributed marker-span write: non-zero exit, sentinel SURVIVES", () => {
  const root = makeTree();
  injectInsideMarker(root, MARKER_CSS);
  const r = emit(root, ["--write"]);
  assert.notEqual(r.code, 0, `--write must exit non-zero on unattributed content\n${r.out}\n${r.err}`);
  assert.match(r.err, /REFUSED/, "the refusal must announce itself (REFUSED)");
  // The whole point: nothing was written, so the hand-written line is still there.
  assert.ok(
    readIn(root, MARKER_CSS).includes(CSS_SENTINEL),
    "the sentinel inside the marker was DELETED — the fence did not hold",
  );
  // and the fence must NAME the line it would have dropped (lostLines reporting).
  assert.ok(r.err.includes(CSS_SENTINEL.trim()), "the refusal must name the line it would delete");
});

// ── (a) REFUSE an unattributed WHOLE-FILE write ──────────────────────────────
test("fence REFUSES an unattributed whole-file write: non-zero exit, sentinel SURVIVES", () => {
  const root = makeTree();
  const before = readIn(root, WHOLE_FILE);
  writeIn(root, WHOLE_FILE, `${before}\n${GO_SENTINEL}\n`);
  const r = emit(root, ["--write"]);
  assert.notEqual(r.code, 0, `--write must exit non-zero on an unattributed whole file\n${r.out}\n${r.err}`);
  assert.match(r.err, /REFUSED/, "the refusal must announce itself (REFUSED)");
  assert.ok(
    readIn(root, WHOLE_FILE).includes(GO_SENTINEL),
    "the sentinel appended to the whole-file artifact was DELETED — the fence did not hold",
  );
});

// ── (a) --write --force performs the deletion AND names the lines ────────────
test("`--write --force` OVERRIDES the fence: sentinel is deleted, and the line is NAMED", () => {
  const root = makeTree();
  injectInsideMarker(root, MARKER_CSS);
  const r = emit(root, ["--write", "--force"]);
  assert.equal(r.code, 0, `--write --force should complete the regeneration (exit 0)\n${r.out}\n${r.err}`);
  assert.ok(
    !readIn(root, MARKER_CSS).includes(CSS_SENTINEL),
    "--force must actually delete the unattributed line",
  );
  // "while naming the lines" — DELETING banner + the exact bytes it removed.
  assert.match(r.err, /DELETING/, "--force must announce the override (DELETING)");
  assert.ok(r.err.includes(CSS_SENTINEL.trim()), "--force must name the line it deleted");
});

// ── (b) does NOT over-fire: a legitimate tokens.json edit still regenerates ───
// This is the property that catches an OVER-TIGHT fence — one that refuses a write
// even where the on-disk region is attributable (drift, but the ledger matches).
// Editing type.reading.body.size drifts paper-surface.css legitimately; its region
// is still attributed, so `--write` must regenerate it and exit 0 with no refusal.
test("fence does NOT over-fire: a legitimate design/tokens.json edit regenerates, exit 0, no refusal", () => {
  const root = makeTree();
  const tok = JSON.parse(readIn(root, "design/tokens.json"));
  const oldSize = tok.type.reading.body.size;
  const newSize = oldSize + 1; // a real, attributed drift — NOT a color (seam guard is color-only)
  tok.type.reading.body.size = newSize;
  writeIn(root, "design/tokens.json", `${JSON.stringify(tok, null, 2)}\n`);

  const r = emit(root, ["--write"]);
  assert.equal(r.code, 0, `a legitimate token edit must write cleanly\n${r.out}\n${r.err}`);
  assert.doesNotMatch(r.err, /REFUSED/, "the fence over-fired on an attributed, legitimately-drifted region");
  assert.ok(
    readIn(root, SURFACE_PATH).includes(`--tok-reading-body-size: ${newSize}px;`),
    "the edited token did not reach the regenerated paper-surface.css",
  );
});

// ── (c) TWO generated regions in ONE file attribute INDEPENDENTLY ─────────────
// The ledger is keyed `<path>#<artifact name>`, not by path alone. A path-keyed
// ledger gives two regions in one file ONE slot: last write wins, the loser reads
// "unattributed" forever (design/check.mjs red permanently, `--write` refusing
// all-or-nothing). The registry comment invites a second markerBegin/markerEnd per
// file, so this is a shape the emitter must actually hold.
//
// Reverting regionKey() to `u.path` (re-blessed with --adopt) turns the two-slot
// test and the "hand-edit the SECOND region" case red. The "hand-edit the FIRST
// region" case stays green either way and pins the mirror-image behaviour.
//
// The second region is registered INSIDE THE TEMP COPY (never in the real
// ARTIFACTS): a probe marker appended to app.js plus an ARTIFACTS.push() spliced
// into the copied emit.mjs, so the real registry is never widened by a test.
const TWO_REGION_FILE = "cloud/priv/static/app.js"; // already owns two real regions
const PROBE_NAME = "second-region probe";
const PROBE_BEGIN = "/* BEGIN GENERATED: bp-probe */";
const PROBE_END = "/* END GENERATED: bp-probe */";
const PROBE_BODY = "    var BP_PROBE = 1;";

function addSecondRegion(root) {
  // 1. the file grows a SECOND marker block, byte-identical to what the probe emits.
  const js = readIn(root, TWO_REGION_FILE);
  writeIn(root, TWO_REGION_FILE, `${js}\n${PROBE_BEGIN}\n${PROBE_BODY}\n${PROBE_END}\n`);
  // 2. the COPIED emitter registers it — pushed before evaluateAll() is defined so
  //    the CLI at the bottom of the module sees the extra artifact.
  const src = readIn(root, "design/emit.mjs");
  const anchor = "export function evaluateAll()";
  assert.ok(src.includes(anchor), "could not find evaluateAll() to register the probe artifact before");
  const push = `ARTIFACTS.push({ name: ${JSON.stringify(PROBE_NAME)}, path: ${JSON.stringify(TWO_REGION_FILE)}, kind: "css",
  markerBegin: ${JSON.stringify(PROBE_BEGIN)}, markerEnd: ${JSON.stringify(PROBE_END)},
  build: () => ${JSON.stringify(PROBE_BODY)} });\n\n`;
  writeIn(root, "design/emit.mjs", src.replace(anchor, push + anchor));
}

const manifestKeys = (root) =>
  Object.keys(JSON.parse(readIn(root, "design/emit-manifest.json")).regions);

test("two generated regions in ONE file each own a ledger slot and attribute independently", () => {
  const root = makeTree();
  addSecondRegion(root);

  // The probe is brand-new, so it is UNKNOWN until blessed — --adopt is the one
  // sanctioned way in, and it must not disturb the region already recorded there.
  const adopt = emit(root, ["--adopt"]);
  assert.equal(adopt.code, 0, `--adopt should succeed\n${adopt.out}\n${adopt.err}`);
  assert.match(adopt.out, /adopt second-region probe/, "--adopt did not bless the second region");

  // The expected slots are DERIVED from the registry, not quoted: app.js already
  // carries more than one real generated region (the bp-theme ids enum and the
  // audit action labels), and a quoted pair would red the day a third lands —
  // reporting a collision that is not there.
  const keys = manifestKeys(root).filter((k) => k.startsWith(`${TWO_REGION_FILE}#`));
  const realSlots = ARTIFACTS
    .filter((a) => a.path === TWO_REGION_FILE)
    .map((a) => `${TWO_REGION_FILE}#${a.name}`);
  assert.ok(realSlots.length >= 1, `${TWO_REGION_FILE} is no longer a registered artifact — re-point this test`);
  assert.deepEqual(
    keys.slice().sort(),
    [...realSlots, `${TWO_REGION_FILE}#${PROBE_NAME}`].sort(),
    `the ${realSlots.length + 1} regions of one file must hold ${realSlots.length + 1} distinct ledger slots (a path-keyed ledger holds one)`,
  );

  // Every region of the file attributed: --check is clean.
  const clean = emit(root, ["--check"]);
  assert.equal(clean.code, 0, `both regions must attribute after --adopt\n${clean.out}\n${clean.err}`);
  assert.doesNotMatch(clean.err, /UNATTRIBUTED/, "a region in the two-region file reads unattributed");
});

// Independence has a second half: a hand-edit of EITHER region must red on its OWN
// name and leave the other one attributed. Same predicate design/check.mjs Part A
// runs (attribute()), driven here through the emitter's own --check.
// Every region of the file is a case, the two REAL ones included: the audit action
// labels arm (cch-w65) is the standing form of that slice's hand-edit mutation
// proof — a label re-typed by hand inside the marker must red the gate on its own
// name, and it can only do so on the artifact-keyed ledger (charter D835).
const REGION_CASES = [
  ["the bp-theme ids", "cloud SPA theme ids", "BEGIN GENERATED: bp-theme ids"],
  ["the audit action labels", "cloud SPA audit action labels", "BEGIN GENERATED: audit action labels"],
  ["the probe", PROBE_NAME, PROBE_BEGIN],
];
for (const [which, edited, marker] of REGION_CASES) {
  test(`a hand-edit inside ${which} region of a multi-region file reds --check on that region ALONE`, () => {
    const root = makeTree();
    addSecondRegion(root);
    assert.equal(emit(root, ["--adopt"]).code, 0, "--adopt must bless every region first");

    const sentinel = "  var bpHandAuthoredSentinel = 1; // DO-NOT-DELETE";
    const before = readIn(root, TWO_REGION_FILE);
    const escaped = marker.replace(/[.*+?^${}()|[\]\\/]/g, "\\$&");
    const after = before.replace(new RegExp(`(${escaped}[^\\n]*\\n)`), `$1${sentinel}\n`);
    assert.notEqual(after, before, `could not inject into ${which} region`);
    writeIn(root, TWO_REGION_FILE, after);

    const r = emit(root, ["--check"]);
    assert.notEqual(r.code, 0, `a hand-edit inside ${which} region must red --check\n${r.out}\n${r.err}`);
    assert.ok(
      r.err.includes(`UNATTRIBUTED ${edited}`) || r.err.includes(`DRIFT ${edited}`),
      `the report must name the edited region (${edited})\n${r.err}`,
    );
    for (const [, untouched] of REGION_CASES.filter(([, n]) => n !== edited)) {
      assert.ok(
        !r.err.includes(`UNATTRIBUTED ${untouched}`),
        `the UNTOUCHED region (${untouched}) was dragged down with its file-mate — the slots are not independent\n${r.err}`,
      );
    }
    // and the fence still refuses to write over the hand-edited bytes.
    const w = emit(root, ["--write"]);
    assert.notEqual(w.code, 0, "--write must refuse over a hand-edited region in a two-region file");
    assert.ok(readIn(root, TWO_REGION_FILE).includes(sentinel), "the sentinel was DELETED — the fence did not hold");
  });
}

// ── the ORPHAN SLOT prune ─────────────────────────────────────────────────────
// run() must drop ledger keys no ARTIFACTS entry produces any more; otherwise a
// renamed artifact leaves a slot in design/emit-manifest.json asserting a
// SHA-256 for a surface that does not exist, indistinguishable from a live slot.
// Both directions are guarded. Deleting a LIVE slot is the worse failure (the
// next --check reports a legitimately generated region as UNATTRIBUTED and sends
// a developer to --adopt over unverified bytes), so over-pruning gets its own arms:
//
//   UNDER-prune  restore `const nextRegions = { ...regions };` in run()
//                → (o1) and (o2) RED; (o3)/(o4)/(o5) stay GREEN.
//   OVER-prune   drop the mirror from claimedKeys (`new Set(results.map(regionKey))`)
//                → (o5) RED: the mirror is claimed by the POST-step, not the
//                  artifact loop, and a ledger built from `results` alone eats it.
//   OVER-prune   exclude errored units (`.filter((u) => !u.error)`)
//                → (o4) RED: a surface that merely failed to READ loses its slot.
//
// Limit: (o3) does not red when the prune spreads across every key sharing a
// path with an orphan, because the write loop re-adds every live digest right
// after. The arms that catch an over-fire are (o4) and (o5).

// A key shaped exactly like a real slot for a surface that no longer exists. This
// is what a rename leaves behind.
const RETIRED_KEY = "design/retired-surface.css#a surface that no longer exists";
const RETIRED_DIGEST = "0".repeat(64);

function plantOrphan(root) {
  const man = JSON.parse(readIn(root, "design/emit-manifest.json"));
  man.regions[RETIRED_KEY] = RETIRED_DIGEST;
  writeIn(root, "design/emit-manifest.json", `${JSON.stringify(man, null, 2)}\n`);
}

// Unregister ONE artifact from the COPIED emitter — the rename, seen from the
// registry's side: the file and its marker stay on disk, but no ARTIFACTS entry
// claims that name any more, exactly as if it had been re-keyed.
function unregisterArtifact(root, name) {
  const src = readIn(root, "design/emit.mjs");
  const anchor = "export function evaluateAll()";
  assert.ok(src.includes(anchor), "could not find evaluateAll() to unregister an artifact before");
  const drop =
    `{ const i = ARTIFACTS.findIndex((a) => a.name === ${JSON.stringify(name)});\n` +
    `  if (i < 0) throw new Error("no ARTIFACTS entry named " + ${JSON.stringify(name)});\n` +
    `  ARTIFACTS.splice(i, 1); }\n\n`;
  writeIn(root, "design/emit.mjs", src.replace(anchor, drop + anchor));
}

// The two slots of cloud/priv/static/app.js are the whole point of the same-path
// arm: drop one and the OTHER must survive. Derived from the registry, not quoted,
// so this re-points itself if the names move.
const SAME_PATH_SLOTS = ARTIFACTS.filter((a) => a.path === "cloud/priv/static/app.js");
const DROPPED = SAME_PATH_SLOTS[0];
const SURVIVOR = SAME_PATH_SLOTS[1];
const MIRROR_KEY = `${BUNDLE_PATH}#${MIRROR_NAME}`;

test("(o1) --write emits ONLY keys a unit claimed: an unregistered artifact's slot is GONE", () => {
  assert.ok(SURVIVOR, "cloud/priv/static/app.js no longer carries two slots — re-point this test");
  const root = makeTree();
  const droppedKey = `${DROPPED.path}#${DROPPED.name}`;
  const before = manifestKeys(root);
  assert.ok(before.includes(droppedKey), `the ledger must start with ${droppedKey}`);

  unregisterArtifact(root, DROPPED.name);
  const w = emit(root, ["--write"]);
  assert.equal(w.code, 0, `--write should succeed after unregistering\n${w.out}\n${w.err}`);

  assert.ok(
    !manifestKeys(root).includes(droppedKey),
    `${droppedKey} survived --write — the ledger still asserts a digest for an artifact no unit claims`,
  );
  assert.match(w.out, new RegExp(`PRUNE ${droppedKey.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}`),
    "--write pruned the slot without naming it");
  // and it removed EXACTLY that one — the removal half of the pair whose survival
  // half is (o3).
  assert.deepEqual(
    before.filter((k) => !manifestKeys(root).includes(k)),
    [droppedKey],
    "--write removed something other than the one unclaimed slot",
  );
});

test("(o3) the SAME-PATH sibling of an unregistered artifact is NEVER pruned", () => {
  const root = makeTree();
  unregisterArtifact(root, DROPPED.name);
  const survivorKey = `${SURVIVOR.path}#${SURVIVOR.name}`;
  const before = manifestKeys(root);
  assert.ok(before.includes(survivorKey), `the ledger must start with ${survivorKey}`);

  assert.equal(emit(root, ["--write"]).code, 0, "--write should succeed");
  const after = manifestKeys(root);

  // The live sibling shares the path AND the key prefix with the pruned one. A
  // prune keyed on path (or on any prefix) would take both.
  assert.ok(after.includes(survivorKey),
    `${survivorKey} was pruned along with its file-mate — the predicate is not derived from the units`);
  // and the mirror, claimed by the POST-step rather than the artifact loop, keeps its slot.
  assert.ok(after.includes(MIRROR_KEY), `${MIRROR_KEY} was pruned — the mirror's claim was not counted`);
  // NOTHING else went with it. Stated as a SURVIVAL set (every key but the dropped
  // one is still there) rather than as a removal set, so this case stays GREEN
  // under the `{ ...regions }` mutation — it pins only the over-firing direction.
  assert.deepEqual(
    before.filter((k) => k !== `${DROPPED.path}#${DROPPED.name}` && !after.includes(k)),
    [],
    "--write removed a slot other than the one unclaimed one",
  );
});

test("(o5) CONTROL: --write on an UNMODIFIED tree prunes nothing — every one of the real slots survives", () => {
  const root = makeTree();
  const before = manifestKeys(root).slice().sort();
  assert.ok(before.length > 20, `the ledger should carry the real slot set, got ${before.length}`);
  const w = emit(root, ["--write"]);
  assert.equal(w.code, 0, `--write should succeed on a faithful copy\n${w.out}\n${w.err}`);
  assert.deepEqual(manifestKeys(root).slice().sort(), before,
    "--write changed the KEY SET of a healthy tree — the prune is over-firing");
  assert.doesNotMatch(w.out, /PRUNE /, "a healthy tree reported a prune");
});

test("(o2) --adopt NAMES an orphan slot and KEEPS it; --write is the mode that removes it", () => {
  const root = makeTree();
  plantOrphan(root);

  const a = emit(root, ["--adopt"]);
  assert.equal(a.code, 0, `--adopt should succeed\n${a.out}\n${a.err}`);
  assert.ok(a.err.includes(`ORPHAN ${RETIRED_KEY}`),
    `--adopt did not NAME the orphan slot (it passed silently)\n${a.err}`);
  assert.ok(manifestKeys(root).includes(RETIRED_KEY),
    "--adopt DROPPED the orphan — adopt must never remove a slot, only report it");

  const w = emit(root, ["--write"]);
  assert.equal(w.code, 0, `--write should succeed\n${w.out}\n${w.err}`);
  assert.ok(!manifestKeys(root).includes(RETIRED_KEY), "--write kept the orphan slot");
});

test("(o4) a unit whose region is UNREADABLE keeps its slot and is NOT called an orphan", () => {
  const root = makeTree();
  // Strip the BEGIN marker so evaluate() reports an error for this ONE artifact.
  const rel = MARKER_CSS;
  const broken = readIn(root, rel).replace(/[^\n]*BEGIN GENERATED: tokens[^\n]*\n/, "");
  assert.notEqual(broken, readIn(root, rel), `could not remove the tokens marker from ${rel}`);
  const atPath = ARTIFACTS.filter((a) => a.path === rel);
  assert.equal(atPath.length, 1, `${rel} no longer carries exactly one slot — re-point this test`);
  const brokenName = atPath[0].name;
  const brokenKey = `${rel}#${brokenName}`;
  writeIn(root, rel, broken);

  const a = emit(root, ["--adopt"]);
  assert.equal(a.code, 0, `--adopt should still succeed\n${a.out}\n${a.err}`);
  assert.ok(a.out.includes(`skip  ${brokenName}`) || a.err.includes(`skip  ${brokenName}`),
    `--adopt should report the unreadable region as skipped\n${a.out}\n${a.err}`);
  assert.ok(manifestKeys(root).includes(brokenKey),
    `${brokenKey} LOST its slot because its region failed to read — pruning is for absence, never for failure`);
  assert.ok(!a.err.includes(`ORPHAN ${brokenKey}`),
    `an errored unit was reported as an ORPHAN — a later prune would delete a live slot\n${a.err}`);

  // --write refuses outright on an errored unit, so the ledger is not rewritten at all.
  const w = emit(root, ["--write"]);
  assert.notEqual(w.code, 0, "--write must refuse while an artifact is missing its marker");
  assert.ok(manifestKeys(root).includes(brokenKey), `${brokenKey} was pruned by a REFUSED --write`);
});

// ── cleanup on a KILLED run ──────────────────────────────────────────────────
// Each child runs THIS file in a child mode against a private TMPDIR, so the
// assertions see only the child's own trees.
const selfPath = fileURLToPath(import.meta.url);
function privateTmp() {
  const dir = realpathSync(mkdtempSync(join(tmpdir(), "emit-fence-cleanup-probe-")));
  tempRoots.push(dir);
  return dir;
}
const fenceTrees = (dir) => readdirSync(dir).filter((n) => n.startsWith("emit-fence-"));

test("a SIGTERMed run removes its temp trees (the exit hook alone never fires on a signal)", async () => {
  const dir = privateTmp();
  const child = spawn(process.execPath, [selfPath], {
    env: { ...process.env, EMIT_FENCE_CHILD: "hold", TMPDIR: dir },
    stdio: ["ignore", "pipe", "pipe"],
  });
  await new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error("child never made its tree")), 10_000);
    child.stdout.on("data", (b) => {
      if (String(b).includes("tree-made")) { clearTimeout(timer); resolve(); }
    });
  });
  assert.equal(fenceTrees(dir).length, 1, "the child should hold exactly one tree before the signal");
  const code = await new Promise((resolve) => {
    child.on("exit", (c, sig) => resolve(c ?? sig));
    child.kill("SIGTERM");
  });
  assert.equal(code, 143, `a SIGTERMed run should still exit 128+15, got ${code}`);
  assert.deepEqual(fenceTrees(dir), [], "the SIGTERMed run left its emit-fence-* tree behind");
});

test("a later run sweeps trees a SIGKILLed run left behind, and spares a live one", () => {
  const dir = privateTmp();
  const stale = join(dir, "emit-fence-stale");
  const fresh = join(dir, "emit-fence-fresh");
  mkdirSync(stale);
  mkdirSync(fresh);
  const old = new Date(Date.now() - 7 * 60 * 60 * 1000);
  utimesSync(stale, old, old);
  const r = spawnSync(process.execPath, [selfPath], {
    env: { ...process.env, EMIT_FENCE_CHILD: "sweep", TMPDIR: dir },
    encoding: "utf8",
  });
  assert.equal(r.status, 0, `sweep child failed\n${r.stdout}\n${r.stderr}`);
  assert.ok(!existsSync(stale), "a tree older than the stale bar survived the sweep");
  assert.ok(existsSync(fresh), "the sweep removed a FRESH tree — it could belong to a concurrent run");
});

// Three more themes take the generated fragment past its 800 line limit.
test("a theme that overflows the surface fragment is refused by name, before anything is written", () => {
  const root = makeTree();
  const spec = JSON.parse(readIn(root, "design/fixtures/theme-fixture.json"));
  for (const name of ["fx-a", "fx-b", "fx-c"]) writeIn(root, `design/themes/${name}.json`, JSON.stringify({ ...spec, name }));
  const manifest = "design/emit-manifest.json";
  const [surfaceBefore, manifestBefore] = [readIn(root, SURFACE_PATH), readIn(root, manifest)];
  const { code, err } = emit(root, ["--write"]);
  assert.equal(code, 1);
  assert.match(err, /REFUSED, nothing written/);
  assert.match(err, /01-components-generated-theme\.css has \d+ physical lines \(max 800\)/);
  assert.doesNotMatch(err, /ERR_INVALID_ARG_TYPE|canonical source missing/);
  assert.equal(readIn(root, SURFACE_PATH), surfaceBefore, "the fragment was not written");
  assert.equal(readIn(root, manifest), manifestBefore, "the manifest was not written");
});

test("evaluateMirror tells a fragment over its limit from a missing fragment", () => {
  const over = makeTree();
  writeIn(over, SURFACE_PATH, `${readIn(over, SURFACE_PATH)}${"/* pad */\n".repeat(200)}`);
  const big = evaluateMirror(over).error;
  assert.match(big, /will not assemble/);
  assert.match(big, /physical lines \(max 800\)/);
  assert.doesNotMatch(big, /canonical source missing/);
  const gone = makeTree();
  rmSync(join(gone, SURFACE_PATH));
  assert.match(evaluateMirror(gone).error, /canonical source missing/);
});

test("a rerun of emit --write repairs a stale raw sink when no artifact changed", () => {
  const root = makeTree();
  const fresh = readIn(root, RAW_SINK);
  writeIn(root, RAW_SINK, `${fresh}/* stale */\n`);
  const fragmentBefore = readIn(root, SURFACE_PATH);
  const { code, out, err } = emit(root, ["--write"]);
  assert.equal(code, 0, err);
  assert.equal(readIn(root, SURFACE_PATH), fragmentBefore, "no artifact needed a rewrite");
  assert.match(out, /WROTE {2}api\/assets\/paper-surface\/paper-surface\.css/);
  assert.equal(readIn(root, RAW_SINK), fresh, "the sink matches the package surface again");
});

test("emit --check reports a stale raw sink and writes nothing", () => {
  const root = makeTree();
  const fresh = readIn(root, RAW_SINK);
  const stale = `${fresh}/* stale */\n`;
  writeIn(root, RAW_SINK, stale);
  const { code, err } = emit(root, ["--check"]);
  assert.equal(code, 1);
  assert.match(err, /STALE api\/assets\/paper-surface\/paper-surface\.css/);
  assert.equal(readIn(root, RAW_SINK), stale, "--check writes nothing");
});

test("a sink in step is left alone", () => {
  const root = makeTree();
  const check = emit(root, ["--check"]);
  assert.equal(check.code, 0, check.err);
  const write = emit(root, ["--write"]);
  assert.equal(write.code, 0, write.err);
  assert.doesNotMatch(write.out, /WROTE {2}api\/assets\/paper-surface/);
});

test("a missing raw sink with no toolchain is reported, and exits non-zero, in both modes", () => {
  const root = makeTree();
  rmSync(join(root, RAW_SINK));
  const check = emit(root, ["--check"]);
  assert.equal(check.code, 1, check.out);
  assert.match(check.err, /MISSING api\/assets\/paper-surface\/paper-surface\.css/);
  const write = emit(root, ["--write"]);
  assert.equal(write.code, 1, write.out);
  assert.match(write.err, /paper-surface\.css is missing and this tree has no toolchain/);
  assert.equal(existsSync(join(root, RAW_SINK)), false, "it reports; it does not pretend to repair");
});

test("a sync that cannot build fails the emit by name, with no stack", () => {
  const root = makeTree();
  mkdirSync(join(root, "api/assets/paper-editor/node_modules"));
  const { code, err } = emit(root, ["--write"]);
  assert.equal(code, 1);
  assert.match(err, /the sync step failed: sync-barkpark --surface-only exited 1/);
  assert.match(err, /Error \[?ERR_MODULE_NOT_FOUND|Cannot find/, "the cause is named");
  assert.doesNotMatch(err, /^\s+at /m, "no stack");
  assert.doesNotMatch(err, /Node\.js v\d/, "no crash banner");
});

test("with a toolchain a quiet rerun still syncs, and a failed sync fails the emit", () => {
  const sync = "api/assets/paper-editor/scripts/sync-barkpark.mjs";
  const root = makeTree();
  mkdirSync(join(root, "api/assets/paper-editor/node_modules"));
  writeIn(root, sync, 'import { writeFileSync } from "node:fs";\nwriteFileSync(new URL("./ran.txt", import.meta.url), process.argv.slice(2).join(" "));\n');
  const ran = emit(root, ["--write"]);
  assert.equal(ran.code, 0, ran.err);
  assert.equal(readIn(root, "api/assets/paper-editor/scripts/ran.txt"), "--write --surface-only");
  writeIn(root, sync, "process.exit(3);\n");
  const failed = emit(root, ["--write"]);
  assert.equal(failed.code, 1);
  assert.match(failed.err, /sync-barkpark --surface-only exited 3/);
});

test("evaluateMirror names the fragment at fault, not fragment 01", () => {
  const F00 = "api/assets/paper-editor/src/paper-surface/00-foundation-type.css";
  const over = makeTree();
  writeIn(over, F00, `${readIn(over, F00)}${"/* pad */\n".repeat(200)}`);
  const big = evaluateMirror(over).error;
  assert.match(big, /00-foundation-type\.css has \d+ physical lines \(max 800\)/);
  assert.doesNotMatch(big, /01-components-generated-theme/);
  const gone = makeTree();
  rmSync(join(gone, F00));
  assert.match(evaluateMirror(gone).error, /canonical source missing: api\/assets\/paper-editor\/src\/paper-surface\/00-foundation-type\.css/);
});

test("a failed sync with no error line still shows what it printed, and a loud sync that passes is not cut off", () => {
  const sync = "api/assets/paper-editor/scripts/sync-barkpark.mjs";
  const root = makeTree();
  mkdirSync(join(root, "api/assets/paper-editor/node_modules"));
  writeIn(root, sync, 'process.stderr.write("odd failure text\\nsecond line\\n");\nprocess.exit(3);\n');
  const failed = emit(root, ["--write"]);
  assert.equal(failed.code, 1);
  assert.match(failed.err, /exited 3/);
  assert.match(failed.err, /odd failure text[\s\S]*second line/);
  writeIn(root, sync, 'process.stderr.write("x".repeat(2 * 1024 * 1024));\n');
  const loud = spawnSync(process.execPath, [join(root, "design", "emit.mjs"), "--write"], { encoding: "utf8", maxBuffer: 16 * 1024 * 1024 });
  assert.equal(loud.status, 0, loud.stderr.slice(-300));
});

// ── the mark table reader refuses what it cannot read, never skips it ───────
// parseSpecMarks reads every `@name` declaration in Spec.Marks. A second
// declaration of a list, a right-hand side that is not a plain literal, or an
// attribute it does not know would otherwise drop a mark from every client
// without a word, so each one must throw.
const realMarksSpec = readFileSync(join(repoRoot, MARKS_SPEC_PATH), "utf8");
const plantInSpec = (line) => realMarksSpec.replace(/^(\s*)(@aliases .*)$/m, `$1$2\n$1${line}`);

test("mark reader CONTROL: the real Spec.Marks parses (13 marks, 4 aliases)", () => {
  const { marks, aliases } = parseSpecMarks(realMarksSpec);
  assert.equal(marks.length, 13);
  assert.equal(aliases.length, 4);
});

test("mark reader REFUSES a repeated @style (`@style @style ++ ~w(newmark)`)", () => {
  assert.throws(() => parseSpecMarks(plantInSpec("@style @style ++ ~w(newmark)")), /@style is declared more than once/);
});

test("mark reader REFUSES a repeated @aliases (`@aliases Map.put(...)`)", () => {
  assert.throws(() => parseSpecMarks(plantInSpec('@aliases Map.put(@aliases, "b", "strong")')), /@aliases is declared more than once/);
});

test("mark reader REFUSES an unknown attribute whose name has digits (`@style2 ~w(foo)`)", () => {
  assert.throws(() => parseSpecMarks(plantInSpec("@style2 ~w(foo)")), /@style2 is an attribute this reader does not know/);
});

test("mark reader REFUSES a single declaration that is not a plain literal", () => {
  const src = realMarksSpec.replace(/^(\s*)@link_like .*$/m, "$1@link_like ~w(link) ++ ~w(wikilink)");
  assert.throws(() => parseSpecMarks(src), /@link_like is .* not a one-line literal/);
});

test("mark reader REFUSES Module.put_attribute", () => {
  const src = realMarksSpec.replace(/^(\s*)(@aliases .*)$/m, '$1$2\n$1Module.put_attribute(__MODULE__, :style, ~w(x))');
  assert.throws(() => parseSpecMarks(src), /Module\.put_attribute/);
});

test("mark reader REFUSES an unknown attribute with a leading underscore (`@_extra ~w(foo)`)", () => {
  assert.throws(() => parseSpecMarks(plantInSpec("@_extra ~w(foo)")), /@_extra is an attribute this reader does not know/);
});

test("mark reader REFUSES an unknown attribute with a capital (`@newMark ~w(foo)`)", () => {
  assert.throws(() => parseSpecMarks(plantInSpec("@newMark ~w(foo)")), /@newMark is an attribute this reader does not know/);
});

test("mark reader REFUSES a repeated @link_like", () => {
  assert.throws(() => parseSpecMarks(plantInSpec("@link_like @link_like ++ ~w(newlink)")), /@link_like is declared more than once/);
});

test("mark reader REFUSES Module.register_attribute", () => {
  const src = realMarksSpec.replace(/^(\s*)(@aliases .*)$/m, "$1Module.register_attribute(__MODULE__, :style, accumulate: true)\n$1$2");
  assert.throws(() => parseSpecMarks(src), /Module\.put_attribute\/register_attribute/);
});

test("mark reader REFUSES a single @aliases that is not a literal (`Map.new(...)`)", () => {
  const src = realMarksSpec.replace(/^(\s*)@aliases .*$/m, '$1@aliases Map.new([{"b", "strong"}])');
  assert.throws(() => parseSpecMarks(src), /@aliases is .* not a one-line literal/);
});
