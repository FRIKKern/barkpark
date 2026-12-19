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
// Where the checkout comes from: the argument, else $PORTABLE_DOC_DIR. Either one makes
// the checkout required: a path that is not a git checkout, or one that lacks the
// recorded commit, fails; nothing falls back to the offline check.
//
// What each check proves. Offline (no checkout) it compares the copies with the blob ids
// their SOURCE recorded, so a hand edit of a copy, an extra or missing file, or a SOURCE
// not in the script's own words fails. It cannot catch a copy and its SOURCE forged
// together: any digest kept in this repo is recomputed by the same edit, so only
// portable-doc itself can answer that. With a checkout, the SOURCE's listing must be what
// the recorded commit holds, which catches the forgery. A set with no files fails (Z8).
//
// Paths are refused, not resolved: a SOURCE path with a "..", "." or empty segment, a
// backslash or a NUL fails, and so does a symlink anywhere under a set's folder or a
// copy whose real path leaves it. write checks the set's folder, its SOURCE and the
// folders it replaces before it changes anything on disk. The recorded commit must be
// a commit: a tree id lists the same files but says nothing about where they came from.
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
  Object.freeze({ dir: "api/test/support/fixtures/portable-doc-headings", from: Object.freeze(["fixtures/headings"]) }),
]);

const SHA = /^[0-9a-f]{40}$/;
export const CHECKOUT_ENV = "PORTABLE_DOC_DIR";
const LINE = /^100644 blob ([0-9a-f]{40})\t(fixtures\/\S+)$/;

/** The git blob id of some bytes, as `git hash-object` prints it. */
export const blobId = (bytes) => createHash("sha1").update(`blob ${bytes.length}\0`).update(bytes).digest("hex");

/** Why a fixtures path from a SOURCE or git ls-tree is unsafe to join onto a folder, or null. */
export function unsafePath(file) {
  if (typeof file !== "string" || file === "") return "is empty";
  if (file.includes("\0")) return "holds a NUL byte";
  if (file.includes("\\")) return "holds a backslash";
  if (file.startsWith("/")) return "is absolute";
  if (file.split("/").some((seg) => seg === "" || seg === "." || seg === "..")) return 'has an empty, "." or ".." segment';
  return null;
}

const git = (cwd, args, opts = {}) => execFileSync("git", ["-C", cwd, ...args], { maxBuffer: 64 * 1024 * 1024, ...opts });

/** What kind of object `sha` is in the checkout ("commit", "tree", ...), or null when it lacks it. */
function objectType(portableDoc, sha) {
  try {
    return git(portableDoc, ["cat-file", "-t", sha], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).trim();
  } catch {
    return null;
  }
}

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
  const escape = outside(set, root, file);
  if (escape) throw new Error(`${set.dir}/SOURCE ${escape}`);
  const text = fs.readFileSync(file, "utf8");
  const [head] = text.split("\n");
  const [repo, sha] = head.split(" ");
  if (repo !== REPO || !SHA.test(sha ?? "")) throw new Error(`${set.dir}/SOURCE: the first line is not "${REPO} <40-hex commit>"`);
  const lines = text.split("\n").filter((l) => l.startsWith("100644 blob "));
  const files = new Map();
  for (const l of lines) {
    const m = LINE.exec(l);
    if (!m) throw new Error(`${set.dir}/SOURCE: unreadable line ${JSON.stringify(l)}`);
    const unsafe = unsafePath(m[2]);
    if (unsafe) throw new Error(`${set.dir}/SOURCE lists ${JSON.stringify(m[2])}, which ${unsafe}`);
    if (!set.from.some((from) => m[2].startsWith(`${from}/`))) throw new Error(`${set.dir}/SOURCE lists ${m[2]}, outside ${set.from.join(", ")}`);
    files.set(m[2], m[1]);
  }
  if (text !== sourceText(set, sha, lines)) throw new Error(`${set.dir}/SOURCE is not what the script writes; rerun write, never edit it by hand`);
  return { sha, files, lines };
}

const local = (set, fixturesPath) => path.join(set.dir, fixturesPath.slice("fixtures/".length));

