#!/usr/bin/env node
// The one way cases shared with portable-doc enter this repo. portable-doc writes its
// shared cases under fixtures/ (its scripts/write-shared-cases.mjs) and commits them;
// this copies them from one portable-doc commit, byte for byte, and records that commit
// and every file's git blob id in the set's SOURCE. Never copy or edit them by hand.
//
//   node scripts/copy-portable-doc-cases.mjs write <portable-doc checkout> [<commit>]
//       copy every set below from <commit> (default: the checkout's HEAD)
//   node scripts/copy-portable-doc-cases.mjs check [<portable-doc checkout>]
//       every copy is the blob its SOURCE lists, file for file; with a checkout, the
//       SOURCE's listing is also what git ls-tree prints at the recorded commit
//
// The test beside this runs `check` without a checkout in CI, so it compares the copies
// with the blob ids the SOURCE recorded at that commit; `write` and `check <checkout>`
// compare against portable-doc itself. A set with no files fails (Z8).
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

export const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
export const REPO = "FRIKKern/portable-doc";

// Each set: the folder in this repo that holds the copies, and the portable-doc folders
// under fixtures/ it copies. Add a set here, then run `write`.
export const SETS = Object.freeze([
  Object.freeze({ dir: "api/test/support/fixtures/portable-doc-validate", from: Object.freeze(["fixtures/broken", "fixtures/valid"]) }),
]);

const SHA = /^[0-9a-f]{40}$/;
const LINE = /^100644 blob ([0-9a-f]{40})\t(fixtures\/\S+)$/;

/** The git blob id of some bytes, as `git hash-object` prints it. */
export const blobId = (bytes) => createHash("sha1").update(`blob ${bytes.length}\0`).update(bytes).digest("hex");

const git = (cwd, args, opts = {}) => execFileSync("git", ["-C", cwd, ...args], { maxBuffer: 64 * 1024 * 1024, ...opts });

/** The SOURCE text for a set copied at `sha`, given `git ls-tree -r` lines for it. */
export function sourceText(set, sha, lines) {
  return [
    `${REPO} ${sha}`,
    `${set.from.join(" and ")}, copied byte for byte by scripts/copy-portable-doc-cases.mjs; never edit them by hand. The lines below are`,
    `git -C portable-doc ls-tree -r ${sha} ${set.from.join(" ")}`,
    "",
    ...lines,
    "",
  ].join("\n");
}

/** Read a set's SOURCE: { sha, files: Map(fixtures path → blob id), lines }, or throw saying what is wrong. */
export function readSource(set, root = ROOT) {
  const file = path.join(root, set.dir, "SOURCE");
  if (!fs.existsSync(file)) throw new Error(`${set.dir}/SOURCE is missing`);
  const text = fs.readFileSync(file, "utf8");
  const [head] = text.split("\n");
  const [repo, sha] = head.split(" ");
  if (repo !== REPO || !SHA.test(sha ?? "")) throw new Error(`${set.dir}/SOURCE: the first line is not "${REPO} <40-hex commit>"`);
  const lines = text.split("\n").filter((l) => l.startsWith("100644 blob "));
  const files = new Map();
  for (const l of lines) {
    const m = LINE.exec(l);
    if (!m) throw new Error(`${set.dir}/SOURCE: unreadable line ${JSON.stringify(l)}`);
    if (!set.from.some((from) => m[2].startsWith(`${from}/`))) throw new Error(`${set.dir}/SOURCE lists ${m[2]}, outside ${set.from.join(", ")}`);
    files.set(m[2], m[1]);
  }
  if (text !== sourceText(set, sha, lines)) throw new Error(`${set.dir}/SOURCE is not what the script writes; rerun write, never edit it by hand`);
  return { sha, files, lines };
}

const local = (set, fixturesPath) => path.join(set.dir, fixturesPath.slice("fixtures/".length));

function copiesOnDisk(set, root) {
  const out = [];
  for (const from of set.from) {
    const dir = path.join(root, local(set, from));
    if (!fs.existsSync(dir)) continue;
    for (const e of fs.readdirSync(dir, { recursive: true, withFileTypes: true })) {
      if (e.isFile()) out.push(`${from}/${path.relative(dir, path.join(e.parentPath, e.name)).split(path.sep).join("/")}`);
    }
  }
  return out.sort();
}

