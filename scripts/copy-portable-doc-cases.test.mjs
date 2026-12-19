import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { after, test } from "node:test";
import { fileURLToPath } from "node:url";
import { CHECKOUT_ENV, GENERATOR, SETS, blobId, checkSet, generatedFile, readSource, selectSets, sourceText, unsafePath, writeSet, writeSets } from "./copy-portable-doc-cases.mjs";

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
  const env = { ...process.env };
  delete env[CHECKOUT_ENV];
  const run = spawnSync(process.execPath, [SCRIPT, "check"], { encoding: "utf8", env });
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
  assert.deepEqual(checkSet(SET, { root, portableDoc: pd.dir }), []);
});

test("a copy and its SOURCE forged together pass offline and fail against the checkout", () => {
  const pd = portableDoc();
  const sha = pd.commit({ "fixtures/broken/a.json": '{"a":1}\n', "fixtures/valid/b.json": "[]\n" });
  const root = tmp();
  writeSet(SET, pd.dir, sha, { root });
  const a = path.join(root, "copies/broken/a.json");
  const source = path.join(root, "copies/SOURCE");
  fs.writeFileSync(a, '{"a":3}\n');
  fs.writeFileSync(source, fs.readFileSync(source, "utf8").replace(blobId(Buffer.from('{"a":1}\n')), blobId(Buffer.from('{"a":3}\n'))));
  // Offline, the forgery agrees with itself: that is the limit of a check with no checkout.
  assert.deepEqual(checkSet(SET, { root }), []);
  assert.match(checkSet(SET, { root, portableDoc: pd.dir }).join("\n"), /SOURCE does not list what [0-9a-f]{40} holds/);
  // A forged file added to both the folder and the SOURCE is caught the same way.
  writeSet(SET, pd.dir, sha, { root });
  fs.writeFileSync(path.join(root, "copies/valid/z.json"), "{}\n");
  const { lines } = readSource(SET, root);
  fs.writeFileSync(source, sourceText(SET, sha, [...lines, `100644 blob ${blobId(Buffer.from("{}\n"))}\tfixtures/valid/z.json`]));
  assert.deepEqual(checkSet(SET, { root }), []);
  assert.match(checkSet(SET, { root, portableDoc: pd.dir }).join("\n"), /SOURCE does not list what [0-9a-f]{40} holds/);
});

test("a SOURCE path that climbs out, or is spelled to, fails before anything is read", () => {
  for (const [file, why] of [
    ["fixtures/broken/../../../outside.json", /"\." or "\.\." segment/],
    ["fixtures/broken/./a.json", /"\." or "\.\." segment/],
    ["fixtures/broken//a.json", /empty/],
    ["fixtures/broken/..\\..\\outside.json", /backslash/],
    ["fixtures/broken/a\0.json", /NUL/],
  ]) {
    assert.match(unsafePath(file) ?? "", why, file);
    const root = tmp();
    fs.mkdirSync(path.join(root, "copies"));
    fs.writeFileSync(path.join(root, "outside.json"), "1\n");
    const line = `100644 blob ${blobId(Buffer.from("1\n"))}\t${file}`;
    fs.writeFileSync(path.join(root, "copies/SOURCE"), sourceText(SET, "a".repeat(40), [line]));
    assert.match(checkSet(SET, { root }).join("\n"), why, file);
  }
  assert.equal(unsafePath("/fixtures/broken/a.json"), "is absolute");
  assert.equal(unsafePath("fixtures/broken/a.json"), null);
});

test("a SOURCE that lists one path twice is refused, never read as the last blob", () => {
  const root = tmp();
  fs.mkdirSync(path.join(root, "copies/broken"), { recursive: true });
  fs.writeFileSync(path.join(root, "copies/broken/a.json"), "1\n");
  const lines = [
    `100644 blob ${blobId(Buffer.from("0\n"))}\tfixtures/broken/a.json`,
    `100644 blob ${blobId(Buffer.from("1\n"))}\tfixtures/broken/a.json`,
  ];
  fs.writeFileSync(path.join(root, "copies/SOURCE"), sourceText(SET, "a".repeat(40), lines));
  assert.throws(() => readSource(SET, root), /lists fixtures\/broken\/a\.json twice/);
  assert.match(checkSet(SET, { root }).join("\n"), /lists fixtures\/broken\/a\.json twice/);
});

