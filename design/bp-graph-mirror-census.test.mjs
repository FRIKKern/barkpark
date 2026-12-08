// The bp-graph-drift workflow and its --selftest entry point run these controls
// for the shared graph mirror check.
import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { CANONICAL_REL, GRAPH_MIRRORS, graphCopyProblems } from "./bp-graph-copies.mjs";

test("graph mirror check names drift, missing files and an unregistered copy", (t) => {
  const root = mkdtempSync(join(tmpdir(), "bp-graph-mirrors-"));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  function plant(path, bytes) {
    const abs = join(root, path);
    mkdirSync(dirname(abs), { recursive: true });
    writeFileSync(abs, bytes);
  }

  assert.deepEqual(graphCopyProblems(root), [`MISSING CANONICAL ${CANONICAL_REL}`]);
  const source = Buffer.from("// synthetic graph source\n// �\n");
  for (const path of [CANONICAL_REL, ...GRAPH_MIRRORS]) plant(path, source);
  assert.deepEqual(graphCopyProblems(root), []);

  const [drifted, missing] = GRAPH_MIRRORS;
  const unregistered = "unregistered/bp-graph.js";
  const invalidUtf8 = Buffer.concat([source.subarray(0, -4), Buffer.from([0xff, 0x0a])]);
  assert.equal(invalidUtf8.toString(), source.toString());
  plant(drifted, invalidUtf8);
  rmSync(join(root, missing));
  plant(unregistered, source);
  assert.deepEqual(graphCopyProblems(root), [
    `UNREGISTERED MIRROR ${unregistered}`,
    `DRIFTED ${drifted} != ${CANONICAL_REL}`,
    `MISSING MIRROR ${missing}`,
  ]);
});
