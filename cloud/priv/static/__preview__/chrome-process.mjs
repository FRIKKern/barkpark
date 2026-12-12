// Standalone Chrome process-group launcher for the console export.
// Keep in sync with tooling/chrome/process.mjs. The console export includes this copy.
import { execFileSync, spawn } from "node:child_process";
import { lstatSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from "node:fs";
import { basename, dirname, join } from "node:path";
import { setTimeout as pause } from "node:timers/promises";
import { assertBrowserAllowed } from "./no-browser.mjs";

const staleAfter = 30 * 60_000;
const owned = new Map();
const registry = (profile) => join(profile, "chrome-owner.json");
const validPid = (pid) => Number.isSafeInteger(pid) && pid > 1;

// Every launch gets these. Without a usable login keychain (a moved HOME, a
// locked keychain, no UI session) Chrome waits forever on a keychain prompt it
// cannot show; the mock keychain never asks (supervision #302).
export const CHROME_BASE_ARGS = Object.freeze(["--disable-breakpad", "--disable-crash-reporter", "--use-mock-keychain"]);
// Limit for the launch itself: a DevTools launch must write DevToolsActivePort in
// time. It is the caller's own wait, never below this floor: loaded hosted runners
// can take well over 15 s to start Chrome.
export const CHROME_LAUNCH_MS = 60_000;

export function chromeProfile(prefix) {
  // Refuse on a no-browser machine before the profile or any process exists.
  assertBrowserAllowed();
  // Short paths also leave space for Chromium's Unix-domain sockets on macOS.
  const path = join("/tmp", prefix);
  reapStaleChrome(path);
  return mkdtempSync(path);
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

function marked(command, profile) {
  return ` ${command} `.includes(` --user-data-dir=${profile} `);
}

function groupExists(child, profile) {
  const pgid = child.pid;
  if (!pgid || !send(pgid, 0)) return false;
  // Until the leader has been reaped, its PID cannot have been reused.
  if (child.exitCode === null && child.signalCode === null) return true;
  const members = liveGroup(pgid);
  const leader = members.find(({ pid }) => pid === pgid);
  return members.length > 0 && (!leader || marked(leader.command, profile));
}

function ownerExists(pid) {
  try {
    process.kill(pid, 0);
    return true;
  } catch (error) {
    if (error.code === "ESRCH") return false;
    throw error;
  }
}

// A SIGKILLed owner cannot clean up. On the next launch with the same prefix,
// reclaim profiles at least 30 minutes old whose registry and group still match.
function reapStaleChrome(prefix) {
  const root = dirname(prefix);
  for (const entry of readdirSync(root, { withFileTypes: true })) {
    if (!entry.isDirectory() || !entry.name.startsWith(basename(prefix))) continue;
    const profile = join(root, entry.name);
    const file = registry(profile);
    try {
      const stat = lstatSync(file);
      if (!stat.isFile() || stat.uid !== process.getuid() || Date.now() - stat.mtimeMs < staleAfter) continue;
      const contents = readFileSync(file, "utf8");
      const { owner, pid } = JSON.parse(contents) ?? {};
      if (!validPid(owner) || !validPid(pid) || ownerExists(owner)) continue;
      const lock = join(profile, ".reaping-chrome");
      try {
        mkdirSync(lock);
      } catch (error) {
        if (error.code === "EEXIST" || error.code === "ENOENT") continue;
        throw error;
      }
      let removed = false;
      try {
        if (readFileSync(file, "utf8") !== contents) continue;
        const members = liveGroup(pid);
        const leader = members.find((member) => member.pid === pid);
        const matches = leader ? marked(leader.command, profile) : members.some((member) => marked(member.command, profile));
        if (members.length && !matches) continue;
        if (members.length) send(pid, "SIGKILL");
        removeProfile(profile);
        removed = true;
      } finally {
        if (!removed) rmSync(lock, { force: true, recursive: true });
      }
    } catch (error) {
      if (!["ENOENT", "ESRCH", "EACCES", "EPERM"].includes(error.code) && !(error instanceof SyntaxError)) throw error;
    }
  }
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
// A closed terminal or agent pty hangs up the owner, not Chrome: it runs in a session of its own.
const hangup = () => exitWithSignal("SIGHUP");

function unregister() {
  process.removeListener("exit", cleanupOnExit);
  process.removeListener("uncaughtExceptionMonitor", cleanupOnExit);
  process.removeListener("SIGINT", interrupt);
  process.removeListener("SIGTERM", terminate);
  process.removeListener("SIGHUP", hangup);
}

function exitWithSignal(signal) {
  cleanupOnExit();
  owned.clear();
  unregister();
  if (!process.listenerCount(signal)) process.kill(process.pid, signal);
}

// Past the limit the group is killed through closeChrome (SIGTERM, then SIGKILL)
// and the child emits an "error" naming the step; with no listener it is printed.
function watchLaunch(child, profile, launchMs) {
  const started = performance.now();
  const timer = setInterval(() => {
    // A Chrome that exited, or is already being closed, is no longer launching.
    const entry = owned.get(child);
    if (child.exitCode !== null || child.signalCode !== null || !entry || entry.stopping) return clearInterval(timer);
    if (statSync(join(profile, "DevToolsActivePort"), { throwIfNoEntry: false })?.size) return clearInterval(timer);
    if (performance.now() - started < launchMs) return;
    clearInterval(timer);
    const error = new Error(`Chrome timed out at launch: no DevTools endpoint (DevToolsActivePort) within ${launchMs} ms; its process group is killed`);
    Object.assign(error, { code: "CHROME_LAUNCH_TIMEOUT", step: "DevTools endpoint" });
    child.launchError = error;
    closeChrome(child).catch((cleanup) => console.error(`Chrome cleanup after the launch timeout failed: ${cleanup.message}`));
    if (child.listenerCount("error")) child.emit("error", error);
    else console.error(error.message);
  }, 50);
  timer.unref();
}

// launchMs: the caller's own launch wait. launchFloorMs exists so tests can inject a short limit.
export function spawnChrome(bin, args, { profile, stdio, launchMs = 0, launchFloorMs = CHROME_LAUNCH_MS }) {
  assertBrowserAllowed();
  let child;
  try {
    child = spawn(bin, [
      `--user-data-dir=${profile}`, ...CHROME_BASE_ARGS,
      ...(process.platform === "darwin" ? ["--disable-features=MacAppCodeSignClone"] : []),
      ...args,
    ], { detached: true, stdio, env: { ...process.env, TMPDIR: "/tmp/" } });
    if (child.pid) writeFileSync(registry(profile), JSON.stringify({ owner: process.pid, pid: child.pid }));
  } catch (error) {
    try {
      if (child?.pid) send(child.pid, "SIGKILL");
    } finally {
      removeProfile(profile);
    }
    throw error;
  }
  if (!owned.size) {
    process.on("exit", cleanupOnExit);
    // Includes fatal unhandled rejections and preserves Node's default exit.
    process.on("uncaughtExceptionMonitor", cleanupOnExit);
    process.prependListener("SIGINT", interrupt);
    process.prependListener("SIGTERM", terminate);
    process.prependListener("SIGHUP", hangup);
  }
  owned.set(child, { profile });
  if (args.some((arg) => arg.startsWith("--remote-debugging-port"))) watchLaunch(child, profile, Math.max(launchMs, launchFloorMs));
  return child;
}

// On macOS, chrome_crashpad_handler runs outside Chrome's group with PPID 1
// and the default Crashpad database. Group teardown and its proofs cannot see
// that process. It exits on its own once its browser goes away.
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

export function openChromeProcess(bin, args, stdio) {
  const profile = chromeProfile("portable-doc-chrome-");
  const child = spawnChrome(bin, args, { profile, stdio });
  // Capture spawn errors and normal exits before callers await readiness.
  const exited = new Promise((resolve) => {
    child.once("error", (error) => resolve({ error }));
    child.once("close", (code, signal) => resolve({ code, signal }));
  });
  return { child, exited, close: () => closeChrome(child, { termMs: 5000 }) };
}

export async function dumpChromeDom(bin, args, { maxBuffer, timeout = 60_000 }) {
  const browser = openChromeProcess(bin, ["--headless", "--dump-dom", ...args], ["ignore", "pipe", "pipe"]);
  const { child, exited } = browser;
  const chunks = [];
  let bytes = 0;
  let stderr = "";
  child.stderr.setEncoding("utf8");
  child.stderr.on("data", (text) => { stderr = (stderr + text).slice(-16_384); });
  let timer;
  try {
    const limited = new Promise((_, reject) => {
      child.stdout.on("data", (chunk) => {
        bytes += chunk.length;
        if (bytes > maxBuffer) reject(new Error("Chrome output exceeded the buffer limit"));
        else chunks.push(chunk);
      });
      timer = setTimeout(() => reject(new Error(`Chrome did not dump the DOM within ${timeout} ms`)), timeout);
    });
    const { code, signal, error } = await Promise.race([exited, limited]);
    if (error) throw error;
    if (code !== 0) throw new Error(`Chrome dump failed (${signal ?? code})\n${stderr}`.trimEnd());
    return Buffer.concat(chunks).toString("utf8");
  } finally {
    clearTimeout(timer);
    await browser.close();
  }
}