test("a symlink under the set's folder fails the check, and write will not go through one", () => {
  const pd = portableDoc();
  const sha = pd.commit({ "fixtures/broken/a.json": "1\n", "fixtures/valid/b.json": "2\n" });
  const root = tmp();
  writeSet(SET, pd.dir, sha, { root });
  const away = tmp();

  // A copy replaced by a link to a file outside with the same bytes.
  const a = path.join(root, "copies/broken/a.json");
  fs.writeFileSync(path.join(away, "a.json"), "1\n");
  fs.rmSync(a);
  fs.symlinkSync(path.join(away, "a.json"), a);
  assert.match(checkSet(SET, { root }).join("\n"), /copies\/broken\/a\.json goes through the symlink copies\/broken\/a\.json/);
  writeSet(SET, pd.dir, sha, { root });
  assert.deepEqual(checkSet(SET, { root }), []);

  // A folder replaced by a link to a folder outside holding the same files.
  fs.cpSync(path.join(root, "copies/valid"), path.join(away, "valid"), { recursive: true });
  fs.rmSync(path.join(root, "copies/valid"), { recursive: true });
  fs.symlinkSync(path.join(away, "valid"), path.join(root, "copies/valid"));
  assert.match(checkSet(SET, { root }).join("\n"), /goes through the symlink copies\/valid/);
  writeSet(SET, pd.dir, sha, { root });

  // A link the SOURCE does not list, and a SOURCE that is itself a link.
  fs.symlinkSync("/etc/hosts", path.join(root, "copies/valid/hosts.json"));
  assert.match(checkSet(SET, { root }).join("\n"), /copies\/valid\/hosts\.json is a symlink/);
  fs.rmSync(path.join(root, "copies/valid/hosts.json"));
  const source = path.join(root, "copies/SOURCE");
  fs.renameSync(source, path.join(away, "SOURCE"));
  fs.symlinkSync(path.join(away, "SOURCE"), source);
  assert.match(checkSet(SET, { root }).join("\n"), /copies\/SOURCE goes through the symlink/);

  // write refuses a set folder that is a link, and leaves the place it points at alone.
  const root2 = tmp();
  const target = tmp();
  fs.symlinkSync(target, path.join(root2, "copies"));
  assert.throws(() => writeSet(SET, pd.dir, sha, { root: root2 }), /copies goes through the symlink copies/);
  assert.deepEqual(fs.readdirSync(target), []);
});

test("write refuses a SOURCE that is a symlink before it changes anything", () => {
  const pd = portableDoc();
  const sha = pd.commit({ "fixtures/broken/a.json": "1\n", "fixtures/valid/b.json": "2\n" });
  const root = tmp();
  writeSet(SET, pd.dir, sha, { root });
  const away = tmp();
  const elsewhere = path.join(away, "SOURCE");
  fs.writeFileSync(elsewhere, "not yours\n");
  const source = path.join(root, "copies/SOURCE");
  fs.rmSync(source);
  fs.symlinkSync(elsewhere, source);
  fs.writeFileSync(path.join(root, "copies/broken/a.json"), "edited\n");

  assert.throws(() => writeSet(SET, pd.dir, sha, { root }), /copies\/SOURCE goes through the symlink copies\/SOURCE/);
  // The file the link points at is untouched, and so is every copy: nothing ran first.
  assert.equal(fs.readFileSync(elsewhere, "utf8"), "not yours\n");
  assert.equal(fs.readFileSync(path.join(root, "copies/broken/a.json"), "utf8"), "edited\n");
  assert.ok(fs.lstatSync(source).isSymbolicLink());

  // A link above the set's folder is refused the same way, and nothing is made through it.
  const root2 = tmp();
  const target = tmp();
  fs.symlinkSync(target, path.join(root2, "api"));
  const deep = { dir: "api/copies", from: SET.from };
  assert.throws(() => writeSet(deep, pd.dir, sha, { root: root2 }), /api\/copies goes through the symlink api/);
  assert.deepEqual(fs.readdirSync(target), []);
});

