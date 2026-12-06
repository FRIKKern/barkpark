#!/usr/bin/env node
// exec-boundary.test.mjs — "every command grip or pds runs is screened" as a
// CHECK, not a claim.
//
// The rule: in tooling/grip and tooling/pds (test files aside), only exec.mjs
// and exec-fixed.mjs may import node:child_process. exec.mjs's one shell runs
// only after screenForExecution admits the command; exec-fixed.mjs runs a fixed
// program with an argv and never a shell. Any new import of child_process — or
// a `/bin/sh -c` written anywhere else — reds this file.

import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync, readdirSync, statSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { join, relative } from "node:path";

const ROOT = fileURLToPath(new URL("../../../", import.meta.url));
const TREES = ["tooling/grip", "tooling/pds"];
const ALLOWED = new Set(["tooling/grip/exec.mjs", "tooling/grip/exec-fixed.mjs"]);
const CHILD_PROCESS = /(from\s+["'](node:)?child_process["'])|(import\(\s*["'](node:)?child_process["']\s*\))|(require\(\s*["'](node:)?child_process["']\s*\))/;

function modules(dir) {
  const out = [];
  for (const name of readdirSync(dir)) {
    const path = join(dir, name);
    if (statSync(path).isDirectory()) {
      // test/ spawns by design; fixtures/ is data; ledger/ holds frozen
      // one-off probe scripts kept as EVIDENCE — never imported, never run by
      // grip or pds.
      if (name === "test" || name === "node_modules" || name === "fixtures" || name === "ledger") continue;
      out.push(...modules(path));
    } else if (/\.(mjs|js|cjs)$/.test(name) && !/\.test\.(mjs|js|cjs)$/.test(name)) {
      out.push(path);
    }
  }
  return out;
}

const files = TREES.flatMap((t) => modules(join(ROOT, t))).map((p) => relative(ROOT, p));
// Code only: comments often QUOTE a shell call to explain it.
const code = (f) => readFileSync(join(ROOT, f), "utf8").split("\n").filter((l) => !/^\s*(\/\/|\*|\/\*)/.test(l)).join("\n");

test("the scan reads both trees (a scan over nothing proves nothing)", () => {
  assert.ok(files.some((f) => f.startsWith("tooling/grip/")), "no grip module found");
  assert.ok(files.some((f) => f.startsWith("tooling/pds/")), "no pds module found");
  assert.ok(files.includes("tooling/grip/exec.mjs") && files.includes("tooling/grip/exec-fixed.mjs"));
});

test("only exec.mjs and exec-fixed.mjs import node:child_process", () => {
  const importers = files.filter((f) => CHILD_PROCESS.test(code(f)));
  assert.deepEqual(importers.filter((f) => !ALLOWED.has(f)), [], `unscreened execution: ${importers.join(", ")}`);
});

test("the only shell is exec.mjs's shellScreened, and it screens before it spawns", () => {
  const shellers = files.filter((f) => /["']\/bin\/(ba|z|da)?sh["']/.test(code(f)));
  assert.deepEqual(shellers, ["tooling/grip/exec.mjs"], `a shell outside exec.mjs: ${shellers.join(", ")}`);
  const src = readFileSync(join(ROOT, "tooling/grip/exec.mjs"), "utf8");
  const body = src.slice(src.indexOf("export function shellScreened"));
  const screenAt = body.indexOf("screenForExecution(cmd)");
  const spawnAt = body.indexOf("spawnSync(");
  assert.ok(screenAt > 0 && spawnAt > screenAt, "shellScreened must call screenForExecution before spawnSync");
  assert.equal((src.match(/spawnSync\(/g) || []).length, 1, "exec.mjs has exactly one spawn");
});

test("exec-fixed.mjs never runs a shell and refuses programs off its list", async () => {
  const { FIXED_PROGRAMS, spawnFixed } = await import("../exec-fixed.mjs");
  for (const sh of ["sh", "bash", "zsh", "dash", "/bin/sh", "env", "xargs"]) {
    assert.equal(FIXED_PROGRAMS.has(sh), false, `${sh} must not be a fixed program`);
    assert.throws(() => spawnFixed(sh, ["-c", "true"]), /not a fixed program/);
  }
});

test("shellScreened refuses without spawning what screenForExecution refuses", async () => {
  const { shellScreened } = await import("../exec.mjs");
  for (const cmd of ["rm -rf /tmp/x", "go test ./...", "grep x a.txt; id", "npm ls"]) {
    const r = shellScreened(cmd);
    assert.equal(r.status, null, `${cmd} must not run`);
    assert.ok(r.refused, `${cmd} must carry a refusal`);
  }
  const ok = shellScreened("git rev-parse --show-toplevel", { encoding: "utf8" });
  assert.equal(ok.refused, undefined, "an allow-listed read runs");
});
