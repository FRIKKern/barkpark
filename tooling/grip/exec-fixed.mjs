// exec-fixed.mjs — FIXED programs with an argument vector, never a shell.
// Builtin-only on purpose (provenance.mjs imports it and must stay builtin-only
// transitively). exec.mjs re-exports these beside shellScreened; together the
// two are the only modules in tooling/grip and tooling/pds that may import
// node:child_process (test/exec-boundary.test.mjs).

import { spawnSync, execFileSync } from "node:child_process";

/** Programs grip and pds run with a fixed argv (no shell is ever one of them). */
export const FIXED_PROGRAMS = Object.freeze(new Set(["git", "date", "bp", "curl", "find", "grep", "node"]));

function assertFixed(file, args) {
  if (!FIXED_PROGRAMS.has(file)) {
    throw new Error(`exec-fixed.mjs: "${file}" is not a fixed program (${[...FIXED_PROGRAMS].join(", ")}) — run a command string through exec.mjs's shellScreened instead`);
  }
  if (!Array.isArray(args) || !args.every((a) => typeof a === "string")) {
    throw new Error("exec-fixed.mjs: a fixed program takes an argv of strings");
  }
}

/** spawnSync a fixed program with an argv. */
export function spawnFixed(file, args, opts = {}) {
  assertFixed(file, args);
  return spawnSync(file, args, opts);
}

/** execFileSync a fixed program with an argv. */
export function execFixed(file, args, opts = {}) {
  assertFixed(file, args);
  return execFileSync(file, args, opts);
}
