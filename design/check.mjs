#!/usr/bin/env node
// design/check.mjs — the W1.2 drift gate. Re-emits every per-surface artifact
// into memory and byte-compares it against what is committed; any divergence is a
// non-zero exit with a per-artifact diff summary. PLUS §6: a cross-surface parity
// assertion that the emitted Go lifecycle literals, the emitted CSS glyph tones,
// and design/tokens.json agree on glyph, colour and the braille frame-set — so a
// GUI (CSS) vs TUI (Go) lifecycle divergence trips the gate.
// Dependency-free (Node built-ins only). Pairs with design/validate.mjs (shape)
// and design/emit.mjs (the single source of the emitted bytes).
import { ARTIFACTS } from "./emit.mjs";
import "./paper-editor-mirror.mjs";
import "./reading-measure.mjs";
import "./derive.mjs";
import { readFileSync, readdirSync } from "node:fs";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import "../api/assets/paper-editor/src/__css_source_graph.mjs";
import "../api/assets/paper-editor/scripts/source-assets.mjs";
import { failed, fail } from "./check/state.mjs";

// ── --selftest: this tripwire's negative half ────────────────────────────────
// This gate ran for its whole life with nothing exercising it, and produced two
// ok-summary defect rows in a single day — one part printing `ok` beside its own
// FAIL lines, then Part B swallowing a TRUE `ok` — each proven only by a
// throwaway harness the builder wrote and threw away. --selftest is the standing
// replacement, in the idiom scripts/check-vendor-freshness.mjs and
// scripts/preview-parity-check.sh already use: it re-invokes THIS file as a
// subprocess with one part's failure path forced, and asserts the ok-summary
// gating in BOTH directions — a part that failed must WITHHOLD its ok, and a part
// that passed must PRINT its ok even when an earlier part failed. The body lives
// in design/check-selftest.mjs so the switch costs this file a dispatch rather
// than an indentation level wrapped around every Part.
if (process.argv.slice(2).includes("--selftest")) {
  const { selftest } = await import("./check-selftest.mjs");
  const ok = await selftest();
  // Drain before exiting. Node does not flush a pending stdout write on
  // process.exit(), so a piped reader can lose the verdict line while the exit
  // code still arrives — write("", cb) calls back only once everything queued
  // ahead of it has gone out. process.exitCode on its own will not do here: every
  // Part below is a top-level statement and would run on regardless.
  await new Promise((r) => process.stdout.write("", r));
  process.exit(ok ? 0 : 1);
}

// ── the Parts ────────────────────────────────────────────────────────────────
// Each Part lives in its own module under design/check/ and runs when imported.
// They are imported one at a time, in this order, AFTER the --selftest switch
// above: a static import would run every Part before that switch is read. The
// fault set and the failure count they share live in design/check/state.mjs.
// The bare imports at the top keep the modules the gate reads loading in the
// same order as before the split.
await import("./check/part-verb-table.mjs");
const partA = await import("./check/part-surface-parity.mjs");
await import("./check/part-lifecycle-parity.mjs");
await import("./check/part-chrome-type-scale.mjs");
await import("./check/part-web-type-ladder.mjs");
await import("./check/part-cloud-lifecycle-parity.mjs");
await import("./check/part-colour-ledger.mjs");
await import("./check/part-derive-evergreen.mjs");
await import("./check/part-theme-blocks.mjs");
await import("./check/part-studio-contrast.mjs");
await import("./check/part-graph-contrast.mjs");
await import("./check/part-fence-predicates.mjs");
await import("./check/part-air-scale.mjs");
await import("./check/part-evidence-band.mjs");
await import("./check/part-section-boundary.mjs");
await import("./check/part-rule-ladder.mjs");
await import("./check/part-motion-ladder.mjs");
await import("./check/part-type-literals.mjs");
await import("./check/part-terminal-space.mjs");
await import("./check/part-pdrender-goldens.mjs");
await import("./check/part-reading-measure.mjs");
const { unattributedSeen } = partA;

// ── every Part module on disk is one this file ran ───────────────────────────
// The import list above is kept by hand, and a module it leaves out never runs:
// a new design/check/part-*.mjs with its hook but no import line left this gate
// PASSING and --selftest green, and nothing named it. So the list is read back
// from this file's own source, the lines design/check-selftest.mjs reads to find
// the hooks, and compared with the directory. A module on disk that is
// not imported reds the gate by name. The other direction, an import with no
// module, needs nothing here: the import itself throws ERR_MODULE_NOT_FOUND,
// naming the file.
{
  const self = fileURLToPath(import.meta.url);
  // Anchored to a whole statement line, so a commented-out import does not count.
  const imported = [...readFileSync(self, "utf8").matchAll(/^(?:const \w+ = )?await import\("\.\/check\/(part-[a-z0-9-]+\.mjs)"\);$/gm)].map((m) => m[1]);
  for (const f of readdirSync(join(dirname(self), "check")).filter((f) => /^part-.*\.mjs$/.test(f) && !imported.includes(f)).sort()) {
    fail(`  design/check.mjs FAIL: design/check/${f} is a Part module this file never imports, so it never ran — add its import line above, in run order.`);
  }
}

// ── verdict ──────────────────────────────────────────────────────────────────
if (failed) {
  console.error(unattributedSeen
    ? "\ndesign/check.mjs: FAILED — a generated region holds content design/emit.mjs never wrote (or a surface has drifted from design/tokens.json)."
    // Parts B–I are not drift checks (parity, contrast, fence predicates), so
    // naming drift here would send the reader to the wrong file. Say what the
    // gate actually knows: something above failed, and it is labelled.
    : "\ndesign/check.mjs: FAILED — see the labelled failure(s) above.");
  process.exit(1);
}
console.log(`\ndesign/check.mjs: PASS — ${ARTIFACTS.length} surfaces in lockstep + §6 lifecycle parity holds, every generated region attributed to design/emit.mjs.`);