/** Every way the set's copies differ from its SOURCE (and, with a checkout, from the recorded commit). */
export function checkSet(set, { root = ROOT, portableDoc } = {}) {
  let source;
  try {
    source = readSource(set, root);
  } catch (e) {
    return [e.message];
  }
  const errors = [];
  if (source.files.size === 0) errors.push(`${set.dir}/SOURCE lists no files: a set with nothing to check fails`);
  for (const [file, id] of source.files) {
    const copy = path.join(root, local(set, file));
    if (!fs.existsSync(copy)) errors.push(`${local(set, file)} is missing (SOURCE lists ${file})`);
    else if (blobId(fs.readFileSync(copy)) !== id) errors.push(`${local(set, file)} differs from ${file} at ${source.sha}`);
  }
  for (const file of copiesOnDisk(set, root)) {
    if (!source.files.has(file)) errors.push(`${local(set, file)} is not in SOURCE: it was not copied from ${source.sha}`);
  }
  if (portableDoc) {
    let listed;
    try {
      listed = git(portableDoc, ["ls-tree", "-r", source.sha, ...set.from], { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] });
    } catch {
      return [...errors, `${source.sha} is not a commit in ${portableDoc}; fetch it, then check again`];
    }
    const want = listed.split("\n").filter(Boolean);
    if (want.join("\n") !== source.lines.join("\n")) errors.push(`${set.dir}/SOURCE does not list what ${source.sha} holds under ${set.from.join(", ")}; rerun write`);
  }
  return errors;
}

/** Copy one set from `sha` of a portable-doc checkout and write its SOURCE. */
export function writeSet(set, portableDoc, sha, { root = ROOT } = {}) {
  const listed = git(portableDoc, ["ls-tree", "-r", sha, ...set.from], { encoding: "utf8" }).split("\n").filter(Boolean);
  const lines = [];
  for (const l of listed) {
    const m = LINE.exec(l);
    if (!m) throw new Error(`portable-doc ${sha}: ${JSON.stringify(l)} is not a plain file`);
    lines.push(l);
  }
  if (!lines.length) throw new Error(`portable-doc ${sha} has nothing under ${set.from.join(", ")}`);
  for (const from of set.from) fs.rmSync(path.join(root, local(set, from)), { recursive: true, force: true });
  for (const l of lines) {
    const [, id, file] = LINE.exec(l);
    const bytes = git(portableDoc, ["cat-file", "blob", id]);
    const target = path.join(root, local(set, file));
    fs.mkdirSync(path.dirname(target), { recursive: true });
    fs.writeFileSync(target, bytes);
  }
  fs.mkdirSync(path.join(root, set.dir), { recursive: true });
  fs.writeFileSync(path.join(root, set.dir, "SOURCE"), sourceText(set, sha, lines));
  return lines.length;
}

const USAGE = `usage:
  node scripts/copy-portable-doc-cases.mjs write <portable-doc checkout> [<commit>]
  node scripts/copy-portable-doc-cases.mjs check [<portable-doc checkout>]`;

if (process.argv[1] && fs.realpathSync(process.argv[1]) === fs.realpathSync(fileURLToPath(import.meta.url))) {
  const [verb, checkout, commit, ...rest] = process.argv.slice(2);
  const bad = rest.length || (verb === "write" ? !checkout : verb !== "check" || commit) || [checkout, commit].some((a) => a?.startsWith("-"));
  if (bad) {
    console.error(USAGE);
    process.exit(2);
  }
  const portableDoc = checkout && path.resolve(checkout);
  if (verb === "write") {
    const sha = git(portableDoc, ["rev-parse", "--verify", `${commit ?? "HEAD"}^{commit}`], { encoding: "utf8" }).trim();
    for (const set of SETS) console.log(`${set.dir}: ${writeSet(set, portableDoc, sha)} file(s) from ${REPO} ${sha}`);
  } else {
    const errors = SETS.length ? SETS.flatMap((set) => checkSet(set, { portableDoc })) : ["no shared sets: a check with nothing to check fails"];
    for (const e of errors) console.error(e);
    if (errors.length) process.exit(1);
    console.log(`${SETS.length} shared set(s) match their SOURCE${portableDoc ? " and portable-doc" : ""}`);
  }
}
