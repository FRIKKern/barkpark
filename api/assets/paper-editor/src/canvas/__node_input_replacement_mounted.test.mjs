import assert from "node:assert/strict";
import { after, test } from "node:test";
import { window, mount, paragraph, liveTexts } from "./source-flush-mounted-harness.mjs";

after(() => window.close());

const sibling = paragraph("other", "Keep me");
const code = { type: "code", id: "sample", value: "before" };

async function setup(t) {
  const { canvas, batches } = await mount([code, sibling]);
  t.after(() => canvas.remove());
  const area = canvas.querySelector(".bp-canvas-code-area");
  const type = () => {
    area.focus();
    area.value = "latest";
    area.dispatchEvent(new window.Event("input", { bubbles: true }));
    assert.equal(canvas._editor.state.doc.firstChild.attrs.value, "before", "only the node has the input");
  };
  return { canvas, area, batches, type };
}

test("a queued removal on blur preserves code typed before the node timer fires", async (t) => {
  const { canvas, area, batches, type } = await setup(t);
  canvas._editor.view.focus();
  canvas.applyServerBlocks([sibling]);
  assert.deepEqual(canvas._pendingServerBlocks, [sibling]);
  type();
  area.blur();
  // The canvas releases its queue on the next task, ahead of the code debounce.
  await new Promise(resolve => setTimeout(resolve, 0));
  assert.deepEqual(liveTexts(canvas), ["latest", "Keep me"]);
  assert.deepEqual(canvas.blocks, [code, sibling], "the original baseline survives until save");
  assert.equal(canvas.hasPendingChanges(), true);
  assert.equal(canvas.flushPendingChanges(), true);
  assert.deepEqual(batches, [[{ op: "patch-block", id: "sample", patch: { value: "latest" } }]]);
});

test("hasPendingChanges sees the code node timer before the canvas debounce starts", async (t) => {
  const { canvas, batches, type } = await setup(t);
  assert.equal(canvas.hasPendingChanges(), false);
  type();
  assert.equal(canvas.hasPendingChanges(), true);
  assert.equal(batches.length, 0, "checking for edits does not send a batch");
});

for (const liveRemote of [false, true]) {
  test(`an immediate server removal respects buffered code with liveRemote=${liveRemote}`, async (t) => {
    const { canvas, area, type } = await setup(t);
    canvas.liveRemote = liveRemote;
    type();
    area.blur();
    canvas.applyServerBlocks([sibling]);
    assert.deepEqual(liveTexts(canvas), ["latest", "Keep me"]);
    assert.equal(canvas.hasPendingChanges(), true);
  });
}

test("a reverted code edit lets the queued removal through without a save", async (t) => {
  const { canvas, area, batches, type } = await setup(t);
  canvas._editor.view.focus();
  canvas.applyServerBlocks([sibling]);
  type();
  area.value = code.value;
  area.dispatchEvent(new window.Event("input", { bubbles: true }));
  area.blur();
  await new Promise(resolve => setTimeout(resolve, 0));
  assert.deepEqual(liveTexts(canvas), ["Keep me"]);
  assert.equal(canvas.hasPendingChanges(), false);
  assert.equal(batches.length, 0);
});
