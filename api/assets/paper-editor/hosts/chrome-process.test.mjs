import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { once } from "node:events";
import { existsSync, mkdtempSync, readFileSync, rmSync, utimesSync, writeFileSync } from "node:fs";
import { basename, join } from "node:path";
import { test } from "node:test";
import { setTimeout as pause } from "node:timers/promises";
import { chromeProfile, dumpChromeDom } from "../../../../tooling/chrome/process.mjs";

function running(profile, group) {
  const rows = execFileSync("ps", ["-ww", "-axo", "pgid=,stat=,command="], {
    encoding: "utf8", maxBuffer: 16 * 1024 * 1024,
  });
  return rows.split("\n").some((row) => {
    const [, pgid, stat, args] = row.match(/^\s*(\d+)\s+(\S+)\s+(.*)$/) ?? [];
    const flags = [` --user-data-dir=${profile}`, ` --database=${profile}`, ` --database=${profile}/Crashpad`];
    return stat && !stat.startsWith("Z") && (
      Number(pgid) === group || flags.some((flag) => args.endsWith(flag) || args.includes(flag + " "))
    );
  });
}

test("a timed-out DOM dump kills its browser and helper and removes its profile", async (t) => {
  const fixture = mkdtempSync("/tmp/paper-chrome-timeout-test-");
  t.after(() => rmSync(fixture, { recursive: true, force: true }));
  const ready = join(fixture, "ready");
  const script = join(fixture, "fake-chrome.cjs");
  writeFileSync(script, [
    "const { spawn } = require('node:child_process');",
    "const { writeFileSync } = require('node:fs');",
    "const flag = process.argv.find((arg) => arg.startsWith('--user-data-dir='));",
    "spawn(process.execPath, ['-e', 'setInterval(() => {}, 1000)', '--', flag], { stdio: 'ignore' });",
    "writeFileSync(process.argv[2], JSON.stringify([flag.split('=')[1], process.pid]));",
    "setInterval(() => {}, 1000);",
  ].join("\n"));
  const wrapper = join(fixture, "chrome");
  // dumpChromeDom adds browser switches before our arguments, so give the stand-in a fixed argv prefix.
  writeFileSync(wrapper, '#!/bin/sh\nexec "' + process.execPath + '" "' + script + '" "' + ready + '" "$@"\n', {
    mode: 0o700,
  });
  await assert.rejects(dumpChromeDom(wrapper, [], { maxBuffer: 1024, timeout: 1000 }), /did not dump the DOM/);
  const [profile, group] = JSON.parse(readFileSync(ready, "utf8"));
  assert.ok(profile.startsWith("/tmp/portable-doc-chrome-"));
  assert.equal(running(profile, group), false);
  assert.equal(existsSync(profile), false);
});

test("a stale Chrome profile is reaped only after its owner dies", { timeout: 10_000 }, async (t) => {
  const fixture = mkdtempSync("/tmp/paper-chrome-stale-test-");
  const prefix = `${basename(fixture)}/profile-`;
  const profile = chromeProfile(prefix);
  const wrapper = join(fixture, "chrome");
  writeFileSync(wrapper, "#!/bin/sh\nsleep 60 &\nwait\n", { mode: 0o700 });
  const launcher = new URL("../../../../tooling/chrome/process.mjs", import.meta.url).href;
  const source = `
    import { spawnChrome } from ${JSON.stringify(launcher)};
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
      if (group && running(profile, group)) {
        try { process.kill(-group, "SIGKILL"); } catch (error) { if (error.code !== "ESRCH") throw error; }
      }
    } finally {
      rmSync(fixture, { recursive: true, force: true });
    }
  });
  [group] = await once(owner, "message", { signal: AbortSignal.timeout(2000) });
  const registry = join(profile, "chrome-owner.json");
  assert.deepEqual(JSON.parse(readFileSync(registry, "utf8")), { owner: owner.pid, pid: group });
  const old = new Date(Date.now() - 31 * 60_000);
  utimesSync(registry, old, old);
  chromeProfile(prefix);
  assert.ok(existsSync(profile));
  assert.ok(running(profile, group));

  owner.kill("SIGKILL");
  assert.deepEqual(await exited, [null, "SIGKILL"]);
  assert.ok(running(profile, group));
  chromeProfile(prefix);
  const deadline = performance.now() + 2000;
  while (running(profile, group) && performance.now() < deadline) await pause(50);
  assert.equal(running(profile, group), false);
  assert.equal(existsSync(profile), false);
});
