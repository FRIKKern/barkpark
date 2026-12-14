#!/usr/bin/env node
// ledger.mjs — the durable half of the grip layer: it stores RE-DERIVATION
// RECIPES, and never values.
//
//   import { admitRecipe, writeLedgerRun, readLedgerRuns, foldLedger } from "./ledger.mjs";
//
// THE ROW HAS NO VALUE FIELD (charter D26):
//
//     { subject, quantity, rerun, derived_level, deps[], observed_at }
//
// `observed_at` means "WHEN THIS RECIPE LAST RAN", never "when this was true".
// The ledger is an index of how to verify fast, never a substitute for
// verification, and a store that holds no truth cannot be mistaken for it.
//
// WHY VALUES CANNOT WORK. A stored fact can go false for a reason that is in
// the content hash of nothing it names (`MemAvailable` moved with BEAM uptime),
// so no invalidation rule can catch it. A writer supplying a `value` key is
// REJECTED (`VALUE-STORED`), never silently dropped.
//
// UNKNOWN FIELDS ARE REJECTED, NOT STRIPPED. A store that strips what it does
// not understand lets the writer believe it stored something; here the answer
// is a named rejection.
//
// ONE IMMUTABLE FILE PER WRITE, FOLDED AT READ TIME. Every write creates one new
// content-addressed file (`wx`) and never opens an existing one, so concurrent
// writers cannot lose each other's rows and git merges the directory clean.
//
// RIVAL-METHOD, NOT CONFLICT. The fold flags two or more DISTINCT `rerun`
// commands for one (subject, quantity): "more than one check exists, re-run
// them and compare what they answer now". That is the product, not a defect.
// It is deliberately not named CONFLICT: adjudicate.mjs's `detectConflicts`
// compares claim VALUES and never reads `rerun`, so it fires on the opposite
// input. This fold fires on `wc -l /abs/path` vs `wc -l rel/path` (agreement)
// and cannot see a 544-vs-999 disagreement at all.
//
// THE HONESTY CHECKS ARE INJECTED, NOT IMPORTED. `admitRecipe(input, { now,
// screen })` takes its clock bound and its safety screen as arguments. Both are
// optional and omitting them admits; the CLI is what closes the opt-in.
//
// NO CLOCK, NO RANDOMNESS (D19). `observed_at` and `run_id` are writer-supplied:
// the workflow host refuses the clock and randomness builtins ("breaks
// resume"), and a clock-free module can be called from any phase. The names of
// those builtins appear nowhere in this file, so ledger.test.mjs checks it with
// a plain grep over the raw source.
//
// node: builtins only, no dependencies, no side effect on import.

import { execFixed } from "./exec.mjs";
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { basename, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

import { deriveLevel, checkCeiling, LEVELS } from "./level.mjs";
// THE FOLD RE-DERIVES ITS OWN KEY, so it needs the minter's grammar. Static and
// cycle-free: mint.mjs imports only binding.mjs, and neither imports back into
// the ledger chain (ledger.test.mjs checks it).
import { quantityPhrase } from "./mint.mjs";

// The self-provenance banner (D78). It prints only when a verb calls it, on
// STDERR: stdout is the verb's answer, and a banner in it would corrupt a
// piped `JSON.parse`.
import { emitProvenance } from "./provenance.mjs";

// THE FOLD'S DEFAULT SCREEN. Static and cycle-free: nothing screen.mjs imports
// reaches back into this module, and its CLI arm is behind a main-guard, so
// importing it runs nothing. See the fold's ARMING note for why the library
// read defaults it on.
import { screenCommand } from "./screen.mjs";

// ── the row ──────────────────────────────────────────────────────────────────

// The COMPLETE set of keys a ledger row may carry. Anything else is rejected
// (UNKNOWN-FIELD), and `value` is rejected by its own name because it is the
// doctrinal one.
export const RECIPE_FIELDS = Object.freeze([
  "subject", "quantity", "rerun", "derived_level", "deps", "observed_at",
]);

// Names a writer reaches for when it is about to store an answer instead of a
// way to get one. Each gets the VALUE-STORED rejection rather than the generic
// UNKNOWN-FIELD, because the message has to say WHY, not just "not a key".
const VALUE_SHAPED_FIELDS = Object.freeze([
  "value", "values", "observed_value", "result", "measurement", "measured", "answer",
]);

// The fold's flag for two rival ways to re-derive one key. Not "CONFLICT":
// see the header.
export const RIVAL_METHOD = "RIVAL-METHOD";

// An instant, not a date and not prose. `observed_at` is load-bearing enough
// that "2026-07-20" or "yesterday" must not pass as one. Offset forms match
// here so that "not an instant at all" and "an instant in the wrong zone" get
// DIFFERENT rejections — see UTC_INSTANT.
const ISO_INSTANT = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})$/;

// Z ONLY. Every ordering on `observed_at` here (the future bound and the fold's
// within-entry sort) is a lexical string comparison, which is only correct for
// same-offset instants: `2026-07-21T02:00:00+02:00` sorts after
// `2026-07-21T01:00:00Z` and is an hour earlier. Normalising an offset would
// need the platform's date parser, which this clock-free module does not use,
// so an offset is rejected at the seam under its own name.
const UTC_INSTANT = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z$/;

// Z alone is not enough: "2026-07-21T00:00:00.001Z" < "2026-07-21T00:00:00Z"
// lexically, because "." sorts below "Z". Padding the fraction to a fixed width
// makes string order the instant order, with no clock and no parser. Input is
// always UTC_INSTANT-shaped when this is called.
function comparableInstant(iso) {
  const seconds = iso.slice(0, 19);            // YYYY-MM-DDTHH:MM:SS, fixed width
  const dot = iso.indexOf(".", 19);
  const fraction = dot === -1 ? "" : iso.slice(dot + 1, -1);
  return `${seconds}.${fraction.padEnd(9, "0").slice(0, 9)}`;
}

// A run id names one production of rows. It goes in a filename, so it may not
// carry a separator or anything a shell or a path would reinterpret.
const RUN_ID = /^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/;

function reject(reason, message, extra = {}) {
  return { reason, message: `${reason}: ${message}`, ...extra };
}

