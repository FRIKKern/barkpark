import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { once } from "node:events";
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, utimesSync, writeFileSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { basename, join } from "node:path";
import { setTimeout as pause } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { test } from "node:test";
import * as consoleChrome from "./chrome-process.mjs";
import * as toolingChrome from "../../../../tooling/chrome/process.mjs";
import { assertBrowserAllowed, NO_BROWSER_MARKERS } from "./no-browser.mjs";

// CI supplies CHROME explicitly. An empty or unset value runs only the fixtures.
const chrome = process.env.CHROME;
const skip = chrome ? false : "set CHROME to run the real-browser tests";

function chromeProcesses() {
  try {
    return execFileSync("pgrep", ["-fl", "Chrome|chromium|headless|crashpad"], { encoding: "utf8" }).trim().split("\n");
  } catch (error) {
    if (error.status === 1) return [];
    throw error;
  }
}

function processes() {
  return execFileSync("ps", ["-ww", "-axo", "pid=,ppid=,pgid=,stat=,command="], {
    encoding: "utf8", maxBuffer: 16 * 1024 * 1024,
  }).split("\n").flatMap((row) => {
    const fields = row.match(/^\s*(\d+)\s+(\d+)\s+(\d+)\s+(\S+)\s+(.*)$/);
    return fields && !fields[4].startsWith("Z")
      ? [{ pid: Number(fields[1]), parent: Number(fields[2]), group: Number(fields[3]), command: fields[5] }]
      : [];
  });
}

async function observeChrome(owner) {
  for (let attempt = 0; attempt < 100; attempt++) {
    const rows = processes();
    const leader = rows.find(({ parent, command }) => parent === owner.pid && command.includes("--user-data-dir="));
    if (leader) {
      const profile = leader.command.match(/ --user-data-dir=(\/tmp\/[^ ]+)/)?.[1];
      const members = rows.filter(({ group, command }) => group === leader.group || (profile && command.includes(profile)));
      if (profile && members.length > 1) return { group: leader.group, profile, members };
    }
    if (owner.exitCode !== null || owner.signalCode !== null) break;
    await pause(40);
  }
  assert.fail("expected a live Chrome group with helpers before forcing teardown");
}

async function verifyCleanup(before, { group, profile, members }) {
  const pids = new Set(members.map(({ pid }) => pid));
  let remaining;
  let after;
  for (let attempt = 0; attempt < 50; attempt++) {
    after = chromeProcesses();
    remaining = processes().filter((row) => row.group === group || row.command.includes(profile) || pids.has(row.pid));
    if (!remaining.length) break;
    await pause(40);
  }
  assert.deepEqual(remaining.map(({ pid }) => pid), []);
  assert.equal(existsSync(profile), false, "Chrome profile must be removed");
  assert.ok(after.every((line) => !pids.has(Number(line.split(/\s/, 1)[0]))));
  console.log(`Chrome cleanup passed (pgrep ${before.length} → ${after.length})`);
}

function groupRunning(group) {
  return processes().some((row) => row.group === group);
}

function killGroup(group) {
  if (!Number.isSafeInteger(group) || group <= 1 || !groupRunning(group)) return;
  try {
    process.kill(-group, "SIGKILL");
  } catch (error) {
    if (error.code !== "ESRCH") throw error;
  }
}

async function stopOwner(owner, exited, owned) {
  try {
    if (owner.exitCode === null && owner.signalCode === null) owner.kill("SIGTERM");
    await exited;
  } finally {
    if (owned) {
      killGroup(owned.group);
      rmSync(owned.profile, { recursive: true, force: true });
    }
  }
}

