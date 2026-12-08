// exec.mjs — the ONLY shell in tooling/grip and tooling/pds. A command string
// runs through /bin/sh -c here, and only after screenForExecution() admits it.
// Fixed programs with an argv come from exec-fixed.mjs and are re-exported.
// test/exec-boundary.test.mjs reds if any module other than these two imports
// node:child_process, so "all execution is screened" is a check, not a claim.

import { spawnSync } from "node:child_process";
import { screenForExecution } from "./screen-allow.mjs";

export { FIXED_PROGRAMS, spawnFixed, execFixed } from "./exec-fixed.mjs";

/**
 * Run a command string through /bin/sh -c, but only if screenForExecution
 * admits it. A refusal never spawns: it comes back shaped like a spawnSync
 * result that did not run (status null), with `refused` carrying the reason.
 */
export function shellScreened(cmd, opts = {}) {
  const screened = screenForExecution(cmd);
  if (!screened.ok) {
    const error = Object.assign(new Error(screened.reason), { code: "SCREEN-REFUSED" });
    return { status: null, signal: null, stdout: "", stderr: screened.reason, error, refused: screened.reason };
  }
  return spawnSync("/bin/sh", ["-c", cmd], opts);
}