// admitRecipe(input, { now, screen }) → { ok: true, recipe } | { ok: false, rejections }
//
// Rejections ACCUMULATE: a writer fixing a row sees everything wrong with it in
// one pass.
//
// Shape checks cannot catch a forgery, because a forgery is perfectly shaped.
// The two options ask whether a row could be HONEST:
//
//   now    — an ISO-8601 UTC instant the caller vouches for as "no later than
//            right now". A row observed after it is rejected.
//   screen — a predicate over the `rerun` command, for refusing commands that
//            must never become recipes (a recipe is something agents re-run
//            cheaply and often).
//
// BOTH ARE OPTIONAL, AND THAT IS A REAL LIMITATION: omitting them admits, so on
// its own this is an opt-in bound. The reasons:
//
//   - `now` is not read from a clock because this module owns none (D19). That
//     also keeps the suite deterministic.
//   - `screen` is injected so the durable store does not move when the safety
//     vocabulary does; screen.mjs is a policy module meant to change.
//
// The opt-in is closed at the CLI, which reads `date -u` for every write and
// wires the screen beside it. This is the mechanism; the CLI is the enforcement.
export function admitRecipe(input = {}, options = {}) {
  const rejections = [];

  // The bounds are validated BEFORE the row: a malformed bound would silently
  // disable its check, so a broken `now` or a non-function `screen` is told so
  // rather than getting an admission that looks screened and is not.
  const { now, screen } = options ?? {};
  const boundNow = typeof now === "string" ? now.trim() : now;
  const hasNow = boundNow !== undefined && boundNow !== null;
  if (hasNow && (typeof boundNow !== "string" || !UTC_INSTANT.test(boundNow))) {
    rejections.push(reject(
      "BAD-OPTION",
      `\`now\` must be an ISO-8601 UTC instant ending in Z (got ${JSON.stringify(now)}). It is compared to observed_at as a plain string, so a value in any other shape would not bound anything — and a bound that silently stops bounding is worse than no bound at all.`,
      { option: "now" },
    ));
  }
  const hasScreen = screen !== undefined && screen !== null;
  if (hasScreen && typeof screen !== "function") {
    rejections.push(reject(
      "BAD-OPTION",
      `\`screen\` must be a function (rerun) => true | false | { ok } (got ${typeof screen}). A non-function screen would admit every command while looking screened.`,
      { option: "screen" },
    ));
  }

  if (input === null || typeof input !== "object" || Array.isArray(input)) {
    rejections.push(reject("NOT-A-ROW", "a ledger row must be a plain object"));
    return { ok: false, rejections };
  }

  // (a) NO VALUES. Checked FIRST so the doctrinal rejection is the first thing
  // a writer reads.
  for (const field of VALUE_SHAPED_FIELDS) {
    if (Object.hasOwn(input, field)) {
      rejections.push(reject(
        "VALUE-STORED",
        `the row carries ${JSON.stringify(field)} — a ledger row stores a RECIPE for re-deriving a fact, never the fact. A stored value goes stale for reasons that are not in the row (MemAvailable went false because BEAM uptime moved, and uptime is in no content hash of anything the row names), so no invalidation rule can catch it. Put the command in \`rerun\` and re-run it.`,
        { field },
      ));
    }
  }

  // (b) Unknown fields are REJECTED, never stripped.
  for (const field of Object.keys(input)) {
    if (RECIPE_FIELDS.includes(field) || VALUE_SHAPED_FIELDS.includes(field)) continue;
    rejections.push(reject(
      "UNKNOWN-FIELD",
      `${JSON.stringify(field)} is not a ledger row field (${RECIPE_FIELDS.join(", ")}). Unknown keys are rejected rather than dropped: a store that silently discards what it does not understand lets a writer believe it recorded something it did not.`,
      { field },
    ));
  }

  const { subject, quantity, rerun, derived_level, deps, observed_at } = input;

  if (typeof subject !== "string" || subject.trim() === "") {
    rejections.push(reject("MISSING-SUBJECT", "a row must name what it is about — the subject is half the conflict key"));
  }
  if (typeof quantity !== "string" || quantity.trim() === "") {
    rejections.push(reject("MISSING-QUANTITY", "a row must name WHICH property of the subject the recipe re-derives — the quantity is the other half of the conflict key"));
  }

  // (c) A recipe without a command is not a recipe. D3 (no rerun ⇒ demote,
  // never reject) governs FACTS, where the prose still carries something; a
  // ledger row is nothing but the recipe, so here it rejects (D20).
  if (typeof rerun !== "string" || rerun.trim() === "") {
    rejections.push(reject(
      "MISSING-RERUN",
      "a ledger row IS the re-derivation recipe — with no `rerun` command there is nothing to index, and what remains is an assertion with a timestamp, which is exactly what this store must be unable to hold",
    ));
  }

  // (d) derived_level is DERIVED — from the rerun command alone. A supplied
  // value is a claim, and the derivation is its ceiling (D2).
  let level = null;
  if (typeof rerun === "string" && rerun.trim() !== "") {
    const derived = deriveLevel(rerun, { observedAt: observed_at });
    level = derived;
    if (derived_level !== undefined) {
      const ceiling = checkCeiling(derived_level, derived);
      if (!ceiling.ok) {
        rejections.push(ceiling);
      } else if (LEVELS[derived_level] > LEVELS[derived]) {
        level = derived_level; // an honest under-claim is kept
      }
    }
  } else if (derived_level !== undefined && LEVELS[derived_level] === undefined) {
    rejections.push(reject("UNKNOWN-LEVEL", `${JSON.stringify(derived_level)} is not on the ladder ${Object.keys(LEVELS).join(" ")}`));
  }

  // (e) deps[] — R2. May be empty (a recipe genuinely reading nothing else is
  // honest); may not be absent-by-accident-of-type or hold non-strings.
  let depList = [];
  if (deps === undefined) {
    depList = [];
  } else if (!Array.isArray(deps) || deps.some((d) => typeof d !== "string" || d.trim() === "")) {
    rejections.push(reject("BAD-DEPS", "deps must be an array of non-empty subject strings this recipe reads through (R2) — an empty array is fine, a malformed one is not"));
  } else {
    depList = deps.map((d) => d.trim());
  }

  // (f) observed_at — REQUIRED, writer-supplied. This module owns no clock.
  if (typeof observed_at !== "string" || observed_at.trim() === "") {
    rejections.push(reject(
      "MISSING-OBSERVED-AT",
      "observed_at is required and must be supplied by the writer — this module reads no clock at all (D19: the workflow host refuses the clock builtins outright, because they break resume). It records WHEN THIS RECIPE LAST RAN, never when the fact was true.",
    ));
  } else if (!ISO_INSTANT.test(observed_at.trim())) {
    rejections.push(reject(
      "BAD-OBSERVED-AT",
      `${JSON.stringify(observed_at)} is not an ISO-8601 instant (YYYY-MM-DDTHH:MM:SS[.sss](Z|±HH:MM)) — a date or a phrase cannot order two runs of the same recipe`,
    ));
  } else if (!UTC_INSTANT.test(observed_at.trim())) {
    // (g) Z-ONLY. An instant, but not one this module can order. See
    // UTC_INSTANT: every comparison here is lexical, and lexical ordering of
    // mixed offsets is wrong in both directions at once.
    rejections.push(reject(
      "OFFSET-OBSERVED-AT",
      `${JSON.stringify(observed_at)} carries a UTC offset — observed_at must be expressed in UTC and end in Z. Instants are compared as plain strings here, and lexical order is only true order at one offset: "2026-07-21T02:00:00+02:00" sorts after "2026-07-21T01:00:00Z" while being an hour EARLIER. Convert to UTC at the writer (\`date -u +%Y-%m-%dT%H:%M:%SZ\`).`,
    ));
  } else if (
    hasNow && typeof boundNow === "string" && UTC_INSTANT.test(boundNow)
    && comparableInstant(observed_at.trim()) > comparableInstant(boundNow)
  ) {
    // (h) THE FUTURE BOUND. Both sides are Z-form and width-normalised, so the
    // string comparison is the instant comparison. A recipe cannot have last
    // run later than now: a future observed_at means the row was composed
    // rather than observed.
    rejections.push(reject(
      "FUTURE-OBSERVED-AT",
      `observed_at ${JSON.stringify(observed_at.trim())} is later than the supplied now (${JSON.stringify(boundNow)}). observed_at means WHEN THIS RECIPE LAST RAN, and a run cannot have happened yet — a future instant is the signature of a row that was composed rather than observed.`,
      { observed_at: observed_at.trim(), now: boundNow },
    ));
  }

  // (i) THE SAFETY SCREEN, injected. Runs only on a command that exists, so a
  // MISSING-RERUN row does not also collect a screen verdict. A recipe is a
  // standing invitation to re-run something, so `systemctl stop …` or
  // `rm -rf …` must never become one.
  //
  // Screen contract (tolerant on purpose, so a caller may pass the simplest
  // thing that expresses a refusal):
  //     true | { ok: true }            → allowed
  //     false | { ok: false, … } | str → refused; `reason`/`message`/the string is the reason
  if (hasScreen && typeof screen === "function" && typeof rerun === "string" && rerun.trim() !== "") {
    let verdict;
    let threw = null;
    try {
      verdict = screen(rerun.trim());
    } catch (err) {
      threw = err;
    }
    if (threw !== null) {
      // A screen that blew up has screened NOTHING. Admitting here would turn
      // any bug in the safety layer into an open door, silently.
      rejections.push(reject(
        "SCREEN-FAILED",
        `the injected screen threw on this command (${threw?.message ?? String(threw)}) — it therefore refused nothing and allowed nothing, so the row is not admitted. A safety check that fails open is not a safety check.`,
      ));
    } else if (verdict !== null && typeof verdict === "object" && typeof verdict.then === "function") {
      // A PROMISE IS A CONTRACT MISMATCH, NOT A REFUSAL. admitRecipe is
      // synchronous (a workflow phase may not await), so a thenable would fail
      // closed below as REFUSED-COMMAND and send whoever wired it hunting an
      // over-aggressive screen. Same verdict, under the right name.
      rejections.push(reject(
        "SCREEN-NOT-SYNC",
        `the injected screen returned a Promise. admitRecipe is synchronous — it cannot await a verdict — so an async screen screens NOTHING and every row would be refused. Pass a synchronous predicate; resolve any async work before calling.`,
      ));
    } else {
      const allowed = verdict === true || (verdict !== null && typeof verdict === "object" && verdict.ok === true);
      if (!allowed) {
        // Both `reason` (screen.mjs's key) and `message` are read, so the
        // screen's own diagnosis reaches the rejection instead of a generic
        // fallback.
        const why = typeof verdict === "string"
          ? verdict
          : (verdict !== null && typeof verdict === "object"
            ? (typeof verdict.reason === "string" ? verdict.reason
              : typeof verdict.message === "string" ? verdict.message
                : "the injected screen refused it")
            : "the injected screen refused it");
        rejections.push(reject(
          "REFUSED-COMMAND",
          `${JSON.stringify(rerun.trim())} was refused by the injected safety screen — ${why}. A ledger row is a standing invitation to re-run this command cheaply and often, so a command that can take something down must never become one.`,
          { rerun: rerun.trim() },
        ));
      }
    }
  }

  if (rejections.length > 0) return { ok: false, rejections };

  // Key order is fixed so that the serialized bytes of an identical row are
  // identical — the file name is a digest of them.
  return {
    ok: true,
    recipe: {
      subject: subject.trim(),
      quantity: quantity.trim(),
      rerun: rerun.trim(),
      derived_level: level,
      deps: depList,
      observed_at: observed_at.trim(),
    },
  };
}

// ── the conflict key ─────────────────────────────────────────────────────────

