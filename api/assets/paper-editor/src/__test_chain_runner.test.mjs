// __test_chain_runner.test.mjs — what scripts/test-chain.mjs does with its chain: it runs
// every file once. FIRST goes first, in order, one at a time, and a red there stops the
// chain. Then the rest go side by side, one per core and at most four, and last ALONE, one
// at a time; there every file runs, and each red is named at the end. The exit code is the
// first red's. A file's output is printed whole, and a stopped chain leaves no test
// running. The census pins chain(); this pins the loop around it, and that the census
// itself goes red on a package.json that dodges the runner.
//
// Each scene copies the runner into a fresh package under the temp folder whose path has
// a space, a % and a non-ASCII letter, with logging stub tests at every depth, and runs it
// from another folder (the runner must set the cwd itself). src/Upper sorts before
// src/__a but is listed after it, so the order is the runner's sort, not the folder's.
// The temp folder is removed after every scene, red or green.
// Run: node src/__test_chain_runner.test.mjs   (or: npm test)

import assert from "node:assert/strict";
import { spawn, spawnSync } from "node:child_process";
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { ALONE, FIRST, isTest, workers } from "../scripts/test-chain.mjs";

const RUNNER = fileURLToPath(new URL("../scripts/test-chain.mjs", import.meta.url));
const CENSUS = fileURLToPath(new URL("./__test_chain_census.mjs", import.meta.url));
const TOGETHER = ["src/Upper/__k.test.mjs", "src/__a.test.mjs", "src/__m.test.mjs", "src/canvas/__b.test.mjs", "src/canvas/__z.test.mjs", "src/deep/x/__q.test.mjs"];
const REST = [...TOGETHER, ...ALONE].sort();
const ORDER = [...FIRST, ...REST];

let failures = 0;
async function scene(name, fn) {
  try {
    await fn();
    console.log(`PASS  ${name}`);
  } catch (e) {
    failures += 1;
    console.log(`FAIL  ${name}\n      ${e.message.split("\n").slice(0, 6).join(" | ")}`);
  }
}

