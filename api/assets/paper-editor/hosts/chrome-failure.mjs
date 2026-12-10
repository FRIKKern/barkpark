import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { test } from "node:test";
import { setTimeout as pause } from "node:timers/promises";
import { once } from "node:events";
import { resolveChrome } from "./browser.mjs";

function running(profile, group) {
  const rows = execFileSync("ps", ["-ww", "-axo", "pgid=,stat=,command="], {
    encoding: "utf8", maxBuffer: 16 * 1024 * 1024,
  });
  return rows.split("\n").some((row) => {
    const [, pgid, stat, args] = row.match(/^\s*(\d+)\s+(\S+)\s+(.*)$/) ?? [];
    const flag = " --user-data-dir=" + profile;
    return stat && !stat.startsWith("Z") && (Number(pgid) === group || args.endsWith(flag) || args.includes(flag + " "));
  });
}

const chrome = process.env.BP_CHROME || resolveChrome().path;
test("an uncaught assertion after opening Chrome leaves no group or profile", { timeout: 25_000 }, async (t) => {
  const fixture = mkdtempSync("/tmp/paper-chrome-failure-test-");
  t.after(() => rmSync(fixture, { recursive: true, force: true }));
  const path = join(fixture, "chrome");
  const sandbox = process.platform === "linux" ? " --no-sandbox" : "";
  writeFileSync(path, '#!/bin/sh\nexec "$CHROME_FOR_TEST"' + sandbox + ' "$@"\n', { mode: 0o700 });
  const browser = new URL("./browser.mjs", import.meta.url).href;
  const source = [
    "import assert from 'node:assert/strict';",
    "import { launchChrome } from " + JSON.stringify(browser) + ";",
    "const { cdp } = await launchChrome({ chrome: { path: process.env.CHROME_WRAPPER } });",
    "assert.ok(await cdp.send('Browser.getVersion'));",
    "await new Promise((resolve) => process.send('ready', resolve));",
    "await new Promise((resolve) => process.once('message', resolve));",
    "assert.fail('intentional browser assertion');",
  ].join("\n");
  const driver = spawn(process.execPath, ["--input-type=module", "-e", source], {
    env: { ...process.env, CHROME_FOR_TEST: chrome, CHROME_WRAPPER: path }, stdio: ["ignore", "ignore", "pipe", "ipc"],
  });
  let errorOutput = "";
  driver.stderr.on("data", (chunk) => { errorOutput += chunk; });
  const exit = once(driver, "exit");
  t.after(() => {
    if (driver.exitCode === null && driver.signalCode === null) driver.kill("SIGTERM");
  });
  await Promise.race([
    once(driver, "message", { signal: AbortSignal.timeout(17_000) }),
    exit.then(() => assert.fail("failed before Chrome was ready: " + errorOutput)),
  ]);
  const record = readdirSync("/tmp", { withFileTypes: true }).filter((entry) => (
    entry.isDirectory() && entry.name.startsWith("portable-doc-chrome-")
  )).flatMap(({ name }) => {
    const profile = join("/tmp", name);
    try {
      const state = JSON.parse(readFileSync(join(profile, "chrome-owner.json"), "utf8"));
      return state.owner === driver.pid ? [{ profile, group: state.pid }] : [];
    } catch (error) {
      if (error.code !== "ENOENT") throw error;
      return [];
    }
  });
  assert.equal(record.length, 1);
  const [{ profile, group }] = record;
  assert.ok(running(profile, group));
  t.after(() => {
    if (running(profile, group)) {
      try { process.kill(-group, "SIGKILL"); } catch (error) { if (error.code !== "ESRCH") throw error; }
    }
  });
  driver.send("fail");
  const [code] = await exit;
  assert.equal(code, 1);
  assert.match(errorOutput, /intentional browser assertion/);
  const deadline = Date.now() + 5000;
  while (running(profile, group) && Date.now() < deadline) await pause(50);
  assert.equal(running(profile, group), false);
  assert.equal(existsSync(profile), false);
});