// (subject, quantity). NUL-joined because neither field may contain it, so no
// pair of distinct rows can collide by concatenation.
//
// Defensive about types on purpose: admitRecipe guarantees strings on the WRITE
// path, but the fold reads bytes off disk that nothing re-admits, so a
// hand-edited or truncated file can present a number here. See usableRow.
export function recipeKey(recipe) {
  const part = (v) => (typeof v === "string" ? v.trim() : "");
  return `${part(recipe?.subject)}\u0000${part(recipe?.quantity)}`;
}

// ── the key is RE-DERIVED, never read from storage ───────────────────────────
//
// `quantity` is minted from the rerun command by mint.mjs's `quantityPhrase`,
// and that grammar moves. Rows on disk are immutable, so a quantity minted by
// an older grammar can never be corrected in place, and keying on it can render
// a line count and a match count as rival ways to answer one question. So the
// fold re-derives the key from the command (as leads.mjs does for the level),
// and the stored value becomes a drift signal (`stored_quantity` +
// `quantity_restated`).
//
// THE FALLBACK IS MARKED, NEVER SILENT. If `quantityPhrase` cannot mint from a
// row's command, the stored value is used, the row carries `quantity_fallback`
// naming why, and `stats.quantity_fallbacks` counts it.
//
// Real rivals still collide: `wc -l F` and `cat F | wc -l` mint the same
// quantity and still flag. The tests hold that control.

// restateQuantity(row) → { quantity, stored_quantity, quantity_restated, quantity_fallback }
//
// `quantity` is what the fold KEYS ON. `quantity_fallback` is null on a normal
// row and a reason string when the re-derivation could not answer.
export function restateQuantity(row) {
  const stored = typeof row?.quantity === "string" ? row.quantity.trim() : "";
  let minted = null;
  let fallback = null;
  try {
    const phrase = quantityPhrase(row?.rerun);
    if (typeof phrase === "string" && phrase.trim() !== "") minted = phrase.trim();
    else fallback = `the mint could not derive a quantity from this command (quantityPhrase returned ${JSON.stringify(phrase)}) — the STORED quantity is the key for this row instead`;
  } catch (err) {
    fallback = `the mint THREW on this command (${err?.message ?? String(err)}) — the STORED quantity is the key for this row instead`;
  }
  if (minted === null) {
    return { quantity: stored, stored_quantity: stored, quantity_restated: false, quantity_fallback: fallback };
  }
  return { quantity: minted, stored_quantity: stored, quantity_restated: stored !== minted, quantity_fallback: null };
}

// restateLevel(row) → { derived_level, stored_level, level_restated, level_fallback }
//
// The stored `derived_level` is a claim made by whichever level.mjs wrote the
// row, so the fold re-derives it once, at the seam; the stored one survives as
// `stored_level`.
export function restateLevel(row) {
  const stored = row?.derived_level ?? null;
  let derived = null;
  let fallback = null;
  try {
    const level = deriveLevel(row?.rerun, { observedAt: row?.observed_at });
    if (typeof level === "string" && level.trim() !== "") derived = level.trim();
    else fallback = `deriveLevel returned ${JSON.stringify(level)} for this command — the STORED level is being reported instead`;
  } catch (err) {
    fallback = `deriveLevel THREW on this command (${err?.message ?? String(err)}) — the STORED level is being reported instead`;
  }
  if (derived === null) {
    return { derived_level: stored, stored_level: stored, level_restated: false, level_fallback: fallback };
  }
  return { derived_level: derived, stored_level: stored, level_restated: stored !== null && stored !== derived, level_fallback: null };
}

// Is this on-disk row usable by the fold?
//
// THE WRITE PATH IS NOT THE READ PATH. admitRecipe gates what this module
// writes, but the fold reads whatever is in the directory (a hand edit, a
// truncated write, a future schema). A non-string key would throw out of
// recipeKey and take down the whole fold; a keyless row would merge with every
// other keyless row. Both land in `unreadable[]`, named, with file and index:
// reported, never skipped, never fatal (D6).
function usableRow(row) {
  if (row === null || typeof row !== "object" || Array.isArray(row)) return "a row must be a plain object";
  if (typeof row.subject !== "string" || row.subject.trim() === "") return "subject must be a non-empty string";
  if (typeof row.quantity !== "string" || row.quantity.trim() === "") return "quantity must be a non-empty string";
  if (typeof row.rerun !== "string" || row.rerun.trim() === "") return "rerun must be a non-empty string — the row IS the recipe";
  return null;
}

export function digest(text) {
  return createHash("sha256").update(text).digest("hex").slice(0, 16);
}

// ── writing: one new immutable file, never an existing one ───────────────────

// The default store. NOT gitignored, deliberately unlike
// tooling/research-coverage/research-ledger.json.
export const DEFAULT_LEDGER_DIR = fileURLToPath(new URL("./ledger/", import.meta.url));

function serialize(runFile) {
  return `${JSON.stringify(runFile, null, 2)}\n`;
}

// writeLedgerRun({ run_id, recipes, dir, now, screen }) → one new file, or a
// named rejection.
//
// `now` and `screen` are forwarded to admitRecipe for every row: this is the
// seam a forged row has to cross to become durable.
//
// The file NAME is `<run_id>-<key>.json`, key a digest of the admitted rows
// (D26). Two writers sharing a run_id but writing different rows cannot
// collide, and a path collision means the bytes are already identical, so the
// idempotent answer is "already recorded".
export function writeLedgerRun({ run_id, recipes, dir = DEFAULT_LEDGER_DIR, now, screen } = {}) {
  if (typeof run_id !== "string" || !RUN_ID.test(run_id)) {
    return { ok: false, rejections: [reject("BAD-RUN-ID", `run_id must match ${RUN_ID} — it is part of a filename, and it is supplied by the caller because this module has no clock and no random source to invent one`)] };
  }
  if (!Array.isArray(recipes) || recipes.length === 0) {
    return { ok: false, rejections: [reject("EMPTY-RUN", "a run file must carry at least one recipe — an empty file is a NULL-READ waiting to be folded as an absence")] };
  }

  const admitted = [];
  const rejections = [];
  recipes.forEach((row, index) => {
    const verdict = admitRecipe(row, { now, screen });
    if (verdict.ok) admitted.push(verdict.recipe);
    else rejections.push(...verdict.rejections.map((r) => ({ ...r, index })));
  });

  // All-or-nothing: a run file that quietly held the rows that happened to
  // pass would be the silent-strip defect at file granularity.
  if (rejections.length > 0) return { ok: false, rejections };

  const body = { run_id, recipes: admitted };
  const bytes = serialize(body);
  const key = digest(bytes);
  const path = join(dir, `${run_id}-${key}.json`);

  mkdirSync(dir, { recursive: true });

  if (existsSync(path)) {
    // Content-addressed, so this is the same bytes by construction. Verify
    // rather than assume, and NEVER open it for writing either way.
    const existing = readFileSync(path, "utf8");
    if (existing === bytes) return { ok: true, path, written: false, reason: "ALREADY-RECORDED", recipes: admitted };
    return { ok: false, rejections: [reject("IMMUTABLE-COLLISION", `${basename(path)} exists with different bytes — ledger files are never modified; nothing was written`)], path };
  }

  try {
    // "wx" — the immutability is enforced by the syscall, not by the check
    // above, which is racy on its own.
    writeFileSync(path, bytes, { encoding: "utf8", flag: "wx" });
  } catch (err) {
    if (err?.code === "EEXIST") {
      const existing = readFileSync(path, "utf8");
      if (existing === bytes) return { ok: true, path, written: false, reason: "ALREADY-RECORDED", recipes: admitted };
      return { ok: false, rejections: [reject("IMMUTABLE-COLLISION", `${basename(path)} appeared with different bytes during the write; nothing was modified`)], path };
    }
    return { ok: false, rejections: [reject("WRITE-FAILED", `${err?.message ?? String(err)}`)], path };
  }

  return { ok: true, path, written: true, recipes: admitted };
}

// ── reading ──────────────────────────────────────────────────────────────────

// THE THREE SHAPES IN THE COMMONS.
//
// `tooling/grip/ledger/` is a shared append-only commons (D118): other epics
// write into it too, and none may delete another's rows. A file is one of:
//
//   NOT-A-RUN      well-formed JSON with no `recipes[]` and no `run_id`: a
//                  foreign note parked here. Not corrupt; reported and counted
//                  so it stays findable.
//   MALFORMED-RUN  claims the run shape and fails it (null, an array, a
//                  scalar, or `recipes` not an array). This one is a defect.
//   a run          `recipes[]` present. A string `run_id` makes it grip-OWNED;
//                  without one it is a FOREIGN `{claim, rerun}` row set.
//
// Both file classes are counted in the fold's output (`stats.not_a_run`,
// `stats.malformed_run`): a class invisible on pass gets quietly emptied.
//
// A file holding one recipe's fields at top level, with no wrapper and no
// `run_id`, stays NOT-A-RUN. Inferring the wrapper would invent its chain of
// custody at read time; the append-only repair is to re-record it through
// `writeLedgerRun`.
const RUN_SHAPES = Object.freeze(["all", "owned", "attested"]);

