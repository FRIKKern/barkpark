import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { existsSync } from "node:fs";
import { setTimeout as pause } from "node:timers/promises";

function chromeProcesses() {
  try {
    return execFileSync("pgrep", ["-fl", "Chrome|chromium|headless|crashpad"], { encoding: "utf8" }).trim().split("\n");
  } catch (error) {
    if (error.status === 1) return [];
    throw error;
  }
}

function ownedProcesses(pid, profile) {
  return execFileSync("ps", ["-ww", "-axo", "pid=,pgid=,stat=,command="], { encoding: "utf8", maxBuffer: 16 * 1024 * 1024 })
    .split("\n").flatMap((row) => {
      const match = row.match(/^\s*(\d+)\s+(\d+)\s+(\S+)\s+(.*)$/);
      if (!match || match[3].startsWith("Z")) return [];
      return Number(match[2]) === pid || match[4].includes(profile) ? [Number(match[1])] : [];
    });
}

// run() calls fail() only once a real browser and its helpers are running.
export async function proveChromeFailure(run) {
  const before = chromeProcesses();
  const failure = new Error("forced failure after Chrome startup");
  let owner;
  let started;
  await assert.rejects(run(async (child, profile) => {
    owner = { pid: child.pid, profile };
    for (let attempt = 0; attempt < 40; attempt++) {
      started = ownedProcesses(child.pid, profile);
      if (started.length > 1) break;
      await pause(50);
    }
    assert.ok(started.length > 1, "forced failure must exercise Chrome and its helpers");
    throw failure;
  }), (error) => error === failure);

  const { pid, profile } = owner;
  let after;
  let survivors;
  for (let attempt = 0; attempt < 40; attempt++) {
    after = chromeProcesses();
    const startedPids = new Set(started);
    survivors = [...new Set([
      ...ownedProcesses(pid, profile),
      ...after.map((line) => Number(line.split(/\s/, 1)[0])).filter((id) => startedPids.has(id)),
    ])];
    if (!survivors.length) break;
    await pause(50);
  }
  assert.ok(!existsSync(profile), `Chrome profile survived: ${profile}`);
  assert.deepEqual(survivors, [], "Chrome processes survived the forced failure");
  console.log(`Chrome failure cleanup passed (pgrep ${before.length} → ${after.length})`);
}