async function inPackage(plant, play) {
  const root = mkdtempSync(join(tmpdir(), "bp test chain %ø-"));
  try {
    const pkg = join(root, "pkg");
    const log = join(root, "ran.log");
    mkdirSync(join(pkg, "scripts"), { recursive: true });
    writeFileSync(join(pkg, "scripts/test-chain.mjs"), readFileSync(RUNNER));
    for (const file of [...ORDER, "src/__helper.mjs", "src/canvas/notes.test.mjs", "src/__x.test.js"]) {
      mkdirSync(join(pkg, dirname(file)), { recursive: true });
      writeFileSync(join(pkg, file), `import { appendFileSync } from "node:fs";\nappendFileSync(${JSON.stringify(log)}, ${JSON.stringify(`${file}\n`)});\n${plant[file] ?? ""}\n`);
    }
    return await play({ root, pkg, ran: () => (existsSync(log) ? readFileSync(log, "utf8").split("\n").filter(Boolean) : []) });
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
}

const run = (script, cwd) => spawnSync(process.execPath, [script], { cwd, encoding: "utf8" });

// The chain on a machine that says it has this many cores.
function withCores(cores, { root, pkg }) {
  const preload = join(root, "cores.mjs");
  writeFileSync(preload, `import os from "node:os";\nimport { syncBuiltinESMExports } from "node:module";\nos.availableParallelism = () => ${cores};\nsyncBuiltinESMExports();\n`);
  return ["--import", pathToFileURL(preload).href, join(pkg, "scripts/test-chain.mjs")];
}
const runOn = (cores, at) => spawnSync(process.execPath, withCores(cores, at), { cwd: at.root, encoding: "utf8" });

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const SLEEP = "const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));";
// Planted in a stub: go on when `count` stubs have come this far, or exit 99.
const meet = (count) => `
import { readdirSync as meetRead, mkdirSync as meetDir, writeFileSync as meetWrite } from "node:fs";
${SLEEP}
meetDir("met", { recursive: true });
meetWrite("met/" + process.pid, "");
for (let i = 0; meetRead("met").length < ${count}; i++) { if (i > 1500) process.exit(99); await sleep(20); }
`;
const lastLine = (text) => text.trim().split("\n").at(-1);

// FIRST in order, then the files that go together in any order, then ALONE in order; each once.
function assertRanAll(ran) {
  assert.deepEqual(ran.slice(0, FIRST.length), FIRST, "FIRST went first, in order");
  assert.deepEqual(ran.slice(FIRST.length, -ALONE.length).sort(), TOGETHER, "then each of the others once (no helper, no file not named __*.test.mjs)");
  assert.deepEqual(ran.slice(-ALONE.length), ALONE, "ALONE went last, in order");
}

await scene("all pass: every test file runs once, FIRST, then the rest, then ALONE, from the package root; exit 0 and a count", () => {
  return inPackage({ "src/canvas/__b.test.mjs": `if (!process.cwd().endsWith("pkg")) process.exit(7);` }, ({ root, pkg, ran }) => {
    const r = run(join(pkg, "scripts/test-chain.mjs"), root);
    assert.equal(r.status, 0, r.stderr);
    assertRanAll(ran());
    assert.equal(r.stdout.trim().split("\n").at(-1), `npm test: ${ORDER.length} files passed`);
  });
});

await scene("one test per core, never fewer than one or more than four", () => {
  assert.deepEqual([0, 1, 2, 3, 4, 5, 64].map(workers), [1, 1, 2, 3, 4, 4, 4]);
});

for (const [cores, together] of [[1, 1], [3, 3], [64, 4]]) {
  await scene(`on ${cores} core${cores === 1 ? "" : "s"}, ${together} at a time; FIRST and ALONE have the machine to themselves`, () => {
    const spans = (file) => `import { appendFileSync as mark } from "node:fs";
      mark("spans.log", "+ ${file}\\n");
      ${TOGETHER.slice(0, together).includes(file) ? meet(together) : SLEEP}
      await sleep(100);
      mark("spans.log", "- ${file}\\n");`;
    return inPackage(Object.fromEntries(ORDER.map((file) => [file, spans(file)])), (at) => {
      const r = runOn(cores, at);
      assert.equal(r.status, 0, r.stderr);
      assertRanAll(at.ran());
      const running = new Set();
      let most = 0;
      for (const line of readFileSync(join(at.pkg, "spans.log"), "utf8").trim().split("\n")) {
        const file = line.slice(2);
        if (line[0] === "-") { running.delete(file); continue; }
        running.add(file);
        most = Math.max(most, running.size);
        if (!TOGETHER.includes(file)) assert.deepEqual([...running], [file], "nothing ran beside it");
      }
      assert.equal(most, together);
    });
  });
}

await scene("a red file in FIRST (src/__path_filter_scan.test.mjs) stops the chain there, with its code and its name", () => {
  const file = "src/__path_filter_scan.test.mjs";
  return inPackage({ [file]: "process.exit(3)" }, ({ root, pkg, ran }) => {
    const r = run(join(pkg, "scripts/test-chain.mjs"), root);
    assert.equal(r.status, 3);
    assert.deepEqual(ran(), ORDER.slice(0, ORDER.indexOf(file) + 1), "nothing after it ran");
    assert.equal(lastLine(r.stderr), `npm test: ${file} exited 3`);
    assert.doesNotMatch(r.stdout, /files passed/);
  });
});

for (const [file, plant, code, why] of [
  ["src/__m.test.mjs", "process.exit(4)", 4, "exited 4"],
  ["src/canvas/__b.test.mjs", "throw new Error('boom')", 1, "exited 1"],
  ["src/deep/x/__q.test.mjs", "process.exit(5)", 5, "exited 5"],
  [ALONE.at(-1), "process.exit(6)", 6, "exited 6"],
  ["src/canvas/__b.test.mjs", `process.kill(process.pid, "SIGKILL")`, 1, "was killed by SIGKILL"],
  ["src/canvas/__b.test.mjs", `process.kill(process.pid, "SIGTERM")`, 1, "was killed by SIGTERM"],
]) {
  await scene(`a later file that ${why} (${file}): the others run, and the chain exits ${code} and names it`, () => {
    return inPackage({ [file]: plant }, ({ root, pkg, ran }) => {
      const r = run(join(pkg, "scripts/test-chain.mjs"), root);
      assert.equal(r.status, code);
      assertRanAll(ran());
      assert.deepEqual(r.stderr.trim().split("\n"), [`npm test: 1 failed, 0 not run, of ${ORDER.length} files`, `npm test: ${file} ${why}`]);
      assert.doesNotMatch(r.stdout, /files passed/);
    });
  });
}

await scene("two red at the same moment: both are named, in chain order, with the first one's code", () => {
  return inPackage({ [TOGETHER[0]]: `${meet(2)}\nawait sleep(200); process.exit(7);`, [TOGETHER[1]]: `${meet(2)}\nprocess.exit(8);` }, (at) => {
    const r = runOn(2, at);
    assert.equal(r.status, 7);
    assertRanAll(at.ran());
    assert.deepEqual(r.stderr.trim().split("\n"), [`npm test: 2 failed, 0 not run, of ${ORDER.length} files`, `npm test: ${TOGETHER[0]} exited 7`, `npm test: ${TOGETHER[1]} exited 8`]);
    assert.doesNotMatch(r.stdout, /files passed/);
  });
});

await scene("two that write in turn, on stdout and stderr: each one's output is whole, in order, under its name", () => {
  const chatter = (name) => `${meet(2)}\nfor (let i = 0; i < 20; i++) { console.log("${name} out " + i); console.error("${name} err " + i); await sleep(10); }\nprocess.stdout.write("${name} end");`;
  return inPackage({ [TOGETHER[0]]: chatter("k"), [TOGETHER[1]]: chatter("a") }, (at) => {
    const r = runOn(2, at);
    assert.equal(r.status, 0, r.stderr);
    const lines = r.stdout.split("\n");
    for (const [file, name] of [[TOGETHER[0], "k"], [TOGETHER[1], "a"]]) {
      const from = lines.findIndex((line) => line.startsWith(`npm test: ${file} passed (`));
      assert.deepEqual(lines.slice(from + 1, from + 42), [...Array.from({ length: 20 }, (_, i) => [`${name} out ${i}`, `${name} err ${i}`]).flat(), `${name} end`]);
      assert.match(lines[from + 42], /^npm test: /, "the next file starts on its own line");
    }
  });
});

await scene("the time of every file, and the ten slowest at the end, slowest first", () => {
  return inPackage({ "src/__m.test.mjs": `${SLEEP}\nawait sleep(1500);` }, ({ root, pkg }) => {
    const r = run(join(pkg, "scripts/test-chain.mjs"), root);
    assert.equal(r.status, 0, r.stderr);
    const timed = [...r.stdout.matchAll(/^npm test: (\S+) passed \(\d+\.\d s\)$/gm)].map(([, file]) => file);
    assert.deepEqual(timed.sort(), [...ORDER].sort());
    const lines = r.stdout.trim().split("\n");
    const top = lines.slice(lines.indexOf("npm test: the 10 slowest") + 1, -1).map((line) => line.trim().split(/ s +/));
    assert.equal(top.length, 10);
    assert.equal(top[0][1], "src/__m.test.mjs");
    const seconds = top.map(([s]) => Number(s));
    assert.deepEqual(seconds, [...seconds].sort((a, b) => b - a));
  });
});

const alive = (pid) => {
  try {
    return process.kill(pid, 0);
  } catch {
    return false;
  }
};
for (const [signal, code] of [["SIGINT", 130], ["SIGTERM", 143], ["SIGHUP", 129]]) {
  await scene(`${signal} to the chain: exit ${code}, the running tests and what they started are gone, nothing new starts`, () => {
    // Each of the two starts a child that will not stop when asked, and never ends.
    const never = `import { spawn } from "node:child_process";
      import { appendFileSync as note } from "node:fs";
      const child = spawn(process.execPath, ["-e", "process.on('SIGTERM', () => {}); console.log('up'); setInterval(() => {}, 1000)"], { stdio: ["ignore", "pipe", "inherit"] });
      child.stdout.once("data", () => { console.log("waiting"); note("pids.log", process.pid + "\\n" + child.pid + "\\n"); });
      setInterval(() => {}, 1000);`;
    return inPackage({ [TOGETHER[0]]: never, [TOGETHER[1]]: never }, async (at) => {
      const chain = spawn(process.execPath, withCores(2, at), { cwd: at.root, stdio: ["ignore", "pipe", "pipe"] });
      const out = { stdout: "", stderr: "" };
      for (const name of ["stdout", "stderr"]) chain[name].setEncoding("utf8").on("data", (text) => { out[name] += text; });
      const ended = new Promise((resolve) => chain.once("close", (status, killer) => resolve([status, killer])));
      const log = join(at.pkg, "pids.log");
      const pids = () => (existsSync(log) ? readFileSync(log, "utf8").trim().split("\n").map(Number) : []);
      try {
        for (let i = 0; pids().length < 4 && i < 1500; i++) await sleep(20);
        assert.equal(pids().length, 4, "both tests and their children are up");
        chain.kill(signal);
        const end = await Promise.race([ended, sleep(20_000).then(() => "still running")]);
        assert.deepEqual(end, [code, null]);
        for (let i = 0; pids().some(alive) && i < 100; i++) await sleep(20); // the system takes a moment to clear them
        assert.deepEqual(pids().filter(alive), [], "none of them is left");
        assert.deepEqual(at.ran().sort(), [...FIRST, TOGETHER[0], TOGETHER[1]].sort());
        for (const file of TOGETHER.slice(0, 2)) assert.ok(out.stdout.includes(`npm test: ${file} was still running\nwaiting\n`), out.stdout);
        assert.equal(lastLine(out.stderr), `npm test: stopped by ${signal}`);
        assert.doesNotMatch(out.stdout, /files passed/);
      } finally {
        for (const pid of [chain.pid, ...pids()]) if (alive(pid)) process.kill(pid, "SIGKILL");
      }
    });
  });
}

await scene("a file in ALONE that is not on disk: red, it is named, and nothing runs", () => {
  return inPackage({}, ({ root, pkg, ran }) => {
    rmSync(join(pkg, ALONE[1]));
    const r = run(join(pkg, "scripts/test-chain.mjs"), root);
    assert.equal(r.status, 1);
    assert.ok(r.stderr.startsWith(`npm test: ${ALONE[1]} is in ALONE but is not a test file on disk`), r.stderr);
    assert.deepEqual(ran(), []);
  });
});

await scene("run through an absolute symlink to the runner: the whole chain still runs", () => {
  return inPackage({}, ({ root, pkg, ran }) => {
    const link = join(root, "link to runner.mjs");
    symlinkSync(join(pkg, "scripts/test-chain.mjs"), link);
    const r = run(link, root);
    assert.equal(r.status, 0, r.stderr);
    assertRanAll(ran());
  });
});

await scene("a test file that cannot start (node gone mid-chain) fails the chain, exit 1, and names it", () => {
  return inPackage({}, ({ root, pkg, ran }) => {
    const node = join(root, "node copy");
    copyFileSync(process.execPath, node);
    writeFileSync(join(pkg, FIRST[0]), `import { unlinkSync } from "node:fs";\nunlinkSync(${JSON.stringify(node)});\n`);
    const r = spawnSync(node, [join(pkg, "scripts/test-chain.mjs")], { cwd: root, encoding: "utf8" });
    assert.equal(r.status, 1, r.stderr);
    assert.deepEqual(ran(), []);
    assert.match(r.stderr.trim().split("\n").at(-1), new RegExp(`^npm test: ${FIRST[1]} could not start: `));
  });
});

await scene("node gone while the others run: every file left is red, and the chain exits 1", () => {
  return inPackage({}, (at) => {
    const node = join(at.root, "node copy");
    copyFileSync(process.execPath, node);
    writeFileSync(join(at.pkg, TOGETHER[0]), `import { unlinkSync } from "node:fs";\nunlinkSync(${JSON.stringify(node)});\n`);
    const r = spawnSync(node, withCores(1, at), { cwd: at.root, encoding: "utf8" });
    assert.equal(r.status, 1, r.stderr);
    assert.deepEqual(at.ran(), FIRST);
    const [count, ...reds] = r.stderr.trim().split("\n");
    assert.equal(count, `npm test: ${REST.length - 1} failed, 0 not run, of ${ORDER.length} files`);
    assert.deepEqual(reds.map((line) => line.split(" could not start: ")[0]), REST.slice(1).map((file) => `npm test: ${file}`));
  });
});

await scene("imported from node -e, the runner runs nothing and does not throw", () => {
  return inPackage({}, ({ root, pkg, ran }) => {
    const r = spawnSync(process.execPath, ["--input-type=module", "-e", `await import(${JSON.stringify(pathToFileURL(join(pkg, "scripts/test-chain.mjs")).href)})`], { cwd: root, encoding: "utf8" });
    assert.equal(r.status, 0, r.stderr);
    assert.deepEqual(ran(), []);
  });
});

await scene("--list prints the chain and runs nothing", () => {
  return inPackage({}, ({ root, pkg, ran }) => {
    const r = run(join(pkg, "scripts/test-chain.mjs"), root);
    assert.equal(r.status, 0);
    const listed = spawnSync(process.execPath, [join(pkg, "scripts/test-chain.mjs"), "--list"], { cwd: root, encoding: "utf8" });
    assert.equal(listed.status, 0);
    assert.deepEqual(listed.stdout.trim().split("\n"), ORDER);
    assertRanAll(ran());
  });
});

for (const args of [["--list=1"], ["--lst"], ["--list", "--list"], ["src/__a.test.mjs"], [""], ["--list", ""]]) {
  await scene(`arguments ${JSON.stringify(args)}: usage error, exit 2, nothing runs`, () => {
    return inPackage({}, ({ root, pkg, ran }) => {
      const r = spawnSync(process.execPath, [join(pkg, "scripts/test-chain.mjs"), ...args], { cwd: root, encoding: "utf8" });
      assert.equal(r.status, 2, r.stderr);
      assert.match(r.stderr, /usage: node scripts\/test-chain\.mjs \[--list\]/);
      assert.deepEqual(ran(), []);
    });
  });
}

const TEST = { test: "node scripts/test-chain.mjs" };
for (const [what, scripts, gone, says] of [
  ["a clean package", TEST, null, null],
  ["a pretest hook", { pretest: "node src/__x.mjs", ...TEST }, null, "package.json has a pretest script"],
  ["a posttest hook", { ...TEST, posttest: "node src/__x.mjs" }, null, "package.json has a posttest script"],
  ["a test script that is not the runner", { test: "node src/__smoke.mjs" }, null, `package.json's test script is "node src/__smoke.mjs"`],
  ["a FIRST file gone from disk", TEST, "src/__rig.test.mjs", "src/__rig.test.mjs is in the chain but does not exist on disk"],
]) {
  await scene(`the census on ${what}: ${says ? "red, and it says why" : "0 drift"}`, () => {
    return inPackage({}, ({ root, pkg }) => {
      writeFileSync(join(pkg, "package.json"), JSON.stringify({ scripts }));
      writeFileSync(join(pkg, "src/__test_chain_census.mjs"), readFileSync(CENSUS));
      if (gone) rmSync(join(pkg, gone));
      const r = run(join(pkg, "src/__test_chain_census.mjs"), root);
      if (!says) {
        assert.equal(r.status, 0, r.stderr);
        const testFiles = REST.length + FIRST.filter(isTest).length;
        assert.equal(r.stdout.trim(), `test-chain census: ${testFiles} test files on disk, ${ORDER.length} files in the chain — reconciled, 0 drift`);
      } else {
        assert.equal(r.status, 1);
        assert.ok(r.stderr.includes(`  - ${says}`), r.stderr);
        assert.equal(r.stderr.trim().split("\n").at(-1), "test-chain census: FAIL (1 problem)");
      }
    });
  });
}

if (failures > 0) { console.log(`\n${failures} failing check(s)`); process.exit(1); }
console.log("\ntest-chain runner: all checks passed");
process.exit(0);