test("a SOURCE that records a tree id, not a commit, fails against the checkout, and write refuses one", () => {
  const pd = portableDoc();
  const sha = pd.commit({ "fixtures/broken/a.json": "1\n", "fixtures/valid/b.json": "2\n" });
  const tree = git(pd.dir, "rev-parse", `${sha}^{tree}`);
  // git ls-tree prints the same listing for the tree as for its commit.
  assert.equal(git(pd.dir, "ls-tree", "-r", tree, ...SET.from), git(pd.dir, "ls-tree", "-r", sha, ...SET.from));
  const root = tmp();
  writeSet(SET, pd.dir, sha, { root });
  const source = path.join(root, "copies/SOURCE");
  fs.writeFileSync(source, fs.readFileSync(source, "utf8").replaceAll(sha, tree));
  assert.deepEqual(checkSet(SET, { root }), [], "offline, a tree id reads like any other 40-hex id");
  assert.match(checkSet(SET, { root, portableDoc: pd.dir }).join("\n"), new RegExp(`records ${tree}, which is a tree in .*, not a commit`));

  const before = fs.readFileSync(source, "utf8");
  assert.throws(() => writeSet(SET, pd.dir, tree, { root }), new RegExp(`portable-doc ${tree} is a tree, not a commit`));
  assert.equal(fs.readFileSync(source, "utf8"), before);
});

