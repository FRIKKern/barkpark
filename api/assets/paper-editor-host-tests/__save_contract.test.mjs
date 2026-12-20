// Core owns the HTTP fixture. The editor owns the op builder and the executable
// host recipe in EMBED-CONTRACT.md (also mounted in __canvas_http_host.test.mjs).
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { blockToTiptap, buildPatchBlockOp } from "../paper-editor/src/convert.js";

const raw = readFileSync(new URL("../../test/fixtures/save_contract.json", import.meta.url));
assert.equal(createHash("sha256").update(raw).digest("hex"),
  "c3e8462e95a8b35a477e7b3b118d3b238bd56385fd3ecb653f24900f1c81206c",
  "Core save contract changed. Review the capture before repinning.");
const { stale, save } = JSON.parse(raw).document;
const doc = readFileSync(new URL("../paper-editor/EMBED-CONTRACT.md", import.meta.url), "utf8");
const recipe = doc.split("<!-- http-host:begin -->")[1].split("<!-- http-host:end -->")[0]
  .replace(/^\s*```js\s*/, "").replace(/```\s*$/, "");

const block = { id: "p1", type: "paragraph", content: [{ type: "text", value: "Before" }] };
const edited = blockToTiptap(block);
edited.content[0].content[0].text = "After";
const ops = [buildPatchBlockOp(edited, block.id, block.type)];
const path = "/w/default/p/default/v1/data/doc/production/article/article";
const posts = [];
const readbacks = [];
const fetch = async (url, init) => {
  if (init.method === "POST") {
    posts.push({ method: init.method, path: url, body: JSON.parse(init.body) });
    const { status, body } = posts.length === 1 ? stale.response : save.response;
    return Response.json(body, { status });
  }
  readbacks.push(url);
  if (posts.length === 1) {
    const current = stale.response.body.error.details.actual;
    return Response.json({ result: { _rev: current, blocks: [block] } });
  }
  const result = save.response.body.result;
  return Response.json({ result: { _rev: result.rev, blocks: [result.results[0].block] } });
};
const connect = new Function("fetch", recipe + "\nreturn connectCanvasOverHttp;")(fetch);

// Only the canvas event boundary is stubbed. Start one revision behind and
// require a fresh read and safe rebase before resending the same edit.
// pendingInputScope behaves as the real canvas does for one seed: the seed
// never changes, and the batch's receipt holds from identifyOpsRequest until
// its acknowledgement.
let onOps;
let receipt = null;
let tokens = 0;
const acknowledgements = [];
const rebases = [];
const canvas = {
  addEventListener(name, listener) {
    assert.equal(name, "bp-canvas-ops");
    onOps = listener;
  },
  pendingInputScope() {
    return { seed: "seed-1", parkedSeeds: [], ids: receipt ? [block.id] : [],
      token: `token-${++tokens}`, ...receipt };
  },
  identifyOpsRequest(seq, id) {
    if (seq !== 1 || !id || receipt) return false;
    receipt = { seq, requestId: id };
    return true;
  },
  rebaseSafe(seq, blocks) {
    rebases.push({ seq, blocks, posted: posts.length });
    return true;
  },
  applyServerBlocks(blocks, echoMeta) {
    assert.equal(blocks[0].content[0].value, "After");
    assert.deepEqual(echoMeta, { mode: "own", requestId: receipt?.requestId });
  },
  discardInflightOps() { assert.fail("host discarded the save"); },
  resendPendingOps() { assert.fail("host resent from the baseline"); },
  after() { assert.fail("host showed a retry button"); },
  acknowledgeOps(seq, ok) {
    assert.equal(canvas.acknowledgedSaves, true);
    acknowledgements.push([seq, ok]);
    receipt = null;
  },
};
connect(canvas, {
  opsUrl: path + "/ops", readUrl: path + "?perspective=raw",
  readBlocks: (doc) => doc.blocks, rev: "r0", onError: (error) => { throw error; },
});
await onOps({ detail: { ops, seq: 1 } });
assert.deepEqual(posts, [stale.request, save.request]);
assert.deepEqual(rebases, [{ seq: 1, blocks: [block], posted: 1 }]);
assert.deepEqual(readbacks, [path + "?perspective=raw", path + "?perspective=raw"]);
assert.deepEqual(acknowledgements, [[1, true]]);
console.log("ok Core save contract: editor patch, 412 retry and acknowledgement");