// isAttestedRun(file, parsed) → boolean
//
// THE WRITE PATH SIGNS ITS OWN OUTPUT, and the signature is the FILENAME:
// `<run_id>-<digest of the exact serialised body>.json`. A file whose name
// reproduces the digest of its own bytes came out of `writeLedgerRun`, so every
// row crossed `admitRecipe`. It is a shape check on the file's own bytes, never
// a pinned list of filenames, so it grows with the store.
export function isAttestedRun(file, parsed) {
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) return false;
  if (typeof parsed.run_id !== "string" || !Array.isArray(parsed.recipes)) return false;
  const keys = Object.keys(parsed).sort();
  if (keys.length !== 2 || keys[0] !== "recipes" || keys[1] !== "run_id") return false;
  return file === `${parsed.run_id}-${digest(serialize({ run_id: parsed.run_id, recipes: parsed.recipes }))}.json`;
}

// readLedgerRuns(dir) → { runs, unreadable, shape }
//
// A file that will not parse is REPORTED, never skipped. D6: an empty or
// failed read may not become an admissible negative claim, and a fold that
// silently drops a corrupt file is a fold that reports a smaller, cleaner,
// wrong world.
//
// Every run carries its own provenance flags — `owned` (grip wrote a run_id)
// and `attested` (the write path signed the filename) — so a caller can scope
// by SHAPE without re-reading the directory or hardcoding a file list.
export function readLedgerRuns(dir = DEFAULT_LEDGER_DIR) {
  const runs = [];
  const unreadable = [];
  const shape = { files: 0, runs: 0, owned: 0, attested: 0, foreign: 0, not_a_run: 0, malformed_run: 0, unparseable: 0 };
  if (!existsSync(dir)) return { runs, unreadable, shape };

  const files = readdirSync(dir)
    .filter((f) => f.endsWith(".json"))
    .sort(); // deterministic: never readdir order

  for (const file of files) {
    shape.files += 1;
    const path = join(dir, file);
    let parsed;
    try {
      parsed = JSON.parse(readFileSync(path, "utf8"));
    } catch (err) {
      shape.unparseable += 1;
      unreadable.push({ file, reason: "UNPARSEABLE", scope: "file", message: `UNPARSEABLE: ${file} — ${err?.message ?? String(err)}` });
      continue;
    }
    const isObject = parsed !== null && typeof parsed === "object" && !Array.isArray(parsed);
    // CLAIMS the run shape = carries `run_id` or `recipes` at all. A document
    // carrying NEITHER never claimed to be a run and is not a defect report.
    const claimsRun = isObject && ("run_id" in parsed || "recipes" in parsed);
    if (!isObject || claimsRun) {
      if (!isObject || !Array.isArray(parsed.recipes)) {
        shape.malformed_run += 1;
        unreadable.push({ file, reason: "MALFORMED-RUN", scope: "file", message: `MALFORMED-RUN: ${file} claims the run shape and fails it — recipes must be an array` });
        continue;
      }
    } else {
      shape.not_a_run += 1;
      unreadable.push({ file, reason: "NOT-A-RUN", scope: "file", message: `NOT-A-RUN: ${file} has no recipes[] and no run_id — it never claimed to be a run. A foreign document in the shared commons, REPORTED so it stays findable, and not folded` });
      continue;
    }
    const owned = typeof parsed.run_id === "string";
    const attested = isAttestedRun(file, parsed);
    shape.runs += 1;
    if (owned) shape.owned += 1; else shape.foreign += 1;
    if (attested) shape.attested += 1;
    runs.push({ file, run_id: owned ? parsed.run_id : null, owned, attested, recipes: parsed.recipes });
  }
  return { runs, unreadable, shape };
}

// inScope(run, scope) — the ONE shape predicate every scoped reader shares.
// "owned" is `Array.isArray(recipes) && typeof run_id === "string"`, already
// decided by readLedgerRuns; "attested" adds the write-path signature.
export function inScope(run, scope = "all") {
  if (!RUN_SHAPES.includes(scope)) throw new Error(`unknown ledger scope ${JSON.stringify(scope)} — one of ${RUN_SHAPES.join(", ")}`);
  if (scope === "all") return true;
  if (scope === "owned") return run?.owned === true;
  return run?.attested === true;
}

// ── the fold ─────────────────────────────────────────────────────────────────

