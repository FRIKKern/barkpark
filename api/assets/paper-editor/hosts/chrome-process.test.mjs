import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { test } from "node:test";
import { dumpChromeDom } from "./chrome-process.mjs";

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

test("a timed-out DOM dump kills its browser and helper and removes its profile", async (t) => {
  const fixture = mkdtempSync("/tmp/paper-chrome-timeout-test-");
  t.after(() => rmSync(fixture, { recursive: true, force: true }));
  const ready = join(fixture, "ready");
  const script = join(fixture, "fake-chrome.cjs");
  writeFileSync(script, [
    "const { spawn } = require('node:child_process');",
    "const { writeFileSync } = require('node:fs');",
    "const flag = process.argv.find((arg) => arg.startsWith('--user-data-dir='));",
    "spawn(process.execPath, ['-e', 'setInterval(() => {}, 1000)', '--', flag], { stdio: 'ignore' });",
    "writeFileSync(process.argv[2], JSON.stringify([flag.split('=')[1], process.pid]));",
    "setInterval(() => {}, 1000);",
  ].join("\n"));
  const wrapper = join(fixture, "chrome");
  // dumpChromeDom adds browser switches before our arguments, so give the stand-in a fixed argv prefix.
  writeFileSync(wrapper, '#!/bin/sh\nexec "' + process.execPath + '" "' + script + '" "' + ready + '" "$@"\n', {
    mode: 0o700,
  });
  await assert.rejects(dumpChromeDom(wrapper, [], { maxBuffer: 1024, timeout: 1000 }), /did not dump the DOM/);
  const [profile, group] = JSON.parse(readFileSync(ready, "utf8"));
  assert.ok(profile.startsWith("/tmp/portable-doc-chrome-"));
  assert.equal(running(profile, group), false);
  assert.equal(existsSync(profile), false);
});
