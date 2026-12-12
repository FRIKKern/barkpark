// Keep Chrome under a Node supervisor so the shell can wait for a bounded
// process-group teardown, even when Chrome ignores SIGTERM.
import { statSync } from "node:fs";
import { setTimeout as pause } from "node:timers/promises";
import { chromeProfile, closeChrome, spawnChrome } from "./chrome-process.mjs";

const [bin, png, shotMs, reapSeconds, ...args] = process.argv.slice(2);
const termMs = Number(reapSeconds) * 1000;
const deadline = performance.now() + Number(shotMs);
if (!Number.isFinite(termMs) || termMs < 0 || !Number.isFinite(deadline)) {
  throw new Error("Invalid screenshot or REAP_BUDGET timeout");
}

const child = spawnChrome(bin, args, { profile: chromeProfile("console-shot-"), stdio: "ignore" });
let spawnError;
child.once("error", (error) => { spawnError = error; });
const pngSize = () => statSync(png, { throwIfNoEntry: false })?.size ?? 0;
try {
  let lastSize = 0;
  while (performance.now() < deadline && child.exitCode === null && child.signalCode === null && !spawnError) {
    const size = pngSize();
    if (size > 0 && size === lastSize) break;
    lastSize = size;
    await pause(100);
  }
  if (spawnError) throw spawnError;
  // shoot.sh passes 15000: the launch limit, as the PNG is the first output waited for.
  if (!pngSize() && performance.now() >= deadline) console.error(`  !! Chrome timed out at launch: no screenshot within ${shotMs} ms; its group is killed`);
} finally {
  await closeChrome(child, {
    termMs,
    onEscalate: (pgid) => console.error(`  !! watchdog: Chrome group ${pgid} stayed alive for ${reapSeconds}s — sending SIGKILL for ${png}`),
  });
}
process.exitCode = pngSize() > 0 ? 0 : 1;