// foldLedger(dirOrRuns, { now, screen, scope }) → { entries, rival_methods, unreadable, arming, level_restatements, stats }
//
// Every entry is one (subject, quantity) with EVERY recipe ever written for it.
// Nothing is superseded or deduplicated away, and write order is never
// consulted; there is none.
//
// The quantity half of the key and `derived_level` are RE-DERIVED from the
// command (see above); the stored values ride along as `stored_quantity` /
// `stored_level` with `*_restated` flags and named `*_fallback` markers.
//
// RIVAL-METHOD is two or more DISTINCT `rerun` commands over one key. Read it
// as the product: rival methods that agree are the most valuable rows in the
// store, and this fold has no value field to tell agreement from disagreement
// anyway. The same command recorded twice is corroboration and is not flagged.
//
// The fold COMPOSES admitRecipe on every row, with the same `now` and `screen`
// bounds as the write path, rather than re-deriving any rejection class.
//
// ── ARMING: THE TWO BOUNDS ARE NOT THE SAME KIND OF BOUND ────────────────────
//
// A library fold without a screen and a CLI fold with one give different counts
// over the same store, both exiting normally. So:
//
//   `screen` DEFAULTS ON. screen.mjs is pure and importable, so a library read
//   should not be less screened than the CLI read of the same bytes. A caller
//   who wants the unscreened population says so: `screen: null`.
//
//   `now` STAYS INJECTED (D19). A default clock would make this module read the
//   wall time behind its caller's back. The CLI supplies `date -u`; a library
//   caller who wants the future bound passes one.
//
// The fold REPORTS WHICH BOUNDS WERE IN FORCE, top-level, in `arming`:
//
//   { screen: "screen.mjs" | "caller" | "none" | "invalid", now: <iso> | null }
//
// so a count cannot be mistaken for one taken under different bounds.
//
// `scope` NARROWS WHICH RUNS ARE FOLDED, BY SHAPE, NEVER BY NAME. Default
// "all". "owned" keeps runs grip wrote a `run_id` into; "attested" keeps the
// runs the write path signed (see isAttestedRun). What falls outside is counted
// in stats.out_of_scope_*, and the scope is reported in stats.scope, so a
// narrowed fold cannot read as a whole one.
export function foldLedger(source = DEFAULT_LEDGER_DIR, { now, screen, scope = "all" } = {}) {
  // The screen bound is resolved once, here, never inside admitRecipe (whose
  // contract is "the caller supplies both bounds"). `undefined` means the
  // module default; `null` is the explicit opt-out.
  const screenBound = screen === undefined ? screenCommand : screen;
  const armedScreen = screenBound === screenCommand
    ? "screen.mjs"
    : screenBound === null
      ? "none"
      // A bound that is neither the default, nor null, nor a function is a
      // CONTRACT ERROR: admitRecipe rejects every row BAD-OPTION under it. It
      // must not be reported as "none" — "none" is a population, "invalid" is a
      // broken read — and it must not be reported as a screen either.
      : typeof screenBound === "function" ? "caller" : "invalid";
  const armedNow = typeof now === "string" && now.trim() !== "" ? now.trim() : null;
  const read = Array.isArray(source)
    ? { runs: source, unreadable: [], shape: null }
    : readLedgerRuns(source);
  const allRuns = read.runs;
  const runs = allRuns.filter((run) => inScope(run, scope));
  // File-level reports (UNPARSEABLE / NOT-A-RUN / MALFORMED-RUN) belong to no
  // run, so a scoped fold cannot own them: they are counted out of scope, and
  // their per-class totals stay visible in stats below either way.
  const unreadable = scope === "all" ? read.unreadable : [];
  const outOfScopeRuns = allRuns.length - runs.length;
  const outOfScopeFiles = read.unreadable.length - unreadable.length;

  const byKey = new Map();
  let rowCount = 0;
  // Drift counters. They are STATS, not warnings: a restated key is the fold
  // working, and a FALLBACK is the one number a reader must be able to see
  // without reading every row.
  let restatedQuantities = 0;
  let quantityFallbacks = 0;
  let restatedLevels = 0;
  let levelFallbacks = 0;
  // THE DIRECTION IS THE WHOLE POINT. A restatement that moves a row UP in
  // authority (stored L4, the command re-derives L2) is a conservative author
  // being corrected by the ladder — harmless, and worth naming. A restatement
  // that moves it DOWN (stored L2, the command only supports L4) is the launder
  // this substrate exists to prevent, arriving through the READ path. Counting
  // them together as one number cannot tell those apart, which is why the
  // control asserts on the DOWN count and merely reports the UP one.
  const levelRestatementsUp = [];
  const levelRestatementsDown = [];

  for (const run of runs) {
    run.recipes.forEach((row, index) => {
      const bad = usableRow(row);
      if (bad !== null) {
        // Reported at row granularity, with enough to find it by hand. The
        // fold continues: one rotten row must never cost the other files.
        unreadable.push({
          file: run.file,
          index,
          reason: "MALFORMED-ROW",
          message: `MALFORMED-ROW: ${run.file} row ${index} — ${bad}. The row is NOT folded; every other row is.`,
        });
        return;
      }
      // ── THE READ PATH RE-ADMITS WHAT THE WRITE PATH ADMITTED ──────────────
      // usableRow only keeps the fold from crashing; it rejects no forgery.
      // admitRecipe does, and every rejection it names goes into unreadable[],
      // which drives the fold CLI's nonzero exit. Rejections accumulate; the
      // row is not folded, every other row is.
      const verdict = admitRecipe(row, { now, screen: screenBound });
      if (!verdict.ok) {
        for (const r of verdict.rejections) {
          unreadable.push({
            file: run.file,
            index,
            reason: r.reason,
            message: `${r.reason}: ${run.file} row ${index} — ${r.message} The row is NOT folded; every other row is.`,
          });
        }
        return;
      }
      rowCount += 1;
      // RE-DERIVED, EVERY TIME, FROM THE COMMAND. Never `row.quantity` and
      // never `row.derived_level` — see the restate helpers above for the
      // measured reason.
      const quantity = restateQuantity(row);
      const level = restateLevel(row);
      if (quantity.quantity_restated) restatedQuantities += 1;
      if (quantity.quantity_fallback !== null) quantityFallbacks += 1;
      if (level.level_restated) {
        restatedLevels += 1;
        const from = LEVELS[level.stored_level];
        const to = LEVELS[level.derived_level];
        const moved = { file: run.file, index, subject: row?.subject ?? null, stored_level: level.stored_level, derived_level: level.derived_level, rerun: row?.rerun ?? null };
        // LEVELS is L1:1..L6:6 with L1 the STRONGEST, so a SMALLER number is
        // stronger. An unrankable level (neither on the ladder) is reported as
        // a DOWN restatement rather than swallowed — unknown is not safe.
        if (typeof from === "number" && typeof to === "number" && to < from) levelRestatementsUp.push(moved);
        else levelRestatementsDown.push(moved);
      }
      if (level.level_fallback !== null) levelFallbacks += 1;

      const key = recipeKey({ subject: row?.subject, quantity: quantity.quantity });
      if (!byKey.has(key)) {
        byKey.set(key, {
          key,
          subject: (row?.subject ?? "").trim(),
          quantity: quantity.quantity,
          stored_quantities: [],
          quantity_restated: false,
          recipes: [],
        });
      }
      const entry = byKey.get(key);
      // The stored values that landed on this key, deduped. Two rows whose
      // stored quantities DIFFER can legitimately share a re-derived key (that
      // is the merge direction of the same drift), so the entry keeps the whole
      // set rather than the first one it saw.
      if (!entry.stored_quantities.includes(quantity.stored_quantity)) {
        entry.stored_quantities.push(quantity.stored_quantity);
      }
      if (quantity.quantity_restated) entry.quantity_restated = true;
      // THE PROJECTION IS A NAMED ALLOWLIST (D89). Each recipe is rebuilt from
      // exactly the fields below, never `...row`, so any key the row carried
      // and this list does not (`value` first among them) cannot reach a
      // consumer, even behind the admitRecipe gate. That is why leads can
      // filter entries[] without ever handing back a stored answer.
      entry.recipes.push({
        rerun: row?.rerun ?? null,
        derived_level: level.derived_level,
        stored_level: level.stored_level,
        level_restated: level.level_restated,
        level_fallback: level.level_fallback,
        stored_quantity: quantity.stored_quantity,
        quantity_restated: quantity.quantity_restated,
        quantity_fallback: quantity.quantity_fallback,
        deps: Array.isArray(row?.deps) ? row.deps : [],
        observed_at: row?.observed_at ?? null,
        run_id: run.run_id,
        file: run.file,
      });
    });
  }

  const entries = [...byKey.values()].sort((a, b) => (a.key < b.key ? -1 : a.key > b.key ? 1 : 0));
  const rivalMethods = [];

  for (const entry of entries) {
    // Deterministic ordering inside an entry, by (observed_at, file).
    // Presentation only: it confers no precedence. Normalised through
    // comparableInstant, falling back to raw string order for an off-shape
    // observed_at that is still on disk.
    const sortKey = (v) => {
      const s = String(v);
      return UTC_INSTANT.test(s) ? comparableInstant(s) : s;
    };
    entry.recipes.sort((a, b) => {
      const t = sortKey(a.observed_at).localeCompare(sortKey(b.observed_at));
      return t !== 0 ? t : String(a.file).localeCompare(String(b.file));
    });

    const rivals = [...new Set(entry.recipes.map((r) => String(r.rerun).trim()))];
    entry.distinct_reruns = rivals.length;
    entry.rival_method = rivals.length > 1;

    if (entry.rival_method) {
      const flag = {
        reason: RIVAL_METHOD,
        key: entry.key,
        subject: entry.subject,
        quantity: entry.quantity,
        rivals,
        recipes: entry.recipes,
        message: `${RIVAL_METHOD}: ${rivals.length} independent recipes re-derive ${JSON.stringify(entry.quantity)} of ${JSON.stringify(entry.subject)}. This is a FEATURE of the row, not a defect report — all ${rivals.length} are kept and none wins by arrival order, because there is no write order here. Spend it: run all ${rivals.length} today and compare what they answer NOW.`,
      };
      entry.flag = flag;
      rivalMethods.push(flag);
    }
  }

  return {
    entries,
    rival_methods: rivalMethods,
    unreadable,
    // WHICH BOUNDS WERE IN FORCE, present on every fold: the reading path of
    // every number below it.
    arming: { screen: armedScreen, now: armedNow },
    // The rows whose stored level the re-derivation MOVED, split by direction
    // and carried whole (file, index, subject, both levels, rerun) so a reader
    // can name the row instead of counting it. Reported, never a rejection.
    level_restatements: { up: levelRestatementsUp, down: levelRestatementsDown },
    stats: {
      scope,
      runs: runs.length,
      // What the walk DECLINED, so a narrowed fold can never read as a whole
      // one. Both are 0 at the default scope.
      out_of_scope_runs: outOfScopeRuns,
      out_of_scope_files: outOfScopeFiles,
      // The shape census of the whole directory — present even when the fold
      // itself was scoped, because a class you cannot see on PASS is a class
      // that gets quietly emptied. null when folding an in-memory run array.
      files: read.shape?.files ?? null,
      owned_runs: read.shape?.owned ?? null,
      foreign_runs: read.shape?.foreign ?? null,
      attested_runs: read.shape?.attested ?? null,
      not_a_run: read.shape?.not_a_run ?? null,
      malformed_run: read.shape?.malformed_run ?? null,
      unparseable: read.shape?.unparseable ?? null,
      rows: rowCount,
      subjects: entries.length,
      rival_methods: rivalMethods.length,
      unreadable: unreadable.length,
      // Rows whose STORED key/level disagrees with what the command mints
      // today. Not a defect count — the store is immutable and the grammar
      // moves, so this is the drift the re-derivation exists to absorb.
      quantity_restated: restatedQuantities,
      level_restated: restatedLevels,
      // Split by DIRECTION: `down` is a stored level the command cannot
      // support (the launder, arriving through the read path); `up` is a
      // conservative author corrected by the ladder.
      level_restated_up: levelRestatementsUp.length,
      level_restated_down: levelRestatementsDown.length,
      // Rows where the re-derivation could NOT answer and the stored value was
      // used instead. THIS one is worth reading: it is the only way the fold
      // can be keying on a stale value, and it is never silent.
      quantity_fallbacks: quantityFallbacks,
      level_fallbacks: levelFallbacks,
    },
  };
}

// ── CLI ──────────────────────────────────────────────────────────────────────

