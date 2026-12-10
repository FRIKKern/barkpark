// Proves Chrome and its profile are cleaned up after exits, crashes and signals,
// including when another signal listener keeps the harness alive for a relaunch.
// From api/assets/paper-editor, run BP_CHROME=/path/to/chrome node --test hosts/chrome-failure.mjs.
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
    const flags = [` --user-data-dir=${profile}`, ` --database=${profile}`, ` --database=${profile}/Crashpad`];
    return stat && !stat.startsWith("Z") && (
      Number(pgid) === group || flags.some((flag) => args.endsWith(flag) || args.includes(flag + " "))
    );
  });
}

const chrome = process.env.BP_CHROME || resolveChrome().path;
async function expectChromeExit(t, action, expectedCode, signal, diagnostic) {
  const fixture = mkdtempSync("/tmp/paper-chrome-failure-test-");
  t.after(() => rmSync(fixture, { recursive: true, force: true }));
  const path = join(fixture, "chrome");
  const sandbox = process.platform === "linux" ? " --no-sandbox" : "";
  writeFileSync(path, '#!/bin/sh\nexec "$CHROME_FOR_TEST"' + sandbox + ' "$@"\n', { mode: 0o700 });
  const browser = new URL("./browser.mjs", import.meta.url).href;
  const source = [
    "import assert from 'node:assert/strict';",
    "import { launchChrome } from " + JSON.stringify(browser) + ";",
    "const chrome = { path: process.env.CHROME_WRAPPER };",
    "const { cdp } = await launchChrome({ chrome });",
    "assert.ok(await cdp.send('Browser.getVersion'));",
    signal ? action : "",
    "await new Promise((resolve) => process.send('ready', resolve));",
    "await new Promise((resolve) => process.once('message', resolve));",
    signal ? "" : action,
  ].join("\n");
  const driver = spawn(process.execPath, ["--input-type=module", "-e", source], {
    env: { ...process.env, CHROME_FOR_TEST: chrome, CHROME_WRAPPER: path }, stdio: ["ignore", "ignore", "pipe", "ipc"],
  });
  let errorOutput = "";
  driver.stderr.on("data", (chunk) => { errorOutput += chunk; });
  const exit = once(driver, "exit");
  t.after(async () => {
    if (driver.exitCode === null && driver.signalCode === null) driver.kill("SIGINT");
    await exit;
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
  if (signal) driver.kill(signal);
  else driver.send("finish");
  const [code, exitSignal] = await exit;
  assert.equal(code, expectedCode, errorOutput || undefined);
  assert.equal(exitSignal, expectedCode === null ? signal : null);
  if (diagnostic) assert.match(errorOutput, diagnostic);
  const deadline = Date.now() + 5000;
  while (running(profile, group) && Date.now() < deadline) await pause(50);
  assert.equal(running(profile, group), false);
  assert.equal(existsSync(profile), false);
}

const outcomes = [
  ["explicit exit", "process.exit(7)", 7],
  ["uncaught assertion", "assert.fail('intentional browser assertion')", 1, null, /intentional browser assertion/],
  ["unhandled rejection", "Promise.reject(new Error('intentional browser rejection'))", 1, null, /intentional browser rejection/],
  ["SIGINT", "", null, "SIGINT"],
  ["SIGTERM", "", null, "SIGTERM"],
  ["SIGTERM with another listener",
    "process.on('SIGTERM', () => { console.error('signal received'); setTimeout(() => process.exit(143), 100); });",
    143, "SIGTERM", /^signal received\n$/],
];

for (const [name, action, expectedCode, signal = null, diagnostic] of outcomes) {
  test(`${name} leaves no Chrome group or profile`, { timeout: 25_000 }, (t) =>
    expectChromeExit(t, action, expectedCode, signal, diagnostic));
}

test("relaunching after a handled SIGTERM does not accumulate listeners", { timeout: 25_000 }, (t) =>
  expectChromeExit(t, `
    const listenerCounts = () => Object.fromEntries(
      ['exit', 'SIGINT', 'SIGTERM'].map((event) => [event, process.listenerCount(event)]),
    );
    const expected = listenerCounts();
    process.once('SIGTERM', () => {
      setImmediate(async () => {
        const second = await launchChrome({ chrome });
        try {
          assert.ok(await second.cdp.send('Browser.getVersion'));
          assert.deepEqual(listenerCounts(), expected);
        } finally {
          await second.close();
        }
        process.exit(0);
      });
    });
  `, 0, "SIGTERM"));
