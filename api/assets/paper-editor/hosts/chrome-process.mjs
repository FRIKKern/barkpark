import { execFileSync, spawn } from "node:child_process";
import { lstatSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { basename, dirname, join } from "node:path";
import { setTimeout as pause } from "node:timers/promises";

const staleAfter = 30 * 60_000;
const owned = new Map();
const registry = (dir) => join(dir, "chrome-owner.json");
const removeProfile = (dir) => rmSync(dir, { recursive: true, force: true, maxRetries: 3 });
const validPid = (pid) => Number.isSafeInteger(pid) && pid > 1;

/** @param {number} pid @param {NodeJS.Signals | 0} signal */
function send(pid, signal, afterTerm = false) {
  try { process.kill(pid, signal); return true; } catch (error) {
    if (error.code === "ESRCH") return false;
    // macOS can report EPERM while a terminated group still contains zombies.
    if (afterTerm && error.code === "EPERM" && process.platform === "darwin") return true;
    throw error;
  }
}

function groupMembers(pid) {
  const rows = execFileSync("ps", ["-ww", "-axo", "pid=,pgid=,stat=,command="], {
    encoding: "utf8", maxBuffer: 16 * 1024 * 1024,
  });
  return rows.split("\n").flatMap((row) => {
    const m = row.match(/^\s*(\d+)\s+(\d+)\s+(\S+)\s+(.*)$/);
    return m && Number(m[2]) === pid && !m[3].startsWith("Z") ? [{ pid: Number(m[1]), command: m[4] }] : [];
  });
}

function marked(command, dir) {
  const flag = `--user-data-dir=${dir}`;
  return command.endsWith(` ${flag}`) || command.includes(` ${flag} `);
}

async function waitForGroup(pid, stopMs) {
  const deadline = performance.now() + stopMs;
  while (send(-pid, 0, true)) {
    const remaining = deadline - performance.now();
    if (remaining <= 0) return false;
    await pause(Math.min(50, remaining));
  }
  return true;
}

// On macOS, chrome_crashpad_handler leaves the group and exits on its own once Chrome is gone.
/** Stop the browser and its workers, including when the group leader has already exited. @param {number} pid */
async function stopChrome(pid, { stopMs = 5000 } = {}) {
  if (!validPid(pid)) throw new Error(`invalid Chrome process ID: ${pid}`);
  if (!send(-pid, "SIGTERM") || await waitForGroup(pid, stopMs)) return;
  if (!send(-pid, "SIGKILL", true) || await waitForGroup(pid, stopMs)) return;
  if (!groupMembers(pid).length) return;
  throw new Error(`Chrome process group ${pid} did not exit`);
}

function cleanupOnExit() {
  for (const [dir, { child }] of owned) {
    try {
      const pid = child.pid;
      if (pid) {
        if (child.exitCode === null && child.signalCode === null) {
          // The unreaped leader's PID cannot have been reused.
          send(-pid, "SIGKILL", true);
        } else {
          const members = groupMembers(pid);
          const leader = members.find((member) => member.pid === pid);
          if (members.length && (!leader || marked(leader.command, dir))) send(-pid, "SIGKILL", true);
        }
      }
      removeProfile(dir);
    } catch (error) {
      console.error(`Chrome exit cleanup failed for ${dir}: ${error.message}`);
      if (!process.exitCode) process.exitCode = 1;
    }
  }
}

const interrupt = () => exitWithSignal("SIGINT");
const terminate = () => exitWithSignal("SIGTERM");

function unregister() {
  process.removeListener("exit", cleanupOnExit);
  process.removeListener("SIGINT", interrupt);
  process.removeListener("SIGTERM", terminate);
}

/** @param {"SIGINT" | "SIGTERM"} signal */
function exitWithSignal(signal) {
  cleanupOnExit();
  owned.clear();
  unregister();
  if (!process.listenerCount(signal)) process.kill(process.pid, signal);
}

/** @param {import("node:child_process").ChildProcess} child */
function ownChrome(dir, child) {
  if (!owned.size) {
    process.on("exit", cleanupOnExit);
    process.on("SIGINT", interrupt);
    process.on("SIGTERM", terminate);
  }
  owned.set(dir, { child, stopping: undefined });
  if (child.pid) {
    writeFileSync(registry(dir), JSON.stringify({ owner: process.pid, pid: child.pid }));
  }
}

function releaseProfile(dir) {
  owned.delete(dir);
  if (!owned.size) unregister();
}

async function closeOwnedChrome(dir, pid, options = {}) {
  const entry = owned.get(dir);
  if (!entry || entry.child.pid !== pid) return;
  entry.stopping ??= (async () => {
    if (pid) await stopChrome(pid, options);
    removeProfile(dir);
    releaseProfile(dir);
  })().catch((error) => {
    entry.stopping = undefined;
    throw error;
  });
  await entry.stopping;
}

// A SIGKILLed parent cannot clean up its Chrome. On the next launch, reclaim
// orphaned profiles at least 30 minutes old, using our registry and the exact profile flag.
function reapStaleChrome(prefix) {
  const root = dirname(prefix);
  for (const entry of readdirSync(root, { withFileTypes: true })) {
    if (!entry.isDirectory() || !entry.name.startsWith(basename(prefix))) continue;
    const dir = join(root, entry.name);
    const file = registry(dir);
    try {
      const stat = lstatSync(file);
      if (!stat.isFile() || stat.uid !== process.getuid() || Date.now() - stat.mtimeMs < staleAfter) continue;
      const contents = readFileSync(file, "utf8");
      const { owner, pid } = JSON.parse(contents);
      if (!validPid(owner) || !validPid(pid) || send(owner, 0)) continue;
      const lock = join(dir, ".reaping-chrome");
      try { mkdirSync(lock); } catch (error) {
        if (error.code === "EEXIST" || error.code === "ENOENT") continue;
        throw error;
      }
      let removed = false;
      try {
        if (readFileSync(file, "utf8") !== contents) continue;
        const members = groupMembers(pid);
        const leader = members.find((member) => member.pid === pid);
        const matches = leader ? marked(leader.command, dir) : members.some((m) => marked(m.command, dir));
        if (members.length && !matches) continue;
        if (members.length) send(-pid, "SIGKILL", true);
        removeProfile(dir);
        removed = true;
      } finally {
        if (!removed) rmSync(lock, { force: true, recursive: true });
      }
    } catch (error) {
      if (!["ENOENT", "ESRCH", "EACCES", "EPERM"].includes(error.code) && !(error instanceof SyntaxError)) throw error;
    }
  }
}

const profilePrefix = "/tmp/portable-doc-chrome-";

export function openChromeProcess(path, args, stdio) {
  reapStaleChrome(profilePrefix);
  const profile = mkdtempSync(profilePrefix);
  let child;
  try {
    child = spawn(path, [
      `--user-data-dir=${profile}`,
      "--disable-breakpad",
      "--disable-crash-reporter",
      "--disable-features=MacAppCodeSignClone",
      ...args,
    ], { detached: true, stdio, env: { ...process.env, TMPDIR: "/tmp/" } });
    // Capture both spawn errors and normal exits before any caller starts awaiting readiness.
    const exited = new Promise((resolve) => {
      child.once("error", (error) => resolve({ error }));
      child.once("close", (code, signal) => resolve({ code, signal }));
    });
    ownChrome(profile, child);
    return { child, exited, close: () => closeOwnedChrome(profile, child.pid) };
  } catch (error) {
    if (child) {
      if (child.pid) send(-child.pid, "SIGKILL", true);
      releaseProfile(profile);
    }
    removeProfile(profile);
    throw error;
  }
}

export async function dumpChromeDom(path, args, { maxBuffer, timeout = 60_000 }) {
  const browser = openChromeProcess(path, ["--headless", "--dump-dom", ...args], ["ignore", "pipe", "pipe"]);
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