// `--selftest` is the D18 obligation: a control must be shown able to FIRE,
// and a control that did NOT fire gets its own outcome class (exit 3) rather
// than being absorbed into a normal pass.
function selftest() {
  const controls = [
    ["a row carrying `value` is rejected VALUE-STORED", () => {
      const v = admitRecipe({ subject: "s", quantity: "q", rerun: "git show origin/main:README.md", observed_at: "2026-07-20T00:00:00Z", value: 42 });
      return !v.ok && v.rejections.some((r) => r.reason === "VALUE-STORED");
    }],
    ["an unknown field is rejected, not stripped", () => {
      const v = admitRecipe({ subject: "s", quantity: "q", rerun: "cat README.md", observed_at: "2026-07-20T00:00:00Z", notes: "hi" });
      return !v.ok && v.rejections.some((r) => r.reason === "UNKNOWN-FIELD");
    }],
    ["a missing observed_at is rejected (the module has no clock to fill it)", () => {
      const v = admitRecipe({ subject: "s", quantity: "q", rerun: "cat README.md" });
      return !v.ok && v.rejections.some((r) => r.reason === "MISSING-OBSERVED-AT");
    }],
    ["an over-claimed derived_level is rejected LEVEL-SKIP", () => {
      const v = admitRecipe({ subject: "s", quantity: "q", rerun: "cat README.md", derived_level: "L1", observed_at: "2026-07-20T00:00:00Z" });
      return !v.ok && v.rejections.some((r) => r.reason === "LEVEL-SKIP");
    }],
    ["a future observed_at is rejected FUTURE-OBSERVED-AT against an injected now", () => {
      // An ssh-shaped row dated 2031: well-shaped, and still a forgery.
      const v = admitRecipe(
        { subject: "bp-crux-parent", quantity: "unit state", rerun: "ssh barkpark_indx@157.180.90.121 systemctl is-active bp-crux-parent", observed_at: "2031-12-31T23:59:59Z" },
        { now: "2026-07-21T00:00:00Z" },
      );
      return !v.ok && v.rejections.some((r) => r.reason === "FUTURE-OBSERVED-AT");
    }],
    ["the same forged row is ADMITTED with no now supplied — the bound is opt-in, and the CLI is what closes it", () => {
      const v = admitRecipe({ subject: "bp-crux-parent", quantity: "unit state", rerun: "ssh barkpark_indx@157.180.90.121 systemctl is-active bp-crux-parent", observed_at: "2031-12-31T23:59:59Z" });
      return v.ok;
    }],
    ["a row a MILLISECOND in the future is rejected too — raw lexical order puts \".001Z\" before \"Z\"", () => {
      const v = admitRecipe(
        { subject: "s", quantity: "q", rerun: "cat README.md", observed_at: "2026-07-21T00:00:00.001Z" },
        { now: "2026-07-21T00:00:00Z" },
      );
      return !v.ok && v.rejections.some((r) => r.reason === "FUTURE-OBSERVED-AT");
    }],
    ["an offset observed_at is rejected OFFSET-OBSERVED-AT (lexical order is only true order at one offset)", () => {
      const v = admitRecipe({ subject: "s", quantity: "q", rerun: "cat README.md", observed_at: "2026-07-21T02:00:00+02:00" });
      return !v.ok && v.rejections.some((r) => r.reason === "OFFSET-OBSERVED-AT");
    }],
    ["an outage-capable command is rejected REFUSED-COMMAND by an injected screen", () => {
      const screen = (cmd) => (/\bsystemctl\s+(stop|restart)\b|\brm\s+-rf\b/.test(cmd) ? { ok: false, message: "it can take something down" } : true);
      const refused = ["systemctl stop bp-crux-parent", "rm -rf /opt/barkpark/releases"].every((rerun) => {
        const v = admitRecipe({ subject: "s", quantity: "q", rerun, observed_at: "2026-07-20T00:00:00Z" }, { screen });
        return !v.ok && v.rejections.some((r) => r.reason === "REFUSED-COMMAND");
      });
      // …and the SAME commands admit with no screen: the rejection is the
      // screen's doing, not some other rule that happened to fire.
      const admittedUnscreened = admitRecipe({ subject: "s", quantity: "q", rerun: "systemctl stop bp-crux-parent", observed_at: "2026-07-20T00:00:00Z" }).ok;
      return refused && admittedUnscreened;
    }],
    ["a screen that THROWS fails closed (SCREEN-FAILED), never open", () => {
      const v = admitRecipe(
        { subject: "s", quantity: "q", rerun: "cat README.md", observed_at: "2026-07-20T00:00:00Z" },
        { screen: () => { throw new Error("boom"); } },
      );
      return !v.ok && v.rejections.some((r) => r.reason === "SCREEN-FAILED");
    }],
    ["an ASYNC screen is diagnosed SCREEN-NOT-SYNC, not reported as a refusal", () => {
      // Fail-closed either way; the point is the diagnosis.
      const v = admitRecipe(
        { subject: "s", quantity: "q", rerun: "cat README.md", observed_at: "2026-07-20T00:00:00Z" },
        { screen: async () => true },
      );
      return !v.ok && v.rejections.some((r) => r.reason === "SCREEN-NOT-SYNC");
    }],
    ["a malformed bound is rejected BAD-OPTION rather than silently not bounding", () => {
      const badNow = admitRecipe({ subject: "s", quantity: "q", rerun: "cat README.md", observed_at: "2026-07-20T00:00:00Z" }, { now: "yesterday" });
      const badScreen = admitRecipe({ subject: "s", quantity: "q", rerun: "cat README.md", observed_at: "2026-07-20T00:00:00Z" }, { screen: "deny-all" });
      return !badNow.ok && badNow.rejections.some((r) => r.reason === "BAD-OPTION" && r.option === "now")
        && !badScreen.ok && badScreen.rejections.some((r) => r.reason === "BAD-OPTION" && r.option === "screen");
    }],
    ["the fold flags two GENUINELY rival methods over one key as RIVAL-METHOD", () => {
      // Both commands mint `wc:-l` — mint.mjs's own stated control for "two
      // different methods, one property". The key is re-derived, so this is a
      // real collision and not two rows agreeing on a stale stored string.
      const runs = [
        { file: "a.json", run_id: "a", recipes: [{ subject: "api/x.ex", quantity: "line count", rerun: "wc -l api/x.ex", derived_level: "L3", deps: [], observed_at: "2026-07-20T00:00:00Z" }] },
        { file: "b.json", run_id: "b", recipes: [{ subject: "api/x.ex", quantity: "line count", rerun: "cat api/x.ex | wc -l", derived_level: "L3", deps: [], observed_at: "2026-07-20T00:00:01Z" }] },
      ];
      const folded = foldLedger(runs);
      return folded.rival_methods.length === 1 && folded.rival_methods[0].reason === "RIVAL-METHOD";
    }],
    ["…and two rows that only SHARE A STORED QUANTITY are no longer rivals — the key is re-derived", () => {
      // Both rows store `git:show` (an older mint grammar), so on disk they
      // share a key. A line count is not a rival method of a match count.
      const runs = [
        { file: "a.json", run_id: "a", recipes: [{ subject: "internal/cli/tasks_next_cmd.go", quantity: "git:show", rerun: "git show origin/main:internal/cli/tasks_next_cmd.go | wc -l", derived_level: "L2", deps: [], observed_at: "2026-07-20T00:00:00Z" }] },
        { file: "b.json", run_id: "b", recipes: [{ subject: "internal/cli/tasks_next_cmd.go", quantity: "git:show", rerun: "git show origin/main:internal/cli/tasks_next_cmd.go | grep -c 'needs_worktree'", derived_level: "L2", deps: [], observed_at: "2026-07-20T00:00:01Z" }] },
      ];
      const folded = foldLedger(runs);
      return folded.rival_methods.length === 0 && folded.entries.length === 2
        && folded.stats.quantity_restated === 2 && folded.stats.quantity_fallbacks === 0;
    }],
    ["a row whose command mints NO quantity falls back to the stored one and is MARKED, never silently", () => {
      // `screen: null` — the EXPLICIT unscreened read. `&&` is not a command at
      // all, so the default screen refuses it and the row never reaches the
      // restatement this control is about. Naming the opt-out keeps the control
      // measuring the fallback rather than the admission.
      const folded = foldLedger([
        { file: "a.json", run_id: "a", recipes: [{ subject: "s", quantity: "hand-written quantity", rerun: "&&", derived_level: "L6", deps: [], observed_at: "2026-07-20T00:00:00Z" }] },
      ], { screen: null });
      const recipe = folded.entries[0]?.recipes?.[0];
      return folded.entries[0]?.quantity === "hand-written quantity"
        && folded.stats.quantity_fallbacks === 1
        && typeof recipe?.quantity_fallback === "string"
        && recipe.quantity_fallback.includes("STORED quantity");
    }],
    ["the fold re-derives derived_level too — a stale stored level is restated, not trusted", () => {
      // `screen: null` for the same reason as the control above: the L1 command
      // that makes this control meaningful (it reaches a running system) is
      // exactly the shape the screen's host bound refuses, so the screened read
      // would never reach the restatement.
      const folded = foldLedger([
        { file: "a.json", run_id: "a", recipes: [{ subject: "s", quantity: "q", rerun: "curl -s https://api.barkpark.cloud/api/schemas", derived_level: "L3", deps: [], observed_at: "2026-07-20T00:00:00Z" }] },
      ], { screen: null });
      const recipe = folded.entries[0]?.recipes?.[0];
      return recipe?.stored_level === "L3" && recipe?.derived_level === "L1" && recipe?.level_restated === true;
    }],
    // THE ARMING CONTROL (D18): the same rows folded by default and through the
    // explicit opt-out must give different row counts and say so in `arming`.
    // If the default screen is removed the two converge and this goes SILENT.
    ["the library fold DEFAULTS the screen on, the opt-out is explicit, and `arming` names which was in force", () => {
      const rows = [
        { file: "a.json", run_id: "a", recipes: [
          { subject: "s", quantity: "q", rerun: "wc -l tooling/grip/ledger.mjs", derived_level: "L3", deps: [], observed_at: "2026-07-20T00:00:00Z" },
          { subject: "t", quantity: "q", rerun: "rm -rf /opt/barkpark/releases", derived_level: "L6", deps: [], observed_at: "2026-07-20T00:00:00Z" },
        ] },
      ];
      const screened = foldLedger(rows);
      const unscreened = foldLedger(rows, { screen: null });
      return screened.arming.screen === "screen.mjs" && screened.arming.now === null
        && unscreened.arming.screen === "none"
        && screened.stats.rows === 1 && unscreened.stats.rows === 2
        && screened.unreadable.length === 1 && screened.unreadable[0].reason === "REFUSED-COMMAND"
        && unscreened.unreadable.length === 0;
    }],
    ["a rotten on-disk row is reported, and does not take the fold down with it", () => {
      const folded = foldLedger([
        { file: "good.json", run_id: "g", recipes: [{ subject: "s", quantity: "q", rerun: "cat a", derived_level: "L3", deps: [], observed_at: "2026-07-20T00:00:00Z" }] },
        { file: "rot.json", run_id: "r", recipes: [{ subject: 42, quantity: "q", rerun: "cat a" }, null] },
      ]);
      return folded.entries.length === 1 && folded.unreadable.length === 2
        && folded.unreadable.every((u) => u.reason === "MALFORMED-ROW");
    }],
    ["an honest row is ADMITTED (the control does not just say no to everything)", () => {
      const v = admitRecipe({ subject: "api/lib/x.ex", quantity: "line count", rerun: "wc -l api/lib/x.ex", deps: [], observed_at: "2026-07-20T00:00:00Z" });
      return v.ok && !Object.hasOwn(v.recipe, "value");
    }],
    ["an honest row is STILL admitted with BOTH bounds armed — the new classes reject forgeries, not work", () => {
      const v = admitRecipe(
        { subject: "api/lib/x.ex", quantity: "line count", rerun: "wc -l api/lib/x.ex", deps: [], observed_at: "2026-07-20T00:00:00Z" },
        { now: "2026-07-21T00:00:00Z", screen: (cmd) => !/\brm\s+-rf\b/.test(cmd) },
      );
      return v.ok && v.recipe.observed_at === "2026-07-20T00:00:00Z";
    }],
  ];

  let fired = 0;
  for (const [name, fn] of controls) {
    let ok = false;
    try { ok = fn() === true; } catch { ok = false; }
    process.stdout.write(`${ok ? "fired " : "SILENT"}  ${name}\n`);
    if (ok) fired += 1;
  }
  if (fired === controls.length) {
    process.stdout.write(`\nselftest: ${fired}/${controls.length} controls fired\n`);
    return 0;
  }
  process.stdout.write(`\nCONTROL DID NOT BEHAVE AS A CONTROL — ${controls.length - fired} of ${controls.length} stayed silent\n`);
  return 3;
}

