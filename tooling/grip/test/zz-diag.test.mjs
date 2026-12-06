// TEMPORARY diagnostic (removed before merge): prints every frozen-corpus row
// whose screenCommand verdict differs from origin/main's screen.
import { test } from "node:test";
import { readFileSync, writeFileSync, mkdtempSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { screenCommand } from "../screen.mjs";

test("diag: corpus verdict delta vs origin/main", async () => {
  const dir = mkdtempSync(join(tmpdir(), "diag-"));
  for (const f of ["screen.mjs", "provenance.mjs"]) {
    writeFileSync(join(dir, f), execFileSync("git", ["show", `origin/main:tooling/grip/${f}`], { encoding: "utf8", maxBuffer: 1 << 26 }));
  }
  const old = await import(join(dir, "screen.mjs"));
  const corpus = JSON.parse(readFileSync(fileURLToPath(new URL("../fixtures/evidence-corpus.json", import.meta.url)), "utf8"));
  const cmds = [...new Set(corpus.proofs.map((p) => p?.command).filter((c) => typeof c === "string" && c.trim()))];
  for (const c of cmds) {
    const a = old.screenCommand(c), b = screenCommand(c);
    if (a.ok !== b.ok) console.log("DIAGDELTA " + JSON.stringify({ cmd: c, was: a.ok, now: b.ok, why: b.reason }));
  }
});
