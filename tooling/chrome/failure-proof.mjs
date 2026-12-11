import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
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

// run() starts the wrapped Chrome executable and calls fail() inside its cleanup scope.
export async function proveChromeFailure(run) {
  const before = chromeProcesses();
  const failure = new Error("forced failure after Chrome startup");
  const fixture = mkdtempSync(join(tmpdir(), "chrome-failure-"));
  const launcher = join(fixture, "launch");
  const workerPidFile = `${launcher}.worker`;
  const wrapChrome = (bin) => {
    // Keep a TERM-resistant worker in the real browser's group. Chrome's own
    // helpers can all exit when just the leader is signaled.
    const quotedBin = "'" + bin.replaceAll("'", "'\\''") + "'";
    writeFileSync(launcher, [
      "#!/bin/sh",
      "trap '' TERM",
      "sleep 60 &",
      'printf "%s" "$!" > "$0.worker"',
      "trap - TERM",
      `exec ${quotedBin} "$@"`,
      "",
    ].join("\n"), { mode: 0o700 });
    return launcher;
  };
  let owner;
  let started;
  let worker;
  try {
    await assert.rejects(run(async (child, profile) => {
      owner = { pid: child.pid, profile };
      // Dump-DOM callers enter this callback before the launcher has run.
      for (let attempt = 0; attempt < 40; attempt++) {
        // Re-read every time: a relaunched Chrome (gh-36530) rewrites the file.
        if (existsSync(workerPidFile)) worker = Number(readFileSync(workerPidFile, "utf8")) || worker;
        started = ownedProcesses(child.pid, profile);
        if (worker && started.includes(worker) && started.length > 2) break;
        await pause(50);
      }
      assert.ok(worker, "wrapped Chrome launcher did not write its worker PID");
      assert.ok(started.includes(worker), "forced failure must exercise the TERM-resistant worker");
      assert.ok(started.length > 2, "forced failure must exercise Chrome and its helpers");
      throw failure;
    }, wrapChrome), (error) => error === failure);

    const { pid, profile } = owner;
    const startedPids = new Set(started);
    let after;
    let survivors;
    for (let attempt = 0; attempt < 40; attempt++) {
      after = chromeProcesses();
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
  } finally {
    try {
      if (worker && ownedProcesses(owner.pid, owner.profile).includes(worker)) {
        try { process.kill(worker, "SIGKILL"); }
        catch (error) { if (error.code !== "ESRCH") throw error; }
      }
    } finally {
      rmSync(fixture, { recursive: true, force: true });
    }
  }
}
