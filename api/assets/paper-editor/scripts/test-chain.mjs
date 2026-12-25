import { spawn } from "node:child_process";
import { closeSync, fstatSync, mkdtempSync, openSync, readSync, readdirSync, realpathSync, rmSync } from "node:fs";
import { availableParallelism, constants, tmpdir } from "node:os";
import { dirname, join, sep } from "node:path";
import { fileURLToPath } from "node:url";

const SELF = fileURLToPath(import.meta.url);
const PKG = join(dirname(SELF), "..");

export const FIRST = [
  "src/__test_chain_census.mjs",
  "src/__path_filter_scan.test.mjs",
  "src/__rig.test.mjs",
  "src/__smoke.mjs",
];

// Run last, one at a time: each fails when a busy machine slows it down.
export const ALONE = [
  "src/__record_replay.test.mjs", // stops its recorder after 60 s; it takes about 24
  "src/canvas/__live_remote_mounted.test.mjs", // one remote edit, once, under 300 ms
  "src/canvas/__undo_beside_others_mounted.test.mjs", // one undo, once, under about 150 ms
  "src/canvas/__wikilink_live_title_mounted.test.mjs", // a key under 16 ms; it takes about 5
];

export const isTest = (path) => /(^|\/)__[^/]*\.test\.mjs$/.test(path);

export function chain(pkg = PKG) {
  const found = readdirSync(join(pkg, "src"), { recursive: true })
    .map((rel) => `src/${rel.split(sep).join("/")}`)
    .filter((path) => isTest(path) && !FIRST.includes(path))
    .sort();
  return [...FIRST, ...found];
}

export const workers = (cores) => Math.max(1, Math.min(4, cores));

// Every running test, by file. Each leads its own process group, so stopping it also
// stops what it started.
const live = new Map();
let stopping = false;

function signalGroup(pid, signal) {
  try {
    return process.kill(-pid, signal);
  } catch {
    return false;
  }
}

// A file, not a pipe: stdout and stderr stay in the order they were written, and a
// process the test leaves behind cannot hold the chain up. It has no name on disk once open.
function openOutput() {
  const dir = mkdtempSync(join(tmpdir(), "bp-test-chain-"));
  try {
    return openSync(join(dir, "out"), "a+");
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

function readOutput(fd) {
  const bytes = Buffer.alloc(fstatSync(fd).size);
  let at = 0;
  for (let n; at < bytes.length && (n = readSync(fd, bytes, at, bytes.length - at, at)) > 0; ) at += n;
  const text = bytes.toString("utf8", 0, at);
  return text === "" || text.endsWith("\n") ? text : `${text}\n`;
}

async function runFile(file) {
  const started = performance.now();
  let fd, output = "", end;
  try {
    fd = openOutput();
    end = await new Promise((resolve) => {
      const child = spawn(process.execPath, [file], { cwd: PKG, stdio: ["ignore", fd, fd], detached: true });
      if (child.pid) live.set(file, { pid: child.pid, fd });
      child.once("error", (error) => resolve({ error }));
      child.once("exit", (status, signal) => resolve({ status, signal }));
    });
    output = readOutput(fd);
  } catch (error) {
    end = { error };
  }
  if (stopping) return new Promise(() => {}); // stop() prints what there is and exits
  live.delete(file);
  if (fd !== undefined) closeSync(fd);
  const seconds = (performance.now() - started) / 1000;
  const why = end.error ? `could not start: ${end.error.message}` : end.signal ? `was killed by ${end.signal}` : end.status === 0 ? null : `exited ${end.status}`;
  process.stdout.write(`npm test: ${file} ${why ?? "passed"} (${seconds.toFixed(1)} s)\n${output}`);
  return { file, seconds, why, code: end.status || 1 };
}

async function stop(signal) {
  if (stopping) return;
  stopping = true;
  const tests = [...live];
  for (const [, { pid }] of tests) signalGroup(pid, "SIGTERM");
  const deadline = performance.now() + 2000;
  while (performance.now() < deadline && tests.some(([, { pid }]) => signalGroup(pid, 0))) await new Promise((resolve) => setTimeout(resolve, 20));
  for (const [, { pid }] of tests) signalGroup(pid, "SIGKILL");
  live.clear();
  for (const [file, { fd }] of tests) process.stdout.write(`npm test: ${file} was still running\n${readOutput(fd)}`);
  console.error(`npm test: stopped by ${signal}`);
  process.exit(128 + constants.signals[signal]);
}

async function runChain(files) {
  const results = new Map();
  const runAll = async (queue, count) => {
    const rest = [...queue];
    const worker = async () => {
      while (rest.length > 0) {
        const result = await runFile(rest.shift());
        results.set(result.file, result);
      }
    };
    await Promise.all(Array.from({ length: count }, worker));
  };
  const reds = () => files.map((file) => results.get(file)).filter((result) => result?.why);

  // The rest means nothing while one of these is red, so they stop the chain. After
  // them every file runs, red or not: a stop would hide the next red until the next round.
  for (const file of FIRST) if (reds().length === 0) await runAll([file], 1);
  if (reds().length === 0) {
    await runAll(files.filter((file) => !FIRST.includes(file) && !ALONE.includes(file)), workers(availableParallelism()));
    await runAll(files.filter((file) => ALONE.includes(file)), 1);
  }

  const slowest = [...results.values()].sort((a, b) => b.seconds - a.seconds).slice(0, 10);
  console.log(`npm test: the ${slowest.length} slowest`);
  for (const { file, seconds } of slowest) console.log(`  ${seconds.toFixed(1).padStart(6)} s  ${file}`);

  const red = reds();
  if (red.length > 0) {
    console.error(`npm test: ${red.length} failed, ${files.length - results.size} not run, of ${files.length} files`);
    for (const { file, why } of red) console.error(`npm test: ${file} ${why}`);
    return red[0].code;
  }
  if (results.size !== files.length) {
    console.error(`npm test: only ${results.size} of ${files.length} files ran`);
    return 1;
  }
  console.log(`npm test: ${files.length} files passed`);
  return 0;
}

if (process.argv[1] && realpathSync(process.argv[1]) === SELF) {
  const args = process.argv.slice(2);
  const list = args.length === 1 && args[0] === "--list";
  if (args.length > 0 && !list) {
    console.error(`npm test: unknown arguments ${JSON.stringify(args)}; usage: node scripts/test-chain.mjs [--list]`);
    process.exit(2);
  }
  const files = chain();
  if (list) {
    console.log(files.join("\n"));
    process.exit(0);
  }
  const gone = ALONE.filter((file) => !files.includes(file));
  if (gone.length > 0) {
    for (const file of gone) console.error(`npm test: ${file} is in ALONE but is not a test file on disk; fix ALONE in scripts/test-chain.mjs`);
    process.exit(1);
  }
  for (const signal of ["SIGINT", "SIGTERM", "SIGHUP"]) process.on(signal, () => stop(signal));
  process.on("exit", () => { for (const { pid } of live.values()) signalGroup(pid, "SIGKILL"); });
  process.exitCode = await runChain(files);
}
