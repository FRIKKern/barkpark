// Core owns the HTTP fixture. The editor owns the op builder and the executable
// host recipe in EMBED-CONTRACT.md (also mounted in __canvas_http_host.test.mjs).
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { blockToTiptap, buildPatchBlockOp } from "../paper-editor/src/convert.js";

const raw = readFileSync(new URL("../../test/fixtures/save_contract.json", import.meta.url));
assert.equal(createHash("sha256").update(raw).digest("hex"),
  "aa9ebba038ea2da78fe81275eafe365e16a71005da711a68425a54f8f92ee16e",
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
  const result = save.response.body.result;
  return Response.json({ result: { _rev: result.rev, blocks: [result.results[0].block] } });
};
const connect = new Function("fetch", recipe + "\nreturn connectCanvasOverHttp;")(fetch);

// Only the canvas event boundary is stubbed. Start one revision behind and
// require the host to resend exactly the same edit on error.details.actual.
let onOps;
const acknowledgements = [];
const canvas = {
  addEventListener(name, listener) {
    assert.equal(name, "bp-canvas-ops");
    onOps = listener;
  },
  identifyOpsRequest() {},
  applyServerBlocks(blocks) { assert.equal(blocks[0].content[0].value, "After"); },
  discardInflightOps() { assert.fail("host discarded the save"); },
  acknowledgeOps(seq, ok) { acknowledgements.push([seq, ok]); },
};
connect(canvas, {
  opsUrl: path + "/ops", readUrl: path + "?perspective=raw",
  readBlocks: (doc) => doc.blocks, rev: "r0",
});
await onOps({ detail: { ops, seq: 1 } });
assert.deepEqual(posts, [stale.request, save.request]);
assert.deepEqual(readbacks, [path + "?perspective=raw"]);
assert.deepEqual(acknowledgements, [[1, true]]);
console.log("ok Core save contract: editor patch, 412 retry and acknowledgement");
