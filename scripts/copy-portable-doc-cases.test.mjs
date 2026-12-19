import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { after, test } from "node:test";
import { fileURLToPath } from "node:url";
import { SETS, blobId, checkSet, writeSet } from "./copy-portable-doc-cases.mjs";

const SCRIPT = fileURLToPath(new URL("./copy-portable-doc-cases.mjs", import.meta.url));
const SET = { dir: "copies", from: ["fixtures/broken", "fixtures/valid"] };

const made = [];
const tmp = () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "pd-cases-"));
  made.push(dir);
  return dir;
};
after(() => {
  for (const dir of made) fs.rmSync(dir, { recursive: true, force: true });
});
const git = (cwd, ...args) =>
  execFileSync("git", ["-C", cwd, "-c", "user.name=fixture", "-c", "user.email=fixture@example.invalid", "-c", "commit.gpgsign=false", ...args], { encoding: "utf8" }).trim();

// A synthetic portable-doc: fixtures/ committed, plus a file outside the copied folders.
function portableDoc(files) {
  const dir = tmp();
  git(dir, "init", "-q");
  return { dir, commit: (more) => {
    for (const [file, text] of Object.entries(more)) {
      fs.mkdirSync(path.dirname(path.join(dir, file)), { recursive: true });
      fs.writeFileSync(path.join(dir, file), text);
    }
    git(dir, "add", "-A");
    git(dir, "commit", "-q", "-m", "cases");
    return git(dir, "rev-parse", "HEAD");
  }, first: files };
}

test("this repo's copies are the blobs their SOURCE lists, and every set has files", () => {
  assert.ok(SETS.length > 0, "no shared sets: a check with nothing to check fails");
  for (const set of SETS) assert.deepEqual(checkSet(set), [], set.dir);
  const run = spawnSync(process.execPath, [SCRIPT, "check"], { encoding: "utf8" });
  assert.equal(run.status, 0, run.stderr);
});

test("write copies a commit byte for byte and check passes; any hand edit fails it", () => {
  const pd = portableDoc();
  const sha = pd.commit({ "fixtures/broken/a.json": '{"a":1}\n', "fixtures/valid/b.json": "[]\n", "fixtures/other/c.json": "{}\n", "README.md": "x\n" });
  const root = tmp();
  assert.equal(writeSet(SET, pd.dir, sha, { root }), 2);
  assert.equal(fs.readFileSync(path.join(root, "copies/broken/a.json"), "utf8"), '{"a":1}\n');
  assert.ok(!fs.existsSync(path.join(root, "copies/other")), "only the set's folders are copied");
  assert.deepEqual(checkSet(SET, { root }), []);
  assert.deepEqual(checkSet(SET, { root, portableDoc: pd.dir }), []);

  const a = path.join(root, "copies/broken/a.json");
  fs.writeFileSync(a, '{"a":2}\n');
  assert.match(checkSet(SET, { root }).join("\n"), /copies\/broken\/a\.json differs from fixtures\/broken\/a\.json at [0-9a-f]{40}/);
  fs.writeFileSync(a, '{"a":1}\n');

  fs.writeFileSync(path.join(root, "copies/valid/extra.json"), "{}\n");
  assert.match(checkSet(SET, { root }).join("\n"), /copies\/valid\/extra\.json is not in SOURCE/);
  fs.rmSync(path.join(root, "copies/valid/extra.json"));

  fs.rmSync(path.join(root, "copies/valid/b.json"));
  assert.match(checkSet(SET, { root }).join("\n"), /copies\/valid\/b\.json is missing/);
  writeSet(SET, pd.dir, sha, { root });

  // A SOURCE edited by hand to match a hand edit of a copy is still caught.
  const source = path.join(root, "copies/SOURCE");
  const text = fs.readFileSync(source, "utf8");
  fs.writeFileSync(a, '{"a":3}\n');
  fs.writeFileSync(source, text.replace(blobId(Buffer.from('{"a":1}\n')), blobId(Buffer.from('{"a":3}\n'))));
  assert.deepEqual(checkSet(SET, { root }), [], "offline, a consistent hand edit of copy and SOURCE matches itself");
  assert.match(checkSet(SET, { root, portableDoc: pd.dir }).join("\n"), /SOURCE does not list what [0-9a-f]{40} holds/);
  writeSet(SET, pd.dir, sha, { root });
  assert.deepEqual(checkSet(SET, { root, portableDoc: pd.dir }), []);
});

test("cases that change in portable-doc fail the check until write copies the new commit", () => {
  const pd = portableDoc();
  const first = pd.commit({ "fixtures/broken/a.json": "1\n", "fixtures/valid/b.json": "2\n" });
  const root = tmp();
  writeSet(SET, pd.dir, first, { root });
  const second = pd.commit({ "fixtures/broken/a.json": "changed\n", "fixtures/valid/new.json": "3\n" });

  // The recorded commit still holds these copies; only moving the record moves them.
  assert.deepEqual(checkSet(SET, { root, portableDoc: pd.dir }), []);
  const source = path.join(root, "copies/SOURCE");
  fs.writeFileSync(source, fs.readFileSync(source, "utf8").replaceAll(first, second));
  const errors = checkSet(SET, { root, portableDoc: pd.dir }).join("\n");
  assert.match(errors, new RegExp(`SOURCE does not list what ${second} holds`));

  assert.equal(writeSet(SET, pd.dir, second, { root }), 3);
  assert.deepEqual(checkSet(SET, { root, portableDoc: pd.dir }), []);
  assert.equal(fs.readFileSync(path.join(root, "copies/broken/a.json"), "utf8"), "changed\n");
});

test("a SOURCE that lists nothing, or a commit the checkout lacks, fails rather than passes", () => {
  const pd = portableDoc();
  const sha = pd.commit({ "fixtures/broken/a.json": "1\n" });
  const root = tmp();
  writeSet(SET, pd.dir, sha, { root });
  const source = path.join(root, "copies/SOURCE");
  const text = fs.readFileSync(source, "utf8");
  fs.writeFileSync(source, text.split("\n").filter((l) => !l.startsWith("100644")).join("\n"));
  assert.ok(checkSet(SET, { root }).length > 0, "an emptied SOURCE must not pass");

  writeSet(SET, pd.dir, sha, { root });
  fs.writeFileSync(source, text.replaceAll(sha, "0".repeat(40)));
  assert.match(checkSet(SET, { root, portableDoc: pd.dir }).join("\n"), /is not a commit in/);
});

test("the command refuses a flag or a missing checkout with its usage, exit 2", () => {
  for (const args of [[], ["--help"], ["write"], ["check", "a", "b"], ["write", "--x"], ["nope"]]) {
    const run = spawnSync(process.execPath, [SCRIPT, ...args], { encoding: "utf8" });
    assert.equal(run.status, 2, args.join(" "));
    assert.match(run.stderr, /usage:/);
  }
});