test(`check with ${CHECKOUT_ENV} requires that checkout and never falls back to offline`, () => {
  const env = (value) => ({ ...process.env, [CHECKOUT_ENV]: value });
  const run = (value) => spawnSync(process.execPath, [SCRIPT, "check"], { encoding: "utf8", env: env(value) });
  const missing = run(path.join(tmp(), "nope"));
  assert.equal(missing.status, 1, missing.stdout);
  assert.match(missing.stderr, /is not a git checkout of FRIKKern\/portable-doc/);
  const empty = run("");
  assert.equal(empty.status, 1, empty.stdout);
  assert.match(empty.stderr, new RegExp(`${CHECKOUT_ENV} is set but empty`));
  // A checkout that lacks the recorded commit fails too: fetch it, then check.
  const other = portableDoc();
  other.commit({ "fixtures/broken/a.json": "1\n" });
  const lacking = run(other.dir);
  assert.equal(lacking.status, 1, lacking.stdout);
  assert.match(lacking.stderr, /is not a commit in/);
  const unset = { ...process.env };
  delete unset[CHECKOUT_ENV];
  const offline = spawnSync(process.execPath, [SCRIPT, "check"], { encoding: "utf8", env: unset });
  assert.equal(offline.status, 0, offline.stderr);
  assert.match(offline.stdout, /offline: blob ids only/);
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

test("an argument given but empty is refused, exit 2, never read as left out", () => {
  const env = { ...process.env };
  delete env[CHECKOUT_ENV];
  for (const args of [["check", ""], ["check", "   "], ["write", ""], ["write", "x", ""], ["write", "x", " "]]) {
    const run = spawnSync(process.execPath, [SCRIPT, ...args], { encoding: "utf8", env });
    assert.equal(run.status, 2, JSON.stringify(args));
    assert.match(run.stderr, /an argument is empty/, JSON.stringify(args));
    assert.doesNotMatch(run.stdout, /offline/, JSON.stringify(args));
  }
});

test("the command refuses a flag or a missing checkout with its usage, exit 2", () => {
  for (const args of [[], ["--help"], ["write"], ["check", "a", "b"], ["write", "--x"], ["nope"]]) {
    const run = spawnSync(process.execPath, [SCRIPT, ...args], { encoding: "utf8" });
    assert.equal(run.status, 2, args.join(" "));
    assert.match(run.stderr, /usage:/);
  }
});

// A generated set: portable-doc keeps the inputs, and its own writer makes the case file.
const GEN = { dir: "made", from: ["fixtures/text-work"], generated: ["fixtures/text-work/work-cases.json"] };
const WORKSPACE = {
  "package.json": `${JSON.stringify({ name: "pd", private: true, type: "module", workspaces: ["packages/*"] })}\n`,
  "packages/text/package.json": `${JSON.stringify({ name: "@portable-doc/text", version: "0.0.0", type: "module" })}\n`,
  "packages/text/index.js": "export const work = (text) => text.length * 3;\n",
  "package-lock.json": `${JSON.stringify({
    name: "pd",
    lockfileVersion: 3,
    requires: true,
    packages: {
      "": { name: "pd", workspaces: ["packages/*"] },
      "node_modules/@portable-doc/text": { resolved: "packages/text", link: true },
      "packages/text": { name: "@portable-doc/text", version: "0.0.0" },
    },
  })}\n`,
  // Imports its package by name, so the writer runs only once npm ci has linked it.
  [GENERATOR]: [
    'import fs from "node:fs";',
    'import path from "node:path";',
    'import { work } from "@portable-doc/text";',
    'const input = fs.readFileSync(new URL("../fixtures/text-work/input.txt", import.meta.url), "utf8");',
    'fs.mkdirSync(path.join(process.argv[2], "text-work"), { recursive: true });',
    'fs.writeFileSync(path.join(process.argv[2], "text-work/work-cases.json"), JSON.stringify({ cases: { a: { markdown: input, work: work(input) } } }) + "\\n");',
  ].join("\n"),
};

test("a generated set: write runs portable-doc's own writer at the commit and records each file's blob", () => {
  const pd = portableDoc();
  const sha = pd.commit({ ...WORKSPACE, "fixtures/text-work/input.txt": "> a" });
  const root = tmp();
  assert.equal(writeSet(GEN, pd.dir, sha, { root }), 1);
  const copy = fs.readFileSync(path.join(root, "made/text-work/work-cases.json"));
  assert.deepEqual(JSON.parse(copy), { cases: { a: { markdown: "> a", work: 9 } } });
  const source = fs.readFileSync(path.join(root, "made/SOURCE"), "utf8");
  assert.equal(source.split("\n")[0], `FRIKKern/portable-doc ${sha}`);
  assert.match(source, new RegExp(`100644 blob ${blobId(copy)}\tfixtures/text-work/work-cases.json`));
  assert.deepEqual(checkSet(GEN, { root }), []);
  assert.deepEqual(checkSet(GEN, { root, portableDoc: pd.dir }), []);
  assert.ok(!fs.existsSync(path.join(pd.dir, "node_modules")), "the checkout itself is never installed into");
  assert.equal(git(pd.dir, "status", "--porcelain"), "", "the checkout is left as it was");
});

test("a generated copy edited by hand fails; forged with its SOURCE it fails against what the commit writes", () => {
  const pd = portableDoc();
  const sha = pd.commit({ ...WORKSPACE, "fixtures/text-work/input.txt": "> a" });
  const root = tmp();
  writeSet(GEN, pd.dir, sha, { root });
  const copy = path.join(root, "made/text-work/work-cases.json");
  const source = path.join(root, "made/SOURCE");
  const good = fs.readFileSync(copy);
  const forged = Buffer.from(good.toString().replace('"work":9', '"work":8'));
  fs.writeFileSync(copy, forged);
  assert.match(checkSet(GEN, { root }).join("\n"), /made\/text-work\/work-cases\.json differs from fixtures\/text-work\/work-cases\.json at [0-9a-f]{40}/);
  fs.writeFileSync(source, fs.readFileSync(source, "utf8").replace(blobId(good), blobId(forged)));
  assert.deepEqual(checkSet(GEN, { root }), [], "offline, a forgery agrees with itself");
  assert.match(checkSet(GEN, { root, portableDoc: pd.dir }).join("\n"), new RegExp(`SOURCE does not list what ${GENERATOR} writes at ${sha}`));

  // A later commit writes other cases: the recorded commit still checks, the moved record does not.
  writeSet(GEN, pd.dir, sha, { root });
  const second = pd.commit({ "fixtures/text-work/input.txt": "> > b" });
  assert.deepEqual(checkSet(GEN, { root, portableDoc: pd.dir }), []);
  fs.writeFileSync(source, fs.readFileSync(source, "utf8").replaceAll(sha, second));
  assert.match(checkSet(GEN, { root, portableDoc: pd.dir }).join("\n"), new RegExp(`does not list what ${GENERATOR} writes at ${second}`));
  writeSet(GEN, pd.dir, second, { root });
  assert.deepEqual(checkSet(GEN, { root, portableDoc: pd.dir }), []);
});

test("a generated set whose writer makes no such file, or fails, is refused and nothing is written", () => {
  const pd = portableDoc();
  const silent = pd.commit({ ...WORKSPACE, [GENERATOR]: "// writes nothing\n", "fixtures/text-work/input.txt": "x" });
  const root = tmp();
  assert.throws(() => writeSet(GEN, pd.dir, silent, { root }), /wrote no fixtures\/text-work\/work-cases\.json/);
  assert.ok(!fs.existsSync(path.join(root, "made/SOURCE")));
  const failing = pd.commit({ [GENERATOR]: "process.exit(3);\n" });
  assert.throws(() => writeSet(GEN, pd.dir, failing, { root }));
  assert.ok(!fs.existsSync(path.join(root, "made/SOURCE")));
});

// Writers that leave a symlink where the case file is read: the file, a folder on the
// way, or the output folder itself. Each target holds bytes of its own, never copied.
const LINKED = {
  "a symlinked file pointing outside the output": [
    'fs.writeFileSync(path.join(out, "..", "outside.json"), "SECRET\\n");',
    'fs.mkdirSync(path.join(out, "text-work"), { recursive: true });',
    'fs.symlinkSync(path.join(out, "..", "outside.json"), path.join(out, "text-work/work-cases.json"));',
  ],
  "a symlinked file pointing inside the output": [
    'fs.mkdirSync(path.join(out, "text-work"), { recursive: true });',
    'fs.writeFileSync(path.join(out, "text-work/real.json"), "SECRET\\n");',
    'fs.symlinkSync("real.json", path.join(out, "text-work/work-cases.json"));',
  ],
  "a symlinked folder on the way": [
    'fs.mkdirSync(path.join(out, "..", "elsewhere"), { recursive: true });',
    'fs.writeFileSync(path.join(out, "..", "elsewhere/work-cases.json"), "SECRET\\n");',
    'fs.mkdirSync(out, { recursive: true });',
    'fs.symlinkSync(path.join(out, "..", "elsewhere"), path.join(out, "text-work"));',
  ],
  "a symlinked output folder": [
    'fs.mkdirSync(path.join(out, "..", "elsewhere/text-work"), { recursive: true });',
    'fs.writeFileSync(path.join(out, "..", "elsewhere/text-work/work-cases.json"), "SECRET\\n");',
    'fs.symlinkSync(path.join(out, "..", "elsewhere"), out);',
  ],
};

test("a generated file read through a symlink (the file, a folder on the way, the output folder) is refused before it is read", () => {
  const pd = portableDoc();
  for (const [shape, body] of Object.entries(LINKED)) {
    const sha = pd.commit({ ...WORKSPACE, "fixtures/text-work/input.txt": "> a", [GENERATOR]: ['import fs from "node:fs";', 'import path from "node:path";', "const out = process.argv[2];", ...body].join("\n") });
    const root = tmp();
    assert.throws(() => writeSet(GEN, pd.dir, sha, { root }), /wrote fixtures\/text-work\/work-cases\.json, which goes through the symlink (its output folder|text-work|text-work\/work-cases\.json)/, shape);
    assert.ok(!fs.existsSync(path.join(root, "made")), `${shape}: nothing is written`);
  }

  // The same refusal, read directly: every link is named, and a plain file is let through.
  const scratch = tmp();
  const out = path.join(scratch, "out");
  fs.mkdirSync(path.join(out, "text-work"), { recursive: true });
  fs.writeFileSync(path.join(out, "text-work/plain.json"), "{}\n");
  fs.writeFileSync(path.join(scratch, "outside.json"), "SECRET\n");
  fs.symlinkSync(path.join(scratch, "outside.json"), path.join(out, "text-work/link.json"));
  fs.symlinkSync(path.join(out, "text-work"), path.join(out, "linked"));
  assert.equal(generatedFile(scratch, out, "text-work/plain.json"), fs.realpathSync(path.join(out, "text-work/plain.json")));
  assert.deepEqual(generatedFile(scratch, out, "text-work/link.json"), { why: "goes through the symlink text-work/link.json" });
  assert.deepEqual(generatedFile(scratch, out, "linked/plain.json"), { why: "goes through the symlink linked" });
  assert.deepEqual(generatedFile(scratch, out, "text-work/none.json"), { why: "missing" });
  assert.deepEqual(generatedFile(scratch, out, "text-work"), { why: "holds text-work as something other than a plain file" });
  assert.deepEqual(generatedFile(scratch, out, "text-work/../outside.json"), { why: 'has an empty, "." or ".." segment' });
  assert.deepEqual(generatedFile(tmp(), out, "text-work/plain.json"), { why: "has an output folder outside the scratch folder" });
});

test("write --set copies only that set: the other set's files and SOURCE stay byte for byte as they were", () => {
  const pd = portableDoc();
  const first = pd.commit({ "fixtures/broken/a.json": '{"a":1}\n', "fixtures/valid/b.json": "[]\n", "fixtures/other/c.json": "{}\n" });
  const OTHER = { dir: "others", from: ["fixtures/other"] };
  const sets = [SET, OTHER];
  const root = tmp();
  assert.deepEqual(writeSets(selectSets(undefined, sets), pd.dir, first, { root }), [["copies", 2], ["others", 1]]);

  const snapshot = (dir) => Object.fromEntries(fs.readdirSync(path.join(root, dir), { recursive: true }).filter((f) => fs.statSync(path.join(root, dir, f)).isFile()).sort().map((f) => [f, fs.readFileSync(path.join(root, dir, f))]));
  const before = snapshot("others");
  assert.deepEqual(Object.keys(before), ["SOURCE", "other/c.json"]);

  const second = pd.commit({ "fixtures/broken/a.json": '{"a":2}\n', "fixtures/other/c.json": '{"c":2}\n' });
  const only = selectSets("copies/", sets);
  assert.deepEqual(only, [SET]);
  assert.deepEqual(writeSets(only, pd.dir, second, { root }), [["copies", 2]]);

  assert.equal(fs.readFileSync(path.join(root, "copies/broken/a.json"), "utf8"), '{"a":2}\n');
  assert.equal(readSource(SET, root).sha, second);
  const afterwards = snapshot("others");
  assert.deepEqual(Object.keys(afterwards), Object.keys(before));
  for (const [f, bytes] of Object.entries(before)) assert.ok(afterwards[f].equals(bytes), `others/${f} changed`);
  assert.equal(readSource(OTHER, root).sha, first);
  assert.deepEqual(checkSet(SET, { root, portableDoc: pd.dir }), []);
  assert.deepEqual(checkSet(OTHER, { root, portableDoc: pd.dir }), []);
});

test("each of the repo's sets records one commit and only files under its folders, and write --set refuses a set it does not hold", () => {
  for (const set of SETS) {
    const { sha, files } = readSource(set);
    assert.match(sha, /^[0-9a-f]{40}$/, set.dir);
    assert.ok(files.size > 0, set.dir);
    for (const file of files.keys()) assert.ok(set.from.some((from) => file.startsWith(`${from}/`)), `${set.dir}: ${file}`);
  }
  assert.ok(SETS.some((s) => s.from.includes("fixtures/list-split")), "the list-split cases are a set");
  const env = { ...process.env };
  delete env[CHECKOUT_ENV];
  const unknown = spawnSync(process.execPath, [SCRIPT, "write", tmp(), "--set", "no/such/dir"], { encoding: "utf8", env });
  assert.equal(unknown.status, 2);
  assert.match(unknown.stderr, /no set holds no\/such\/dir/);
});
