import assert from "node:assert/strict";
import { after, test } from "node:test";
import { DEBOUNCE_MS } from "../contract.js";
import { window, mount, liveTexts, watchValueWrites, liveIds } from "./source-flush-mounted-harness.mjs";

const code = (id, value) => ({ id, type: "code", value });
const area = (canvas, id) => canvas._editor.view.nodeDOM(canvas._topLevelPos(id)).querySelector("textarea");
const type = (canvas, id, value) => watchValueWrites(area(canvas, id)).type(value);

async function setup(t, blocks) {
  const fixture = await mount(blocks);
  t.after(() => fixture.canvas.remove());
  // Advance the node's write and the canvas batch separately. A forced flush
  // would hide a broken timer or a write scheduled after the resolution.
  t.mock.timers.enable({ apis: ["setTimeout"] });
  function settle() {
    t.mock.timers.tick(DEBOUNCE_MS);
    t.mock.timers.tick(DEBOUNCE_MS);
  }
  return { ...fixture, settle };
}

after(() => window.close());

test("Use latest keeps the accepted code and sends no patch", async (t) => {
  const { canvas, batches, settle } = await setup(t, [code("a", "original")]);
  type(canvas, "a", "local");
  assert.equal(canvas.resolveConflictWithServerBlocksV2([code("a", "server")], { discardIds: ["a"], token: canvas.pendingInputScope().token }), true);
  const painted = area(canvas, "a").value;
  settle();
  assert.deepEqual(batches.flat(), []);
  assert.equal(painted, "server");
  assert.deepEqual(liveTexts(canvas), ["server"]);
});

test("typing within 100 ms of inserting code survives its first block id", async (t) => {
  const { canvas, server, inSync, settle } = await setup(t, [code("a", "original")]);
  const { state, view } = canvas._editor;
  const pos = state.doc.content.size;
  view.dispatch(state.tr.insert(pos, state.schema.nodes.bpCode.create({ value: "" })));
  t.mock.timers.tick(80);
  assert.equal(liveIds(canvas)[1], null);
  watchValueWrites(view.nodeDOM(pos).querySelector("textarea")).type("fast edit");

  // The identity is stable through the single trailing scheduler.
  t.mock.timers.tick(DEBOUNCE_MS);
  assert.ok(liveIds(canvas)[1]);
  settle();
  assert.equal(server[1].value, "fast edit");
  assert.deepEqual(liveTexts(canvas), ["original", "fast edit"]);
  inSync("after the first id is assigned");
});

test("discarding A leaves B's timer running in the same canvas", async (t) => {
  const b = code("b", "before");
  const { canvas, batches, settle } = await setup(t, [code("a", "original"), b]);
  type(canvas, "a", "discard");
  type(canvas, "b", "keep");
  assert.equal(canvas.resolveConflictWithServerBlocksV2([code("a", "server"), b], { discardIds: ["a"], token: canvas.pendingInputScope().token }), true);
  settle();
  assert.deepEqual(batches.flat(), [{ op: "patch-block", id: "b", patch: { value: "keep" } }]);
});
