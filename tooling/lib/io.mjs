// tooling/lib/io.mjs — the repo-root JSON reader and git runner that the
// codebase-intelligence passes share.
//
//   import { rd, git } from "../lib/io.mjs";
//
// ROOT is this checkout's top level, found the same way each pass finds its own
// (`git rev-parse --show-toplevel` from the file's directory), so a pass that
// imports these reads and runs against the same tree it did with a local copy.
//   rd(p, d)  — parse ROOT/p as JSON, or return d when the file is absent.
//   git(a)    — run git with args a in ROOT; returns stdout, throws on failure.
// Passes that need another buffer size or a non-throwing git keep their own.

import { execFileSync } from "node:child_process";
import { readFileSync, existsSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const HERE = dirname(fileURLToPath(import.meta.url));
const ROOT = execFileSync("git", ["rev-parse", "--show-toplevel"], { cwd: HERE }).toString().trim();

export const rd = (p, d) => existsSync(join(ROOT, p)) ? JSON.parse(readFileSync(join(ROOT, p), "utf8")) : d;
export const git = (a) => execFileSync("git", a, { cwd: ROOT, encoding: "utf8", maxBuffer: 512 * 1024 * 1024 });
