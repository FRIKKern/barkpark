import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { once } from "node:events";
import { existsSync, mkdtempSync, readFileSync, rmSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { basename, join } from "node:path";
import { setTimeout as pause } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { test } from "node:test";
import * as consoleChrome from "./chrome-process.mjs";
import * as toolingChrome from "../../../../tooling/chrome/process.mjs";

// CI supplies CHROME explicitly. An empty or unset value runs only the fixtures.
const chrome = process.env.CHROME;
const skip = chrome ? false : "set CHROME to run the real-browser tests";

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

function groupRunning(group) {
  return processes().some((row) => row.group === group);
}

function killGroup(group) {
  if (!Number.isSafeInteger(group) || group <= 1 || !groupRunning(group)) return;
  try {
    process.kill(-group, "SIGKILL");
  } catch (error) {
    if (error.code !== "ESRCH") throw error;
  }
}

async function stopOwner(owner, exited, owned) {
  try {
    if (owner.exitCode === null && owner.signalCode === null) owner.kill("SIGTERM");
    await exited;
  } finally {
    if (owned) {
      killGroup(owned.group);
      rmSync(owned.profile, { recursive: true, force: true });
    }
  }
}

test("the screenshot watchdog reaps Chrome when no PNG arrives", { skip }, async () => {
  assert.ok(existsSync(chrome), `CHROME does not exist: ${chrome}`);
  const dir = mkdtempSync(join(tmpdir(), "console-shot-test-"));
  const before = chromeProcesses();
  const owner = spawn(process.execPath, [
    fileURLToPath(new URL("./shoot-chrome.mjs", import.meta.url)), chrome, join(dir, "missing.png"), "5000", "1",
    "--headless=new", "--no-sandbox", "--remote-debugging-port=0", "about:blank",
  ], { stdio: "inherit" });
  const exited = once(owner, "exit");
  let owned;
  try {
    owned = await observeChrome(owner);
    assert.deepEqual(await exited, [1, null], "missing PNG must fail the shot");
    await verifyCleanup(before, owned);
  } finally {
    try {
      await stopOwner(owner, exited, owned);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  }
});

// SIGHUP is how a closed terminal or agent pty ends the owner; Chrome, in a session of its own, gets no hangup itself.
for (const signal of ["SIGTERM", "SIGHUP"]) {
  test(`${signal} retains its exit status and reaps a console oracle's Chrome`, { skip }, async () => {
    assert.ok(existsSync(chrome), `CHROME does not exist: ${chrome}`);
    const before = chromeProcesses();
    const owner = spawn(process.execPath, [fileURLToPath(new URL("./bidi-isolation.mjs", import.meta.url))], {
      env: { ...process.env, CHROME: chrome }, stdio: "ignore",
    });
    const exited = once(owner, "exit");
    let owned;
    try {
      owned = await observeChrome(owner);
      owner.kill(signal);
      assert.deepEqual(await exited, [null, signal]);
      await verifyCleanup(before, owned);
    } finally {
      await stopOwner(owner, exited, owned);
    }
  });
}

for (const [name, { chromeProfile, closeChrome, dumpChromeDom, spawnChrome }, launcher] of [
  ["console", consoleChrome, new URL("./chrome-process.mjs", import.meta.url)],
  ["tooling", toolingChrome, new URL("../../../../tooling/chrome/process.mjs", import.meta.url)],
]) {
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

  test(`${name} DOM dump timeout reaps its browser and helper and removes its profile`, async (t) => {
    const fixture = mkdtempSync("/tmp/chrome-dump-test-");
    const ready = join(fixture, "ready");
    const wrapper = join(fixture, "chrome");
    t.after(() => {
      try {
        if (existsSync(ready)) {
          const [profile, group] = readFileSync(ready, "utf8").trim().split("\n");
          killGroup(Number(group));
          rmSync(profile, { recursive: true, force: true });
        }
      } finally {
        rmSync(fixture, { recursive: true, force: true });
      }
    });
    writeFileSync(wrapper, [
      "#!/bin/sh",
      "sleep 60 &",
      'printf "%s\\n" "${1#--user-data-dir=}" "$$" "$!" > "${0%/*}/ready"',
      "wait",
      "",
    ].join("\n"), { mode: 0o700 });

    await assert.rejects(dumpChromeDom(wrapper, [], { maxBuffer: 1024, timeout: 1000 }), /did not dump the DOM/);
    const [profile, group, worker] = readFileSync(ready, "utf8").trim().split("\n");
    assert.ok(profile.startsWith("/tmp/portable-doc-chrome-"));
    assert.ok(Number(worker) > 1, "the browser must have started a helper");
    assert.ok(processes().every((row) => row.group !== Number(group) && row.pid !== Number(worker)));
    assert.equal(existsSync(profile), false);
  });

  test(`${name} reaps a stale Chrome profile only after its owner dies`, { timeout: 10_000 }, async (t) => {
    const fixture = mkdtempSync("/tmp/chrome-stale-test-");
    const prefix = `${basename(fixture)}/profile-`;
    const profile = chromeProfile(prefix);
    const registry = join(profile, "chrome-owner.json");
    const wrapper = join(fixture, "chrome");
    writeFileSync(wrapper, "#!/bin/sh\nsleep 60 &\nwait\n", { mode: 0o700 });
    const source = `
      import { spawnChrome } from ${JSON.stringify(launcher.href)};
      const [bin, profile] = process.argv.slice(1);
      const child = spawnChrome(bin, [], { profile, stdio: "ignore" });
      child.once("spawn", () => process.send(child.pid));
    `;
    const owner = spawn(process.execPath, ["--input-type=module", "-e", source, wrapper, profile], {
      stdio: ["ignore", "ignore", "inherit", "ipc"],
    });
    const exited = once(owner, "exit");
    let group;
    t.after(async () => {
      try {
        if (owner.exitCode === null && owner.signalCode === null) owner.kill("SIGTERM");
        await exited;
        if (!group && existsSync(registry)) group = JSON.parse(readFileSync(registry, "utf8")).pid;
        killGroup(group);
      } finally {
        rmSync(fixture, { recursive: true, force: true });
      }
    });

    [group] = await once(owner, "message", { signal: AbortSignal.timeout(2000) });
    assert.deepEqual(JSON.parse(readFileSync(registry, "utf8")), { owner: owner.pid, pid: group });
    const old = new Date(Date.now() - 31 * 60_000);
    utimesSync(registry, old, old);
    chromeProfile(prefix);
    assert.ok(existsSync(profile));
    assert.ok(groupRunning(group));

    owner.kill("SIGKILL");
    assert.deepEqual(await exited, [null, "SIGKILL"]);
    assert.ok(groupRunning(group));
    chromeProfile(prefix);
    const deadline = performance.now() + 2000;
    while (groupRunning(group) && performance.now() < deadline) await pause(50);
    assert.equal(groupRunning(group), false, "the stale Chrome group must be reaped");
    assert.equal(existsSync(profile), false, "the stale Chrome profile must be removed");
  });
}