// ── the write verb ───────────────────────────────────────────────────────────

// THE CLOCK IS THE SHELL'S, AND IT IS READ HERE AND NOWHERE ELSE.
//
// The library reads no clock (D19), so the CLI reads `date -u` and supplies
// both `now` and `observed_at` from one reading. Forging a timestamp then takes
// editing this file, not a payload.
//
// CEILING (D4): a forger who controls the caller controls the bound. This stops
// accidents, staleness and sloppiness, not a determined forger.
function shellNow() {
  return execFixed("date", ["-u", "+%Y-%m-%dT%H:%M:%SZ"], { encoding: "utf8" }).trim();
}

// RUN_ID is a filename fragment and rejects `:` — so the raw `date -u` string
// CANNOT be a run_id, and a naive `run_id: now` write fails BAD-RUN-ID. The
// sanitisation is load-bearing, and test/mint.test.mjs proves the raw form is
// refused so it cannot be quietly dropped later.
export function mintRunId(utcInstant) {
  return `grip-${String(utcInstant ?? "").trim().replace(/[-:]/g, "")}`;
}

// ONE loader for both facts-taking verbs. `prescreen` exists to tell a writer
// what `write` will do, so a second loader that disagreed on what a facts file
// IS would make the rehearsal answer a different question than the run.
function loadFacts(factsPath, usage) {
  if (!factsPath) {
    process.stderr.write(`ledger: ${usage}\n`);
    return { ok: false, code: 2 };
  }
  const resolved = resolve(factsPath);
  let parsed;
  try {
    parsed = JSON.parse(readFileSync(resolved, "utf8"));
  } catch (err) {
    process.stderr.write(`ledger: ${resolved} is not readable JSON — ${err?.message ?? String(err)}\n`);
    return { ok: false, code: 2 };
  }
  // Both shapes, matching cli.mjs's loader exactly — a bare array or {facts}.
  const facts = Array.isArray(parsed) ? parsed : Array.isArray(parsed?.facts) ? parsed.facts : null;
  if (facts === null) {
    process.stderr.write(`ledger: ${resolved} must be a JSON array of facts, or an object with a "facts" array\n`);
    return { ok: false, code: 2 };
  }
  return { ok: true, facts, resolved };
}

async function writeCommand(rest) {
  const [factsPath, dirArg] = rest;
  const loaded = loadFacts(factsPath, "write needs a facts file — node ledger.mjs write <facts.json> [dir]");
  if (!loaded.ok) return loaded.code;
  const facts = loaded.facts;

  const now = shellNow();
  const { mintAll } = await import("./mint.mjs");
  // Imported in this CLI branch and handed to the library as an option.
  const { screenCommand: screen } = await import("./screen.mjs");

  const { recipes, skipped, yield: mintYield } = mintAll(facts, { observed_at: now });
  const dir = dirArg ? resolve(dirArg) : DEFAULT_LEDGER_DIR;

  process.stdout.write(`ledger write — now ${now} (read from \`date -u\`, never from the input)\n`);
  process.stdout.write(`  facts read           ${mintYield.facts}\n`);
  process.stdout.write(`  minted               ${mintYield.rerun_bearing}\n`);
  process.stdout.write(`  subject from PATH    ${mintYield.path_token} (${mintYield.path_token_pct}% of minted) ← the coverage number\n`);
  process.stdout.write(`  subject from cmd:    ${mintYield.fallback} (${mintYield.fallback_pct}% of minted) ← a FLOOR, not coverage; never add these together and call it yield\n`);
  process.stdout.write(`  distinct subjects    ${mintYield.distinct_subjects}\n`);
  for (const s of skipped) process.stdout.write(`  skipped[${s.index}]         ${s.reason}\n`);

  if (recipes.length === 0) {
    process.stderr.write("ledger: nothing mintable — no fact carried a rerun command\n");
    return 1;
  }

  const run_id = mintRunId(now);
  const result = writeLedgerRun({ run_id, recipes, dir, now, screen });
  if (!result.ok) {
    const byClass = new Map();
    for (const r of result.rejections) byClass.set(r.reason, (byClass.get(r.reason) ?? 0) + 1);
    process.stderr.write(`\nREJECTED — nothing was written (all-or-nothing: a file holding only the rows that happened to pass IS the silent-strip defect at file granularity)\n`);
    for (const [reason, count] of byClass) process.stderr.write(`  ${reason} x${count}\n`);
    for (const r of result.rejections.slice(0, 10)) process.stderr.write(`  row ${r.index}: ${r.message}\n`);
    return 1;
  }
  process.stdout.write(`\n${result.written ? "wrote" : "already recorded"}  ${result.path}\n`);
  process.stdout.write(`  run_id ${run_id} — sanitised from the \`date -u\` stamp; the raw form carries colons and RUN_ID rejects it\n`);
  process.stdout.write(`  ${result.recipes.length} rows admitted, 0 rejected\n`);
  return 0;
}

// ── the prescreen verb ───────────────────────────────────────────────────────

