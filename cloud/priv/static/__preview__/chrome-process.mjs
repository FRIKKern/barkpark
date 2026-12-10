// Chrome process-group teardown follows barkpark PR #36374.
// Keep in sync with tooling/chrome/process.mjs. The console export includes this copy.
import { execFileSync, spawn } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import { join } from "node:path";
import { setTimeout as pause } from "node:timers/promises";

const owned = new Map();

export function chromeProfile(prefix) {
  // Short paths also leave space for Chromium's Unix-domain sockets on macOS.
  return mkdtempSync(join("/tmp", prefix));
}

function removeProfile(profile) {
  rmSync(profile, { recursive: true, force: true, maxRetries: 3 });
}

function send(pgid, signal) {
  try {
    process.kill(-pgid, signal);
    return true;
  } catch (error) {
    if (error.code === "ESRCH") return false;
    // Darwin can report EPERM as Chrome's helpers exit. Use the process
    // listing for existence probes and still surface rejected signals to live groups.
    if (process.platform === "darwin" && error.code === "EPERM") {
      const alive = liveGroup(pgid).length > 0;
      if (signal === 0 || !alive) return alive;
    }
    throw error;
  }
}

function liveGroup(pgid) {
  return execFileSync("ps", ["-ww", "-axo", "pid=,pgid=,stat=,command="], {
    encoding: "utf8", maxBuffer: 16 * 1024 * 1024,
  }).split("\n").flatMap((row) => {
    const fields = row.match(/^\s*(\d+)\s+(\d+)\s+(\S+)\s+(.*)$/);
    return fields && Number(fields[2]) === pgid && !fields[3].startsWith("Z")
      ? [{ pid: Number(fields[1]), command: fields[4] }]
      : [];
  });
}

function groupExists(child, profile) {
  const pgid = child.pid;
  if (!pgid || !send(pgid, 0)) return false;
  // Until the leader has been reaped, its PID cannot have been reused.
  if (child.exitCode === null && child.signalCode === null) return true;
  const members = liveGroup(pgid);
  const leader = members.find(({ pid }) => pid === pgid);
  return members.length > 0 && (!leader || ` ${leader.command} `.includes(` --user-data-dir=${profile} `));
}

function cleanupOnExit() {
  for (const [child, { profile }] of owned) {
    try {
      try {
        if (groupExists(child, profile)) send(child.pid, "SIGKILL");
      } finally {
        removeProfile(profile);
      }
    } catch (error) {
      console.error(`Chrome cleanup failed for ${profile}: ${error.message}`);
      if (!process.exitCode) process.exitCode = 1;
    }
  }
}

const interrupt = () => exitWithSignal("SIGINT");
const terminate = () => exitWithSignal("SIGTERM");

function unregister() {
  process.removeListener("exit", cleanupOnExit);
  process.removeListener("uncaughtExceptionMonitor", cleanupOnExit);
  process.removeListener("SIGINT", interrupt);
  process.removeListener("SIGTERM", terminate);
}

function exitWithSignal(signal) {
  cleanupOnExit();
  owned.clear();
  unregister();
  if (!process.listenerCount(signal)) process.kill(process.pid, signal);
}

export function spawnChrome(bin, args, { profile, stdio }) {
  let child;
  try {
    child = spawn(bin, [
      `--user-data-dir=${profile}`, "--disable-breakpad", "--disable-crash-reporter",
      ...(process.platform === "darwin" ? ["--disable-features=MacAppCodeSignClone"] : []),
      ...args,
    ], { detached: true, stdio, env: { ...process.env, TMPDIR: "/tmp/" } });
  } catch (error) {
    removeProfile(profile);
    throw error;
  }
  if (!owned.size) {
    process.on("exit", cleanupOnExit);
    // Includes fatal unhandled rejections and preserves Node's default exit.
    process.on("uncaughtExceptionMonitor", cleanupOnExit);
    process.prependListener("SIGINT", interrupt);
    process.prependListener("SIGTERM", terminate);
  }
  owned.set(child, { profile });
  return child;
}

async function stopGroup(child, profile, { termMs, killMs, onEscalate }) {
  if (!groupExists(child, profile)) return;
  send(child.pid, "SIGTERM");
  const termDeadline = performance.now() + termMs;
  while (groupExists(child, profile) && performance.now() < termDeadline) await pause(50);
  if (!groupExists(child, profile)) return;
  onEscalate?.(child.pid);
  send(child.pid, "SIGKILL");
  const killDeadline = performance.now() + killMs;
  while (groupExists(child, profile) && performance.now() < killDeadline) await pause(50);
  if (groupExists(child, profile)) throw new Error(`Chrome process group ${child.pid} survived SIGKILL`);
}

export async function closeChrome(child, { termMs = 3000, killMs = 2000, onEscalate } = {}) {
  const entry = owned.get(child);
  if (!entry) return;
  entry.stopping ??= (async () => {
    await stopGroup(child, entry.profile, { termMs, killMs, onEscalate });
    removeProfile(entry.profile);
    owned.delete(child);
    if (!owned.size) unregister();
  })().catch((error) => {
    entry.stopping = undefined;
    throw error;
  });
  await entry.stopping;
}