test("the screenshot watchdog reaps Chrome when no PNG arrives", { skip }, async () => {
  assert.ok(existsSync(chrome), `CHROME does not exist: ${chrome}`);
  const dir = mkdtempSync(join(tmpdir(), "console-shot-test-"));
  const before = chromeProcesses();
  const owner = spawn(process.execPath, [
    fileURLToPath(new URL("./shoot-chrome.mjs", import.meta.url)), chrome, join(dir, "missing.png"), "5000", "1",
    "--headless=new", "--no-sandbox", "--remote-debugging-port=0", "about:blank",
  ], { stdio: "inherit" });
  const exited = once(owner, "exit");
  let owned;
  try {
    owned = await observeChrome(owner);
    assert.deepEqual(await exited, [1, null], "missing PNG must fail the shot");
    await verifyCleanup(before, owned);
  } finally {
    try {
      await stopOwner(owner, exited, owned);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  }
});

// SIGHUP is how a closed terminal or agent pty ends the owner; Chrome, in a session of its own, gets no hangup itself.
for (const signal of ["SIGTERM", "SIGHUP"]) {
  test(`${signal} retains its exit status and reaps a console oracle's Chrome`, { skip }, async () => {
    assert.ok(existsSync(chrome), `CHROME does not exist: ${chrome}`);
    const before = chromeProcesses();
    const owner = spawn(process.execPath, [fileURLToPath(new URL("./bidi-isolation.mjs", import.meta.url))], {
      env: { ...process.env, CHROME: chrome }, stdio: "ignore",
    });
    const exited = once(owner, "exit");
    let owned;
    try {
      owned = await observeChrome(owner);
      owner.kill(signal);
      assert.deepEqual(await exited, [null, signal]);
      await verifyCleanup(before, owned);
    } finally {
      await stopOwner(owner, exited, owned);
    }
  });
}

// ── the no-browser guard (owner rule 2026-12-11) ─────────────────────────────
// A machine carrying /Users/Shared/fleet/no-browser or ~/.config/fleet/no-browser
// starts no browser. The guard's own test passes temp markers; the launcher tests
// point HOME at a temporary directory. The machine-wide marker cannot be hidden
// from a launcher, so tests that need a launcher to start skip where it exists.
const markedHere = (markers) => {
  const hit = markers.find((marker) => existsSync(marker));
  return hit ? `${hit} marks this machine; run on an unmarked host` : false;
};
const REPO = fileURLToPath(new URL("../../../../", import.meta.url));
const GUARD_COPIES = [
  "cloud/priv/static/__preview__/no-browser.mjs",
  "tooling/chrome/no-browser.mjs",
  "api/assets/paper-editor/hosts/no-browser.mjs",
  "js/tooling/no-browser.mjs",
];

function fakeHome({ marked }) {
  const home = mkdtempSync(join(tmpdir(), "no-browser-home-"));
  if (marked) {
    mkdirSync(join(home, ".config", "fleet"), { recursive: true });
    writeFileSync(join(home, ".config", "fleet", "no-browser"), "");
  }
  // A stand-in browser that only leaves a trace that it ran.
  const bin = join(home, "chrome");
  writeFileSync(bin, `#!/bin/sh\n: > "${join(home, "started")}"\n`, { mode: 0o700 });
  return { home, bin, started: join(home, "started") };
}

function runAs(home, source, args) {
  return execFileSync(process.execPath, ["--input-type=module", "-e", source, ...args], {
    env: { ...process.env, HOME: home }, encoding: "utf8",
  });
}

test("every no-browser.mjs copy is byte-identical", () => {
  const listed = execFileSync("git", ["ls-files", "--", ":(glob)**/no-browser.mjs"], { cwd: REPO, encoding: "utf8" })
    .trim().split("\n").filter(Boolean).sort();
  assert.deepEqual(listed, [...GUARD_COPIES].sort());
  const [first, ...rest] = GUARD_COPIES.map((rel) => readFileSync(join(REPO, rel), "utf8"));
  for (const [index, text] of rest.entries()) assert.equal(text, first, `${GUARD_COPIES[index + 1]} differs`);
});

test("the guard checks the machine-wide marker first, then the home marker", (t) => {
  const dir = mkdtempSync(join(tmpdir(), "no-browser-marker-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const shared = join(dir, "shared-no-browser");
  const home = join(dir, "home-no-browser");
  const refuses = (markers, hit, named) => assert.throws(() => assertBrowserAllowed(markers), (error) => {
    assert.equal(error.code, "FLEET_NO_BROWSER");
    assert.equal(error.marker, hit);
    assert.ok(error.message.includes(named), `the message names ${named}`);
    assert.match(error.message, /mac-run\.sh mac-mini/);
    return true;
  });
  assert.equal(assertBrowserAllowed([shared, home]), undefined, "neither marker: the guard returns");
  assert.equal(assertBrowserAllowed(home), undefined, "one path is accepted too");
  writeFileSync(home, "");
  refuses([shared, home], home, home);
  refuses(home, home, home);
  writeFileSync(shared, "");
  refuses([shared, home], shared, shared);
  rmSync(home);
  refuses([shared, home], shared, shared);
  assert.deepEqual(NO_BROWSER_MARKERS, ["/Users/Shared/fleet/no-browser", join(homedir(), ".config", "fleet", "no-browser")]);
});

for (const [name, launcher] of [
  ["console", new URL("./chrome-process.mjs", import.meta.url)],
  ["tooling", new URL("../../../../tooling/chrome/process.mjs", import.meta.url)],
]) {
  test(`${name} launcher refuses before any profile or process on a marked machine`, (t) => {
    const { home, bin, started } = fakeHome({ marked: true });
    t.after(() => rmSync(home, { recursive: true, force: true }));
    const prefix = `no-browser-${name}-${process.pid}-`;
    const source = `
      import { chromeProfile, dumpChromeDom, openChromeProcess, spawnChrome } from ${JSON.stringify(launcher.href)};
      const [bin, prefix] = process.argv.slice(1);
      const results = [];
      for (const attempt of [
        () => chromeProfile(prefix),
        () => spawnChrome(bin, [], { profile: "/tmp/" + prefix + "given", stdio: "ignore" }),
        () => openChromeProcess(bin, [], "ignore"),
        () => dumpChromeDom(bin, [], { maxBuffer: 1024 }),
      ]) {
        try { await attempt(); results.push("launched"); } catch (error) { results.push({ code: error.code, message: error.message }); }
      }
      console.log(JSON.stringify(results));
    `;
    const results = JSON.parse(runAs(home, source, [bin, prefix]));
    assert.equal(results.length, 4);
    for (const result of results) {
      assert.equal(result.code, "FLEET_NO_BROWSER");
      assert.match(result.message, /(?:~\/\.config|\/Users\/Shared)\/fleet\/no-browser .*mac-run\.sh/);
    }
    assert.equal(existsSync(started), false, "nothing may be spawned");
    assert.deepEqual(readdirSync("/tmp").filter((entry) => entry.startsWith(prefix)), [], "no profile may be made");
  });

  test(`${name} launcher starts as before on an unmarked machine`, { skip: markedHere(NO_BROWSER_MARKERS.slice(0, 1)) }, (t) => {
    const { home, bin, started } = fakeHome({ marked: false });
    t.after(() => rmSync(home, { recursive: true, force: true }));
    const source = `
      import { once } from "node:events";
      import { existsSync } from "node:fs";
      import { chromeProfile, closeChrome, spawnChrome } from ${JSON.stringify(launcher.href)};
      const [bin, prefix] = process.argv.slice(1);
      const profile = chromeProfile(prefix);
      const child = spawnChrome(bin, [], { profile, stdio: "ignore" });
      const [code] = await once(child, "exit");
      await closeChrome(child);
      console.log(JSON.stringify({ code, profileLeft: existsSync(profile) }));
    `;
    const result = JSON.parse(runAs(home, source, [bin, `no-browser-open-${name}-${process.pid}-`]));
    assert.deepEqual(result, { code: 0, profileLeft: false });
    assert.equal(existsSync(started), true, "the stand-in browser must have run");
  });
}

// Every file that starts a browser goes through the guard: it calls
// assertBrowserAllowed itself or imports a launcher that does. A new harness
// that starts Chrome or Playwright some other way reds here.
const LAUNCH = /\b(?:chromium|firefox|webkit|puppeteer)\.launch(?:PersistentContext|Server)?\(|\]\.launch\(|\b(?:spawnChrome|openChromeProcess|dumpChromeDom|launchChrome)\(|\bnode\s+\S*shoot-chrome\.mjs/;
const GUARDED = /\bassertBrowserAllowed\(|\bfrom\s+["'][^"']*(?:\/chrome\/process|\/chrome-process|\/hosts\/browser|\.\/browser|\/studio-desk-measure)\.mjs["']/;
const OUT_OF_SCOPE = new Map([
  ["cloud/priv/static/__preview__/browser-axis-census.mjs", "its self-test fixtures are launcher-shaped text; it starts nothing"],
  ["templates/astro-search-starter/scripts/render-smoke.mjs", "ships in a customer starter, which carries no fleet rules"],
  ["templates/search-starter/scripts/graph-smoke.mjs", "ships in a customer starter, which carries no fleet rules"],
  ["tooling/paper-excellence/evidence/shot.mjs", "evidence kept as it ran; it imports from a path on one old disk"],
]);
const RECORD_STORES = ["tooling/grip/ledger/"]; // immutable run records, never edited

test("every browser launcher in the repo goes through the no-browser guard", () => {
  const files = execFileSync("git", ["ls-files", "-z", "--", "*.mjs", "*.js", "*.cjs", "*.ts", "*.mts", "*.sh"], {
    cwd: REPO, encoding: "utf8", maxBuffer: 1 << 28,
  }).split("\0").filter((file) => file && !file.includes("node_modules/") && !file.startsWith("docs/"));
  const unguarded = [];
  let launchers = 0;
  for (const file of files) {
    if (OUT_OF_SCOPE.has(file) || RECORD_STORES.some((dir) => file.startsWith(dir))) continue;
    let text;
    try { text = readFileSync(join(REPO, file), "utf8"); } catch { continue; }
    if (!LAUNCH.test(text)) continue;
    launchers++;
    if (!GUARDED.test(text)) unguarded.push(file);
  }
  assert.deepEqual(unguarded, [], "route these through assertBrowserAllowed (tooling/chrome/no-browser.mjs)");
  assert.ok(launchers >= 50, `the walk found only ${launchers} launcher file(s); check LAUNCH before trusting a green`);
  for (const file of OUT_OF_SCOPE.keys()) assert.ok(existsSync(join(REPO, file)), `${file} is gone; drop it from OUT_OF_SCOPE`);
});

for (const [name, { chromeProfile, closeChrome, dumpChromeDom, spawnChrome }, launcher] of [
  ["console", consoleChrome, new URL("./chrome-process.mjs", import.meta.url)],
  ["tooling", toolingChrome, new URL("../../../../tooling/chrome/process.mjs", import.meta.url)],
]) {
  // These start stand-in browsers through the real launchers in this process.
  const skip = markedHere(NO_BROWSER_MARKERS);
  test(`${name} teardown reaps a TERM-resistant worker after the group leader exits`, { skip }, async () => {
    const profile = chromeProfile(`${name}-chrome-test-`);
    const fixture = join(profile, "leader");
    const pidFile = join(profile, "worker");
    writeFileSync(fixture, "#!/bin/sh\ntrap '' TERM\nfor output do :; done\nsleep 60 &\nprintf '%s' \"$!\" > \"$output\"\n", { mode: 0o700 });
    const child = spawnChrome(fixture, [pidFile], { profile, stdio: "ignore" });
    try {
      assert.deepEqual(await once(child, "exit"), [0, null]);
      const worker = Number(readFileSync(pidFile, "utf8"));
      assert.ok(processes().some(({ pid, group }) => pid === worker && group === child.pid));
      const escalated = [];
      await closeChrome(child, { termMs: 100, onEscalate: (pgid) => escalated.push(pgid) });
      assert.deepEqual(escalated, [child.pid]);
      assert.ok(processes().every(({ pid }) => pid !== worker));
      assert.equal(existsSync(profile), false);
    } finally {
      await closeChrome(child, { termMs: 0 });
    }
  });

  test(`${name} DOM dump timeout reaps its browser and helper and removes its profile`, { skip }, async (t) => {
    const fixture = mkdtempSync("/tmp/chrome-dump-test-");
    const ready = join(fixture, "ready");
    const wrapper = join(fixture, "chrome");
    t.after(() => {
      try {
        if (existsSync(ready)) {
          const [profile, group] = readFileSync(ready, "utf8").trim().split("\n");
          killGroup(Number(group));
          rmSync(profile, { recursive: true, force: true });
        }
      } finally {
        rmSync(fixture, { recursive: true, force: true });
      }
    });
    writeFileSync(wrapper, [
      "#!/bin/sh",
      "sleep 60 &",
      'printf "%s\\n" "${1#--user-data-dir=}" "$$" "$!" > "${0%/*}/ready"',
      "wait",
      "",
    ].join("\n"), { mode: 0o700 });

    await assert.rejects(dumpChromeDom(wrapper, [], { maxBuffer: 1024, timeout: 1000 }), /did not dump the DOM/);
    const [profile, group, worker] = readFileSync(ready, "utf8").trim().split("\n");
    assert.ok(profile.startsWith("/tmp/portable-doc-chrome-"));
    assert.ok(Number(worker) > 1, "the browser must have started a helper");
    assert.ok(processes().every((row) => row.group !== Number(group) && row.pid !== Number(worker)));
    assert.equal(existsSync(profile), false);
  });

  test(`${name} reaps a stale Chrome profile only after its owner dies`, { skip, timeout: 10_000 }, async (t) => {
    const fixture = mkdtempSync("/tmp/chrome-stale-test-");
    const prefix = `${basename(fixture)}/profile-`;
    const profile = chromeProfile(prefix);
    const registry = join(profile, "chrome-owner.json");
    const wrapper = join(fixture, "chrome");
    writeFileSync(wrapper, "#!/bin/sh\nsleep 60 &\nwait\n", { mode: 0o700 });
    const source = `
      import { spawnChrome } from ${JSON.stringify(launcher.href)};
      const [bin, profile] = process.argv.slice(1);
      const child = spawnChrome(bin, [], { profile, stdio: "ignore" });
      child.once("spawn", () => process.send(child.pid));
    `;
    const owner = spawn(process.execPath, ["--input-type=module", "-e", source, wrapper, profile], {
      stdio: ["ignore", "ignore", "inherit", "ipc"],
    });
    const exited = once(owner, "exit");
    let group;
    t.after(async () => {
      try {
        if (owner.exitCode === null && owner.signalCode === null) owner.kill("SIGTERM");
        await exited;
        if (!group && existsSync(registry)) group = JSON.parse(readFileSync(registry, "utf8")).pid;
        killGroup(group);
      } finally {
        rmSync(fixture, { recursive: true, force: true });
      }
    });

    [group] = await once(owner, "message", { signal: AbortSignal.timeout(2000) });
    assert.deepEqual(JSON.parse(readFileSync(registry, "utf8")), { owner: owner.pid, pid: group });
    const old = new Date(Date.now() - 31 * 60_000);
    utimesSync(registry, old, old);
    chromeProfile(prefix);
    assert.ok(existsSync(profile));
    assert.ok(groupRunning(group));

    owner.kill("SIGKILL");
    assert.deepEqual(await exited, [null, "SIGKILL"]);
    assert.ok(groupRunning(group));
    chromeProfile(prefix);
    const deadline = performance.now() + 2000;
    while (groupRunning(group) && performance.now() < deadline) await pause(50);
    assert.equal(groupRunning(group), false, "the stale Chrome group must be reaped");
    assert.equal(existsSync(profile), false, "the stale Chrome profile must be removed");
  });
}

// ── the launch contract (supervision #302) ───────────────────────────────────
// Without a usable login keychain Chrome waits forever on a prompt it cannot
// show. Every hand-spawned Chrome gets --use-mock-keychain from the one shared
// list, its own profile, and a launch limit (the caller's wait, at least 60 s)
// that kills its group.
const CHROME_FLAG = /(?:["'`]|\s)--(?:headless(?:=new)?|remote-debugging-(?:port|pipe)|dump-dom)\b/;
const SHARED_LAUNCHER = /\bfrom\s+["'][^"']*(?:\/chrome\/process|\/chrome-process|\/hosts\/browser)\.mjs["']|\bnode\s+\S*shoot-chrome\.mjs/;
const OWN_ARGS_OK = new Map([
  ["cloud/priv/static/__preview__/browser-axis-census.mjs", "its self-test fixtures are launcher-shaped text; it starts nothing"],
  ["cloud/priv/static/__preview__/reap-orphans.sh", "its self-test starts a node sleeper named like Chrome, not Chrome"],
  ["lighthouserc.json", "LHCI starts Chrome through chrome-launcher, which passes --use-mock-keychain itself"],
]);

test("the shared launch args carry the mock keychain, and no spawn site builds its own", () => {
  for (const launcher of [consoleChrome, toolingChrome]) {
    assert.ok(launcher.CHROME_BASE_ARGS.includes("--use-mock-keychain"));
    assert.equal(launcher.CHROME_LAUNCH_MS, 60_000);
  }
  const files = execFileSync("git", ["ls-files", "-z", "--", "*.mjs", "*.js", "*.cjs", "*.ts", "*.mts", "*.sh", "lighthouserc.json"], {
    cwd: REPO, encoding: "utf8", maxBuffer: 1 << 28,
  }).split("\0").filter((file) => file && !file.includes("node_modules/") && !/^(?:docs|templates)\/|\/(?:evidence|ledger)\//.test(file));
  const own = [];
  let sites = 0;
  for (const file of files) {
    let text;
    try { text = readFileSync(join(REPO, file), "utf8"); } catch { continue; }
    const code = text.split("\n").filter((line) => !/^\s*(?:\/\/|#|\*|\/\*)/.test(line)).join("\n");
    if (!CHROME_FLAG.test(code)) continue;
    sites++;
    if (!OWN_ARGS_OK.has(file) && !SHARED_LAUNCHER.test(text) && !code.includes("--use-mock-keychain")) own.push(file);
  }
  assert.deepEqual(own, [], "start Chrome through spawnChrome (tooling/chrome/process.mjs), or pass --use-mock-keychain");
  assert.ok(sites >= 15, `the walk found only ${sites} Chrome spawn site(s); check CHROME_FLAG before trusting a green`);
  for (const file of OWN_ARGS_OK.keys()) assert.ok(existsSync(join(REPO, file)), `${file} is gone; drop it from OWN_ARGS_OK`);
});

for (const [name, { chromeProfile, closeChrome, spawnChrome }] of [["console", consoleChrome], ["tooling", toolingChrome]]) {
  // Stand-in browsers only; no real Chrome starts here.
  const skip = markedHere(NO_BROWSER_MARKERS);
  test(`${name} launch limit kills a browser that never becomes ready and names the timeout`, { skip, timeout: 10_000 }, async (t) => {
    const fixture = mkdtempSync("/tmp/chrome-launch-test-");
    t.after(() => rmSync(fixture, { recursive: true, force: true }));
    const bin = join(fixture, "chrome");
    writeFileSync(bin, "#!/bin/sh\nsleep 60 &\nwait\n", { mode: 0o700 });
    const profile = chromeProfile(`${name}-launch-limit-`);
    const child = spawnChrome(bin, ["--remote-debugging-port=0"], { profile, stdio: "ignore", launchMs: 1200, launchFloorMs: 500 });
    try {
      const [error] = await once(child, "error");
      assert.equal(error.code, "CHROME_LAUNCH_TIMEOUT");
      assert.match(error.message, /timed out at launch: no DevTools endpoint .* within 1200 ms/, "the caller's longer wait wins over the floor");
      // The limit itself must kill the group and remove the profile: no closeChrome here.
      const deadline = performance.now() + 5000;
      while ((groupRunning(child.pid) || existsSync(profile)) && performance.now() < deadline) await pause(50);
      assert.equal(groupRunning(child.pid), false, "the launch limit must kill the whole group");
      assert.equal(existsSync(profile), false, "the launch limit must remove the profile");
    } finally {
      await closeChrome(child, { termMs: 0 });
    }
  });

  test(`${name} launch limit stays quiet for a browser the caller is already closing`, { skip, timeout: 10_000 }, async (t) => {
    const fixture = mkdtempSync("/tmp/chrome-launch-test-");
    t.after(() => rmSync(fixture, { recursive: true, force: true }));
    const bin = join(fixture, "chrome");
    const up = join(fixture, "up");
    writeFileSync(bin, `#!/bin/sh\ntrap '' TERM\nsleep 60 &\n: > "${up}"\nwait\n`, { mode: 0o700 });
    const profile = chromeProfile(`${name}-launch-closing-`);
    const child = spawnChrome(bin, ["--remote-debugging-port=0"], { profile, stdio: "ignore", launchFloorMs: 2000 });
    const errors = [];
    child.on("error", (error) => errors.push(error));
    const deadline = performance.now() + 2000;
    while (!existsSync(up) && performance.now() < deadline) await pause(20);
    assert.ok(existsSync(up), "the stand-in must be up and ignoring TERM before the close");
    // The TERM-resistant stand-in keeps the close in progress past the limit.
    await closeChrome(child, { termMs: 3000 });
    await pause(200);
    assert.deepEqual(errors, [], "no launch timeout for a Chrome that is already stopping");
  });

  // A fresh script can take a while to exec on macOS, hence the injected 3 s limit here.
  test(`${name} launch limit leaves a browser that wrote DevToolsActivePort alone`, { skip, timeout: 10_000 }, async () => {
    const profile = chromeProfile(`${name}-launch-ready-`);
    const bin = join(profile, "chrome");
    writeFileSync(bin, '#!/bin/sh\nprintf "%s\\n" "$@" > "${0%/*}/argv"\nprintf "0\\n/devtools/browser/x\\n" > "${0%/*}/DevToolsActivePort"\nsleep 60 &\nwait\n', { mode: 0o700 });
    const child = spawnChrome(bin, ["--remote-debugging-port=0"], { profile, stdio: "ignore", launchFloorMs: 3000 });
    const errors = [];
    child.on("error", (error) => errors.push(error));
    try {
      await pause(3500);
      assert.deepEqual(errors, []);
      assert.ok(groupRunning(child.pid), "a ready browser must keep running");
      const argv = readFileSync(join(profile, "argv"), "utf8").split("\n");
      assert.ok(argv.includes("--use-mock-keychain"), "the shared args reach the browser");
      assert.ok(argv.includes(`--user-data-dir=${profile}`), "its own profile");
    } finally {
      await closeChrome(child);
    }
  });
}
