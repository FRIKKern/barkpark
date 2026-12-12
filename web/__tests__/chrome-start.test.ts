/**
 * Chrome start-up relaunch for the Speed Insights CSP probe (gh-36530). A fake
 * launcher stands in for Chrome, so this runs anywhere: no browser, no fs, and
 * the no-browser guard never comes into it.
 *
 * Run: `pnpm test` (or `cd web && node --test __tests__/chrome-start.test.ts`).
 */

import { test } from "node:test";
import assert from "node:assert/strict";
import {
  DevToolsPortMissing,
  START_WAITS_MS,
  startChrome,
  waitForDevToolsPort,
} from "../scripts/chrome-start.mjs";

type Outcome = "port" | "missing" | Error;

// Each launch takes the next outcome; every failed launch must be closed.
function fakeLauncher(outcomes: Outcome[]) {
  const waits: number[] = [];
  const closed: number[] = [];
  const launch = async (waitMs: number) => {
    const n = waits.push(waitMs);
    const outcome = outcomes[n - 1];
    if (outcome === "port") return { chrome: `chrome-${n}`, devPort: 9000 + n };
    closed.push(n); // what launchChrome's catch does before it throws
    throw outcome === "missing" ? new DevToolsPortMissing(waitMs) : outcome;
  };
  return { launch, waits, closed };
}

const quiet = () => {};

test("the waits are 15 s, then one relaunch at 15 s: inside the launch limit", () => {
  assert.deepEqual(START_WAITS_MS, [15_000, 15_000]);
});

test("a first start that writes the port launches once and logs nothing", async () => {
  const fake = fakeLauncher(["port"]);
  const logs: string[] = [];
  const started = await startChrome(fake.launch, { log: (l: string) => logs.push(l) });
  assert.deepEqual(started, { chrome: "chrome-1", devPort: 9001 });
  assert.deepEqual(fake.waits, [15_000]);
  assert.deepEqual(logs, []);
});

test("a missing DevToolsActivePort relaunches once and says so", async () => {
  const fake = fakeLauncher(["missing", "port"]);
  const logs: string[] = [];
  const started = await startChrome(fake.launch, { log: (l: string) => logs.push(l) });
  assert.deepEqual(started, { chrome: "chrome-2", devPort: 9002 });
  assert.deepEqual(fake.waits, [15_000, 15_000]);
  assert.deepEqual(fake.closed, [1], "the first Chrome is torn down before the relaunch");
  assert.equal(logs.length, 1);
  assert.match(logs[0], /never wrote DevToolsActivePort within 15000 ms/);
  assert.match(logs[0], /Relaunching once with a 15000 ms wait/);
});

test("a second missing port is thrown, with no third launch", async () => {
  const fake = fakeLauncher(["missing", "missing", "port"]);
  await assert.rejects(startChrome(fake.launch, { log: quiet }), (error: unknown) =>
    error instanceof DevToolsPortMissing && /within 15000 ms/.test(error.message));
  assert.deepEqual(fake.waits, [15_000, 15_000]);
  assert.deepEqual(fake.closed, [1, 2]);
});

for (const [name, error] of [
  ["a spawn error", Object.assign(new Error("spawn /usr/bin/google-chrome ENOENT"), { code: "ENOENT" })],
  ["the no-browser guard", new Error("browser runs are refused on this machine")],
  ["a plain Error with the same words", new Error("Chrome never wrote DevToolsActivePort")],
] as const) {
  test(`${name} is thrown as-is, never relaunched`, async () => {
    const fake = fakeLauncher([error, "port"]);
    const logs: string[] = [];
    await assert.rejects(startChrome(fake.launch, { log: (l: string) => logs.push(l) }), (e: unknown) => e === error);
    assert.deepEqual(fake.waits, [15_000]);
    assert.deepEqual(logs, []);
  });
}

// waitForDevToolsPort on a fake clock: each sleep advances it.
function fakeClock() {
  let t = 0;
  return { now: () => t, sleep: async (ms: number) => { t += ms; } };
}

test("the wait returns the port as soon as it appears", async () => {
  const clock = fakeClock();
  let reads = 0;
  const port = await waitForDevToolsPort({
    ...clock, waitMs: 15_000, spawnError: () => undefined, exited: () => null,
    readPort: () => (++reads === 4 ? 41234 : null),
  });
  assert.equal(port, 41234);
  assert.equal(clock.now(), 300);
});

test("the wait gives up at its deadline with the retryable error", async () => {
  const clock = fakeClock();
  await assert.rejects(waitForDevToolsPort({
    ...clock, waitMs: 15_000, spawnError: () => undefined, exited: () => null, readPort: () => null,
  }), (e: unknown) => e instanceof DevToolsPortMissing && /within 15000 ms$/.test(e.message));
  assert.equal(clock.now(), 15_000);
});

test("an exit before the port ends the wait early with the retryable error", async () => {
  const clock = fakeClock();
  let polls = 0;
  await assert.rejects(waitForDevToolsPort({
    ...clock, waitMs: 15_000, spawnError: () => undefined, readPort: () => null,
    exited: () => (++polls > 2 ? "code 1, signal null" : null),
  }), (e: unknown) => e instanceof DevToolsPortMissing && /Chrome exited: code 1, signal null/.test(e.message));
  assert.equal(clock.now(), 200);
});

test("a spawn error is rethrown as-is, not as the retryable error", async () => {
  const spawnError = new Error("spawn EACCES");
  await assert.rejects(waitForDevToolsPort({
    ...fakeClock(), waitMs: 15_000, spawnError: () => spawnError, exited: () => "code -13, signal null",
    readPort: () => null,
  }), (e: unknown) => e === spawnError);
});

test("the shared launch limit's error is the retryable miss, not a spawn error", async () => {
  const limit = Object.assign(new Error("Chrome timed out at launch"), { code: "CHROME_LAUNCH_TIMEOUT" });
  await assert.rejects(waitForDevToolsPort({
    ...fakeClock(), waitMs: 15_000, spawnError: () => limit, exited: () => "code null, signal SIGTERM",
    readPort: () => null,
  }), (e: unknown) => e instanceof DevToolsPortMissing && /killed at the launch limit/.test(e.message));
});
