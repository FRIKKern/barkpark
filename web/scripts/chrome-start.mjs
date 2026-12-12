// chrome-start.mjs — start-up policy for speed-insights-csp-probe.mjs (gh-36530).
//
// A cold CI runner can take longer than the first wait for headless Chrome to
// write DevToolsActivePort (1 red in 13 Web gate runs, run 48643550591). That
// one failure — no port file within the wait — earns ONE relaunch. Both waits
// stay inside the shared 15 s launch limit (tooling/chrome/process.mjs,
// supervision #302), which kills a launch that overruns it. Everything else (spawn error, no-browser guard, CDP or probe
// failure) is thrown as-is, never retried.
//
// No browser and no fs here: the caller passes the launcher and the probes,
// so web/__tests__/chrome-start.test.ts drives this with fakes anywhere.

import { setTimeout as pause } from "node:timers/promises";

export const START_WAITS_MS = [15_000, 15_000];

// The one retryable failure: Chrome did not write DevToolsActivePort in time,
// whether it is still starting or has already exited.
export class DevToolsPortMissing extends Error {
  constructor(waitMs, exit) {
    super(`Chrome never wrote DevToolsActivePort within ${waitMs} ms${exit ? ` (Chrome exited: ${exit})` : ""}`);
    this.name = "DevToolsPortMissing";
  }
}

// Polls until readPort() returns a port. A spawn error is rethrown as-is.
// An exit before the port, or the deadline, is DevToolsPortMissing.
export async function waitForDevToolsPort({ readPort, spawnError, exited, waitMs, pollMs = 100, now = () => performance.now(), sleep = (ms) => pause(ms) }) {
  const deadline = now() + waitMs;
  for (;;) {
    const error = spawnError();
    // The shared launch limit fired first: the same retryable miss.
    if (error?.code === "CHROME_LAUNCH_TIMEOUT") throw new DevToolsPortMissing(waitMs, "killed at the launch limit");
    if (error) throw error;
    const port = readPort();
    if (port) return port;
    const exit = exited();
    if (exit) throw new DevToolsPortMissing(waitMs, exit);
    if (now() >= deadline) throw new DevToolsPortMissing(waitMs);
    await sleep(pollMs);
  }
}

// launch(waitMs) starts Chrome, waits up to waitMs for its port, and must tear
// its own Chrome down (process group + profile) before it throws.
export async function startChrome(launch, { waits = START_WAITS_MS, log = (line) => { process.stderr.write(`${line}\n`); } } = {}) {
  for (let attempt = 0; ; attempt++) {
    try {
      return await launch(waits[attempt]);
    } catch (error) {
      const next = waits[attempt + 1];
      if (!(error instanceof DevToolsPortMissing) || next === undefined) throw error;
      log(`!! Chrome start-up: ${error.message}. Relaunching once with a ${next} ms wait (gh-36530).`);
    }
  }
}
