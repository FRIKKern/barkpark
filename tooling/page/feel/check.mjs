#!/usr/bin/env node
// check.mjs — runs every feel law's check over corpus/<id>/*.json (must pass)
// and over plants/<id>.json (must fail). A check that passes its own plant does
// not count. Recorded data only: no browser, no dependencies.
//
//   node tooling/page/feel/check.mjs [--root <dir>]   exit 0 only when all laws hold

import { readFileSync, readdirSync, existsSync } from "node:fs";
import { join, dirname } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { isDeepStrictEqual as same } from "node:util";

const FIELDS = ["id", "statement", "metric", "threshold", "check", "plant", "signer"];

// Nearest-rank percentile over an ascending list (integer math: 0.95 * n can round up).
const pct = (sorted, p) => sorted[Math.max(0, Math.ceil((p * sorted.length) / 100) - 1)];

// An empty recording would pass every check, so it is an error, not a pass.
function list(data, key) {
  if (!Array.isArray(data?.[key]) || data[key].length === 0) throw new Error(`no ${key} recorded`);
  return data[key];
}

// Each check returns the defects it found; [] means the data holds the law.
export const CHECKS = {
  "frames-missed"(data, law) {
    return list(data, "gestures").flatMap((g, i) => {
      const missed = list(g, "events").map((e) => {
        if (!Number.isInteger(e.input_frame) || !Number.isInteger(e.present_frame)) {
          throw new Error(`gesture ${i}: event without integer input_frame/present_frame`);
        }
        return Math.max(0, e.present_frame - e.input_frame - 1);
      });
      missed.sort((a, b) => a - b);
      const p95 = pct(missed, 95), p99 = pct(missed, 99);
      return p95 > law.threshold.p95 || p99 > law.threshold.p99
        ? [`gesture ${g.name ?? i}: missed frames p95=${p95} p99=${p99}`]
        : [];
    });
  },
  "one-undo-step"(data) {
    return list(data, "gestures").flatMap((g, i) => {
      const name = g.name ?? i;
      if (same(g.before, g.after)) return [`gesture ${name}: before equals after, nothing to undo`];
      const out = [];
      if (!same(g.undo, g.before)) out.push(`gesture ${name}: one undo does not return to before`);
      if (!same(g.redo, g.after)) out.push(`gesture ${name}: redo does not return to after`);
      return out;
    });
  },
  "keyboard-twin"(data) {
    const gs = list(data, "gestures");
    const keys = gs.filter((g) => g.input === "keyboard");
    const pointers = gs.filter((g) => g.input === "pointer");
    if (pointers.length === 0) throw new Error("no pointer gestures recorded");
    return pointers
      .filter((p) => !keys.some((k) => same(k.before, p.before) && same(k.after, p.after)))
      .map((p) => `pointer gesture ${p.name}: no keyboard gesture reaches its after state`);
  },
  "replay-lands"(data) {
    return list(data, "replays").flatMap((r, i) =>
      ["area", "z", "rows"]
        .filter((k) => r.recorded?.[k] === undefined || !same(r.recorded[k], r.replayed?.[k]))
        .map((k) => `replay ${r.name ?? i}: ${k} ${JSON.stringify(r.replayed?.[k])} != ${JSON.stringify(r.recorded?.[k])}`)
    );
  },
  "seam-still"(data) {
    return list(data, "transitions").flatMap((t, i) =>
      list(t, "before").flatMap((b) =>
        ["editing", "after"]
          .filter((phase) => {
            const m = list(t, phase).find((x) => x.id === b.id);
            return !m || ["x", "y", "w", "h"].some((k) => m[k] !== b[k]);
          })
          .map((phase) => `transition ${t.name ?? i}: ${b.id} moved on ${phase}`)
      )
    );
  },
};

function run(law, file) {
  try {
    return { defects: CHECKS[law.check](JSON.parse(readFileSync(file, "utf8")), law) };
  } catch (e) {
    return { error: e.message };
  }
}

// One verdict per law: { id, ok, reasons }. A laws-file problem is a verdict too.
export function checkAll(root) {
  let laws;
  try {
    laws = JSON.parse(readFileSync(join(root, "laws.json"), "utf8"));
  } catch (e) {
    return [{ id: "laws.json", ok: false, reasons: [`unreadable: ${e.message}`] }];
  }
  if (!Array.isArray(laws) || laws.length === 0) return [{ id: "laws.json", ok: false, reasons: ["no laws"] }];
  return laws.map((law, n) => {
    const id = law?.id ?? `law #${n}`;
    const reasons = FIELDS.filter((f) => law?.[f] === undefined).map((f) => `missing field ${f}`);
    if (!reasons.length && !CHECKS[law.check]) reasons.push(`unknown check ${law.check}`);
    if (reasons.length) return { id, ok: false, reasons };

    const dir = join(root, "corpus", id);
    const files = existsSync(dir) ? readdirSync(dir).filter((f) => f.endsWith(".json")).sort() : [];
    if (files.length === 0) reasons.push(`no corpus files in corpus/${id}/`);
    for (const f of files) {
      const r = run(law, join(dir, f));
      reasons.push(...(r.error ? [r.error] : r.defects).map((d) => `corpus/${id}/${f}: ${d}`));
    }

    const plant = join(root, "plants", `${id}.json`);
    const r = existsSync(plant) ? run(law, plant) : { error: "missing" };
    // A crash is not a catch: the plant must be readable data the check rejects.
    if (r.error) reasons.push(`plants/${id}.json: ${r.error}`);
    else if (r.defects.length === 0) reasons.push(`plants/${id}.json: check passes its own plant`);
    return { id, ok: reasons.length === 0, reasons };
  });
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const i = process.argv.indexOf("--root");
  const verdicts = checkAll(i > 0 ? process.argv[i + 1] : dirname(fileURLToPath(import.meta.url)));
  for (const v of verdicts) {
    console.log(v.ok ? `ok   ${v.id}` : [`FAIL ${v.id}`, ...v.reasons.map((r) => `     ${r}`)].join("\n"));
  }
  process.exit(verdicts.every((v) => v.ok) ? 0 : 1);
}