// `write` is all-or-nothing, which is correct but not learnable (charter D64).
// `prescreen` is the rehearsal: a per-row verdict, and it WRITES NOTHING (no
// run file, no directory, no mkdir).
//
// THE VERDICT KEY IS `.ok`, NOT `.safe`. screenCommand returns `{ ok, reason }`;
// reading `.safe` gets `undefined` and scores every row refused while the
// reason string says "admitted". test/leads.test.mjs pins the shape.
async function prescreenCommand(rest) {
  const [factsPath] = rest;
  const loaded = loadFacts(factsPath, "prescreen needs a facts file — node ledger.mjs prescreen <facts.json>");
  if (!loaded.ok) return loaded.code;

  const { mintAll } = await import("./mint.mjs");
  const { screenCommand } = await import("./screen.mjs");

  // The clock is read for the same reason `write` reads it — so the rehearsal
  // mints exactly what the run would mint. Nothing is stored either way.
  const now = shellNow();
  const { recipes, skipped, yield: mintYield } = mintAll(loaded.facts, { observed_at: now });

  const verdicts = recipes.map((recipe, index) => {
    const screened = screenCommand(recipe.rerun);
    // `.ok` — see the note above. Never `.safe`.
    return { index, subject: recipe.subject, rerun: recipe.rerun, ok: screened.ok === true, reason: screened.reason };
  });
  const refused = verdicts.filter((v) => !v.ok);

  process.stdout.write(`ledger prescreen — ${loaded.resolved}\n`);
  process.stdout.write("  WRITES NOTHING: this is a rehearsal of `write`, not a partial write (charter D64)\n\n");
  process.stdout.write(`  facts read       ${mintYield.facts}\n`);
  process.stdout.write(`  mintable         ${mintYield.rerun_bearing}\n`);
  process.stdout.write(`  screen admits    ${verdicts.length - refused.length}\n`);
  process.stdout.write(`  screen refuses   ${refused.length}\n`);
  for (const s of skipped) process.stdout.write(`  unmintable[${s.index}]   ${s.reason} — this row never reaches the screen\n`);

  if (verdicts.length > 0) {
    process.stdout.write("\n");
    for (const v of verdicts) {
      process.stdout.write(`  ${v.ok ? "ADMIT " : "REFUSE"} [${v.index}] ${v.subject}\n`);
      process.stdout.write(`         $ ${v.rerun}\n`);
      process.stdout.write(`         ${v.reason}\n`);
    }
  }

  if (mintYield.rerun_bearing === 0) {
    process.stdout.write("\n  nothing mintable — no fact carried a rerun command, so `write` would refuse this file outright\n");
    return 1;
  }
  if (refused.length > 0) {
    process.stdout.write(`\n  \`write\` WOULD REFUSE THIS FILE and store nothing: ${refused.length} of ${verdicts.length} rows are refused,\n`);
    process.stdout.write("  and the write is all-or-nothing on purpose. Fix or drop those rows, then re-run prescreen.\n");
    return 1;
  }
  process.stdout.write(`\n  all ${verdicts.length} rows pass the screen — \`write\` would store one run file. Nothing was stored by this run.\n`);
  return 0;
}

// ── the leads verb ───────────────────────────────────────────────────────────

// `provenance` is the object `emitProvenance` already measured for the stderr
// banner in `main`, handed down so the banner and the `--json` field describe
// the same reading. A caller that passes nothing gets `null` ("unmeasured").
async function leadsCommand(rest, provenance = null) {
  const args = [...rest];
  const takeFlag = (name) => {
    const i = args.indexOf(name);
    if (i < 0) return null;
    const value = args[i + 1];
    args.splice(i, value === undefined ? 1 : 2);
    return value ?? null;
  };
  const asJson = args.includes("--json");
  // Widens the haystack from the SUBJECT to subject+rerun. A boolean flag, so
  // it needs no takeFlag; the query filter below drops it with the others.
  const withCmd = args.includes("--cmd");
  const censusPath = takeFlag("--census");
  const dirArg = takeFlag("--dir");
  const query = args.filter((a) => !a.startsWith("--")).join(" ").trim();

  if (query === "") {
    process.stderr.write("ledger: leads needs a substring — node ledger.mjs leads <substring> [--cmd] [--json] [--census <report.json>] [--dir <ledger dir>]\n");
    process.stderr.write("  it matches case-insensitively over the SUBJECT; add --cmd to search the rerun command too\n");
    return 2;
  }

  const { selectLeads, renderLeads, loadCensusIndex } = await import("./leads.mjs");

  let census = null;
  if (censusPath !== null) {
    if (!censusPath) {
      process.stderr.write("ledger: --census needs a path to a `census --json` report\n");
      return 2;
    }
    try {
      census = loadCensusIndex(resolve(censusPath));
    } catch (err) {
      process.stderr.write(`ledger: ${resolve(censusPath)} is not a readable census --json report — ${err?.message ?? String(err)}\n`);
      return 2;
    }
  }

  const folded = foldLedger(dirArg ? resolve(dirArg) : DEFAULT_LEDGER_DIR, await cliBounds());
  const result = selectLeads(folded, query, { census, cmd: withCmd, provenance });
  process.stdout.write(asJson ? `${JSON.stringify(result, null, 2)}\n` : renderLeads(result));
  // An honest empty is an ANSWER, not an error — exit 0. A nonzero here would
  // teach callers to treat "nobody has checked this yet" as a failure.
  return 0;
}

// THE READ-PATH BOUNDS, read from the shell exactly as `write` reads them, and
// shared by fold and leads so a row cannot fold on one verb and be caught on
// the other.
async function cliBounds() {
  const { screenCommand } = await import("./screen.mjs");
  return { now: shellNow(), screen: screenCommand };
}

async function main(argv) {
  // D78: the self-provenance banner, once, on STDERR, before any verb runs.
  // The return is kept: `leads --json` carries the same object as its
  // `provenance` field.
  const provenance = emitProvenance();

  const [cmd = "fold", ...rest] = argv;
  if (cmd === "--selftest" || cmd === "selftest") return selftest();
  if (cmd === "write") return writeCommand(rest);
  if (cmd === "prescreen") return prescreenCommand(rest);
  if (cmd === "leads") return leadsCommand(rest, provenance);
  if (cmd === "fold") {
    const positional = rest.filter((a) => !a.startsWith("--"));
    const scopeArg = rest.find((a) => a.startsWith("--scope="));
    const scope = scopeArg ? scopeArg.slice("--scope=".length) : "all";
    if (!RUN_SHAPES.includes(scope)) {
      process.stderr.write(`ledger: unknown --scope ${JSON.stringify(scope)} — one of ${RUN_SHAPES.join(", ")}\n`);
      return 2;
    }
    const dir = positional[0] ? resolve(positional[0]) : DEFAULT_LEDGER_DIR;
    const folded = foldLedger(dir, { ...(await cliBounds()), scope });
    process.stdout.write(`${JSON.stringify(folded, null, 2)}\n`);
    // The SHAPE CENSUS, on stderr (stdout stays pure JSON). Both file classes
    // print on every run, clean included: NOT-A-RUN and MALFORMED-RUN are
    // different facts about the commons.
    const s = folded.stats;
    // The arming rides the same line as the counts: they only mean something
    // under it.
    process.stderr.write(
      `[grip-fold] arming: screen=${folded.arming.screen} now=${folded.arming.now ?? "none"} — ` +
        `every count below is under THOSE bounds\n`,
    );
    process.stderr.write(
      `[grip-fold] scope=${s.scope} — walked ${s.runs} run file(s) / ${s.rows} row(s); ` +
        `store holds ${s.files} file(s): ${s.owned_runs} grip-owned (${s.attested_runs} write-path attested), ` +
        `${s.foreign_runs} foreign run(s), ${s.not_a_run} NOT-A-RUN, ${s.malformed_run} MALFORMED-RUN, ${s.unparseable} UNPARSEABLE; ` +
        `declined by scope: ${s.out_of_scope_runs} run(s) + ${s.out_of_scope_files} file-level report(s)\n`,
    );
    // RIVAL-METHOD is a feature of the data: exit 0. A row admitRecipe refuses
    // lands in `unreadable`, so a forged store folds nonzero.
    return folded.unreadable.length > 0 ? 1 : 0;
  }
  process.stderr.write("usage: node ledger.mjs [leads <substring> | prescreen <facts.json> | write <facts.json> [dir] | fold [dir] | --selftest]\n");
  process.stderr.write("  leads      look up RECIPES by case-insensitive substring over the SUBJECT — never an answer\n");
  process.stderr.write("             [--cmd (search the rerun command too)] [--json] [--census <census --json report>] [--dir <ledger dir>]\n");
  process.stderr.write("  prescreen  rehearse a write: report the per-row screen verdict and store NOTHING\n");
  process.stderr.write("  write      mint {claim,evidence,rerun} facts into recipe rows and store one immutable run file\n");
  process.stderr.write("  fold       read every run file in the store back as one index\n");
  process.stderr.write(`             [--scope=${RUN_SHAPES.join("|")}] — narrow by run SHAPE (default all): "owned" = carries a run_id, "attested" = the write path signed the filename\n`);
  return 2;
}

if (process.argv[1] && resolve(process.argv[1]) === resolve(fileURLToPath(import.meta.url))) {
  // An unhandled rejection is a NAMED failure, never a silent exit.
  // process.exitCode, not process.exit(code): process.exit truncates a
  // not-yet-flushed pipe, so a piped `fold | jq` would get torn JSON. This
  // module keeps no handles open, so the natural exit is immediate.
  main(process.argv.slice(2))
    .then((code) => { process.exitCode = code; })
    .catch((err) => {
      process.stderr.write(`ledger: crashed before any write — ${err?.stack ?? err?.message ?? String(err)}\n`);
      process.exitCode = 2;
    });
}
