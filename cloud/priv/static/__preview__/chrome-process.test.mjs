import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { once } from "node:events";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { setTimeout as pause } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { test } from "node:test";
import * as consoleChrome from "./chrome-process.mjs";
import * as toolingChrome from "../../../../tooling/chrome/process.mjs";

const chrome = [
  process.env.CHROME,
  "/usr/bin/google-chrome",
  "/usr/bin/chromium",
  "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
].find((bin) => bin && existsSync(bin));

function chromeProcesses() {
  try {
    return execFileSync("pgrep", ["-fl", "Chrome|chromium|headless|crashpad"], { encoding: "utf8" }).trim().split("\n");
  } catch (error) {
    if (error.status === 1) return [];
    throw error;
  }
}

function processes() {
  return execFileSync("ps", ["-ww", "-axo", "pid=,ppid=,pgid=,stat=,command="], {
    encoding: "utf8", maxBuffer: 16 * 1024 * 1024,
  }).split("\n").flatMap((row) => {
    const fields = row.match(/^\s*(\d+)\s+(\d+)\s+(\d+)\s+(\S+)\s+(.*)$/);
    return fields && !fields[4].startsWith("Z")
      ? [{ pid: Number(fields[1]), parent: Number(fields[2]), group: Number(fields[3]), command: fields[5] }]
      : [];
  });
}

async function observeChrome(owner) {
  for (let attempt = 0; attempt < 100; attempt++) {
    const rows = processes();
    const leader = rows.find(({ parent, command }) => parent === owner.pid && command.includes("--user-data-dir="));
    if (leader) {
      const profile = leader.command.match(/ --user-data-dir=(\/tmp\/[^ ]+)/)?.[1];
      const members = rows.filter(({ group, command }) => group === leader.group || (profile && command.includes(profile)));
      if (profile && members.length > 1) return { group: leader.group, profile, members };
    }
    if (owner.exitCode !== null || owner.signalCode !== null) break;
    await pause(40);
  }
  assert.fail("expected a live Chrome group with helpers before forcing teardown");
}

async function verifyCleanup(before, { group, profile, members }) {
  const pids = new Set(members.map(({ pid }) => pid));
  let remaining;
  let after;
  for (let attempt = 0; attempt < 50; attempt++) {
    after = chromeProcesses();
    remaining = processes().filter((row) => row.group === group || row.command.includes(profile) || pids.has(row.pid));
    if (!remaining.length) break;
    await pause(40);
  }
  assert.deepEqual(remaining.map(({ pid }) => pid), []);
  assert.equal(existsSync(profile), false, "Chrome profile must be removed");
  assert.ok(after.every((line) => !pids.has(Number(line.split(/\s/, 1)[0]))));
  console.log(`Chrome cleanup passed (pgrep ${before.length} → ${after.length})`);
}

const skip = !chrome && !process.env.CI ? "no Chrome found; set CHROME to run this locally" : false;

test("the screenshot watchdog reaps Chrome when no PNG arrives", { skip }, async () => {
  assert.ok(chrome, "no Chrome found");
  const dir = mkdtempSync(join(tmpdir(), "console-shot-test-"));
  const before = chromeProcesses();
  const owner = spawn(process.execPath, [
    fileURLToPath(new URL("./shoot-chrome.mjs", import.meta.url)), chrome, join(dir, "missing.png"), "5000", "1",
    "--headless=new", "--no-sandbox", "--remote-debugging-port=0", "about:blank",
  ], { stdio: "inherit" });
  const exited = once(owner, "exit");
  try {
    const owned = await observeChrome(owner);
    assert.deepEqual(await exited, [1, null], "missing PNG must fail the shot");
    await verifyCleanup(before, owned);
  } finally {
    if (owner.exitCode === null && owner.signalCode === null) owner.kill("SIGTERM");
    await exited;
    rmSync(dir, { recursive: true, force: true });
  }
});

test("SIGTERM retains its exit status and reaps a console oracle's Chrome", { skip }, async () => {
  assert.ok(chrome, "no Chrome found");
  const before = chromeProcesses();
  const owner = spawn(process.execPath, [fileURLToPath(new URL("./bidi-isolation.mjs", import.meta.url))], {
    env: { ...process.env, CHROME: chrome }, stdio: "ignore",
  });
  const exited = once(owner, "exit");
  try {
    const owned = await observeChrome(owner);
    owner.kill("SIGTERM");
    assert.deepEqual(await exited, [null, "SIGTERM"]);
    await verifyCleanup(before, owned);
  } finally {
    if (owner.exitCode === null && owner.signalCode === null) owner.kill("SIGTERM");
    await exited;
  }
});

for (const [name, { chromeProfile, closeChrome, spawnChrome }] of Object.entries({
  console: consoleChrome,
  tooling: toolingChrome,
})) {
  test(`${name} teardown reaps a TERM-resistant worker after the group leader exits`, async () => {
    const profile = chromeProfile(`${name}-chrome-test-`);
    const fixture = join(profile, "leader");
    const pidFile = join(profile, "worker");
    writeFileSync(fixture, "#!/bin/sh\ntrap '' TERM\nfor output do :; done\nsleep 60 &\nprintf '%s' \"$!\" > \"$output\"\n", { mode: 0o700 });
    const child = spawnChrome(fixture, [pidFile], { profile, stdio: "ignore" });
    try {
      assert.deepEqual(await once(child, "exit"), [0, null]);
      const worker = Number(readFileSync(pidFile, "utf8"));
      assert.ok(processes().some(({ pid, group }) => pid === worker && group === child.pid));
      const escalated = [];
      await closeChrome(child, { termMs: 100, onEscalate: (pgid) => escalated.push(pgid) });
      assert.deepEqual(escalated, [child.pid]);
      assert.ok(processes().every(({ pid }) => pid !== worker));
      assert.equal(existsSync(profile), false);
    } finally {
      await closeChrome(child, { termMs: 0 });
    }
  });
}
