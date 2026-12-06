// check.test.mjs — the feel-law checker must pass the corpus and fail every
// plant by id. Each case plants one defect in a temp copy of this folder.
//
//   node --test tooling/page/feel/check.test.mjs   (Node 22 will not take a bare folder)

import { test } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { cpSync, copyFileSync, mkdtempSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { checkAll } from "./check.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const laws = JSON.parse(readFileSync(join(here, "laws.json"), "utf8"));
const failing = (root) => checkAll(root).filter((v) => !v.ok).map((v) => v.id);

function cli(root) {
  const r = spawnSync(process.execPath, [join(here, "check.mjs"), "--root", root], { encoding: "utf8" });
  return { code: r.status, out: r.stdout + r.stderr };
}

function inCopy(fn) {
  const root = mkdtempSync(join(tmpdir(), "feel-"));
  cpSync(here, root, { recursive: true });
  try {
    fn(root);
  } finally {
    rmSync(root, { recursive: true });
  }
}

test("the corpus holds all 6 laws and check.mjs exits 0", () => {
  assert.deepEqual(laws.map((l) => l.id), ["LAT-1", "LAT-2", "UNDO-1", "KEY-1", "SNAP-1", "SEAM-1"]);
  assert.ok(laws.every((l) => l.signer === "unsigned"));
  assert.deepEqual(failing(here), []);
  const r = cli(here);
  assert.equal(r.code, 0, r.out);
});

for (const { id } of laws) {
  test(`${id}: its plant copied into the corpus fails that law, by id`, () =>
    inCopy((root) => {
      copyFileSync(join(root, "plants", `${id}.json`), join(root, "corpus", id, "planted.json"));
      assert.deepEqual(failing(root), [id]);
      const r = cli(root);
      assert.equal(r.code, 1);
      assert.match(r.out, new RegExp(`FAIL ${id}\\n`));
    }));

  test(`${id}: a plant the check passes fails the law`, () =>
    inCopy((root) => {
      const [sample] = readdirSync(join(root, "corpus", id));
      copyFileSync(join(root, "corpus", id, sample), join(root, "plants", `${id}.json`));
      const v = checkAll(root).find((x) => x.id === id);
      assert.equal(v.ok, false);
      assert.match(v.reasons.join("\n"), /passes its own plant/);
    }));
}

test("an empty laws file exits 1", () =>
  inCopy((root) => {
    writeFileSync(join(root, "laws.json"), "[]\n");
    assert.equal(cli(root).code, 1);
  }));

test("an empty corpus folder exits 1", () =>
  inCopy((root) => {
    rmSync(join(root, "corpus", "SEAM-1"), { recursive: true });
    mkdirSync(join(root, "corpus", "SEAM-1"));
    assert.deepEqual(failing(root), ["SEAM-1"]);
    assert.equal(cli(root).code, 1);
  }));

test("a missing plant fails its law", () =>
  inCopy((root) => {
    rmSync(join(root, "plants", "UNDO-1.json"));
    assert.deepEqual(failing(root), ["UNDO-1"]);
  }));