/** Why `file` is not a plain file or folder inside the set's folder, or null: a symlink
 * on the way from the root, or a real path that leaves the set's folder. */
function outside(set, root, file) {
  const top = path.resolve(root);
  const rel = path.relative(top, path.resolve(file));
  if (rel.startsWith("..") || path.isAbsolute(rel)) return "is outside the repo";
  let at = top;
  for (const seg of rel.split(path.sep)) {
    at = path.join(at, seg);
    if (!fs.existsSync(at) && !isLink(at)) return null;
    if (isLink(at)) return `goes through the symlink ${path.relative(top, at).split(path.sep).join("/")}`;
  }
  const real = fs.realpathSync(file);
  const home = fs.realpathSync(path.join(top, set.dir));
  if (real !== home && !real.startsWith(home + path.sep)) return `resolves outside ${set.dir}`;
  return null;
}

function isLink(p) {
  try {
    return fs.lstatSync(p).isSymbolicLink();
  } catch {
    return false;
  }
}

/** The fixtures paths of the copies on disk, and every entry that is not a plain file or folder. */
function copiesOnDisk(set, root) {
  const out = [];
  const odd = [];
  for (const from of set.from) {
    const dir = path.join(root, local(set, from));
    if (!fs.existsSync(dir) && !isLink(dir)) continue;
    if (!fs.lstatSync(dir).isDirectory()) {
      odd.push(`${local(set, from)} is not a plain folder`);
      continue;
    }
    for (const e of fs.readdirSync(dir, { recursive: true, withFileTypes: true })) {
      const rel = path.relative(root, path.join(e.parentPath, e.name)).split(path.sep).join("/");
      if (e.isFile()) out.push(`${from}/${path.relative(dir, path.join(e.parentPath, e.name)).split(path.sep).join("/")}`);
      else if (!e.isDirectory()) odd.push(`${rel} is ${e.isSymbolicLink() ? "a symlink" : "not a plain file"}; copies are plain files`);
    }
  }
  return { files: out.sort(), odd };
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
    const escape = outside(set, root, copy);
    if (escape) errors.push(`${local(set, file)} ${escape}`);
    else if (!fs.existsSync(copy)) errors.push(`${local(set, file)} is missing (SOURCE lists ${file})`);
    else if (blobId(fs.readFileSync(copy)) !== id) errors.push(`${local(set, file)} differs from ${file} at ${source.sha}`);
  }
  const disk = copiesOnDisk(set, root);
  errors.push(...disk.odd);
  for (const file of disk.files) {
    if (!source.files.has(file)) errors.push(`${local(set, file)} is not in SOURCE: it was not copied from ${source.sha}`);
  }
  if (portableDoc) {
    if (!isCheckout(portableDoc)) return [...errors, `${portableDoc} is not a git checkout of ${REPO}`];
    const type = objectType(portableDoc, source.sha);
    if (type === null) return [...errors, `${source.sha} is not a commit in ${portableDoc}; fetch it, then check again`];
    if (type !== "commit") return [...errors, `${set.dir}/SOURCE records ${source.sha}, which is a ${type} in ${portableDoc}, not a commit; rerun write`];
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

function isCheckout(dir) {
  try {
    return git(dir, ["rev-parse", "--git-dir"], { stdio: ["ignore", "pipe", "ignore"] }).length > 0;
  } catch {
    return false;
  }
}

/** Copy one set from `sha` of a portable-doc checkout and write its SOURCE. */
export function writeSet(set, portableDoc, sha, { root = ROOT } = {}) {
  const type = objectType(portableDoc, sha);
  if (type !== "commit") throw new Error(`portable-doc ${sha} is ${type ? `a ${type}` : "missing"}, not a commit`);
  const listed = git(portableDoc, ["ls-tree", "-r", sha, ...set.from], { encoding: "utf8" }).split("\n").filter(Boolean);
  const lines = [];
  for (const l of listed) {
    const m = LINE.exec(l);
    if (!m) throw new Error(`portable-doc ${sha}: ${JSON.stringify(l)} is not a plain file`);
    const unsafe = unsafePath(m[2]);
    if (unsafe) throw new Error(`portable-doc ${sha}: ${JSON.stringify(m[2])} ${unsafe}`);
    lines.push(l);
  }
  if (!lines.length) throw new Error(`portable-doc ${sha} has nothing under ${set.from.join(", ")}`);
  // Before anything changes on disk: the set's folder, its SOURCE, and the folders that
  // hold the folders write replaces. A replaced folder may itself be a link: rmSync
  // removes the link, never what it points at.
  const sourceFile = path.join(root, set.dir, "SOURCE");
  const before = [path.join(root, set.dir), sourceFile, ...set.from.map((from) => path.dirname(path.join(root, local(set, from))))];
  for (const p of before) {
    const escape = outside(set, root, p);
    if (escape) throw new Error(`${path.relative(root, p).split(path.sep).join("/")} ${escape}`);
  }
  fs.mkdirSync(path.join(root, set.dir), { recursive: true });
  for (const from of set.from) fs.rmSync(path.join(root, local(set, from)), { recursive: true, force: true });
  for (const l of lines) {
    const [, id, file] = LINE.exec(l);
    const bytes = git(portableDoc, ["cat-file", "blob", id]);
    const target = path.join(root, local(set, file));
    fs.mkdirSync(path.dirname(target), { recursive: true });
    const escape = outside(set, root, target);
    if (escape) throw new Error(`${local(set, file)} ${escape}`);
    fs.writeFileSync(target, bytes);
  }
  const escape = outside(set, root, sourceFile);
  if (escape) throw new Error(`${set.dir}/SOURCE ${escape}`);
  fs.writeFileSync(sourceFile, sourceText(set, sha, lines));
  return lines.length;
}

const USAGE = `usage:
  node scripts/copy-portable-doc-cases.mjs write <portable-doc checkout> [<commit>]
  node scripts/copy-portable-doc-cases.mjs check [<portable-doc checkout>]`;

if (process.argv[1] && fs.realpathSync(process.argv[1]) === fs.realpathSync(fileURLToPath(import.meta.url))) {
  const args = process.argv.slice(2);
  const [verb, checkout, commit, ...rest] = args;
  // An argument given but empty is refused, never read as left out: `check ""` is not
  // the offline check, and `write <checkout> ""` is not HEAD.
  if (args.slice(1).some((a) => a.trim() === "")) {
    console.error("an argument is empty: name a portable-doc checkout (and commit), or leave it out");
    console.error(USAGE);
    process.exit(2);
  }
  const bad = rest.length || (verb === "write" ? !checkout : verb !== "check" || commit) || [checkout, commit].some((a) => a?.startsWith("-"));
  if (bad) {
    console.error(USAGE);
    process.exit(2);
  }
  const fromEnv = verb === "check" && !checkout ? process.env[CHECKOUT_ENV] : undefined;
  if (fromEnv === "") {
    console.error(`${CHECKOUT_ENV} is set but empty: point it at a portable-doc checkout, or unset it to check offline`);
    process.exit(1);
  }
  const portableDoc = (checkout ?? fromEnv) && path.resolve(checkout ?? fromEnv);
  if (verb === "write") {
    const sha = git(portableDoc, ["rev-parse", "--verify", `${commit ?? "HEAD"}^{commit}`], { encoding: "utf8" }).trim();
    for (const set of SETS) console.log(`${set.dir}: ${writeSet(set, portableDoc, sha)} file(s) from ${REPO} ${sha}`);
  } else {
    const errors = SETS.length ? SETS.flatMap((set) => checkSet(set, { portableDoc })) : ["no shared sets: a check with nothing to check fails"];
    for (const e of errors) console.error(e);
    if (errors.length) process.exit(1);
    console.log(
      portableDoc
        ? `${SETS.length} shared set(s) match their SOURCE and portable-doc at ${portableDoc}`
        : `${SETS.length} shared set(s) match their SOURCE (offline: blob ids only; a checkout, or ${CHECKOUT_ENV}, also checks the recorded commit)`,
    );
  }
}
