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
  // The canvas releases its queue on the next task, ahead of the canvas debounce.
  await new Promise(resolve => setTimeout(resolve, 0));
  assert.deepEqual(liveTexts(canvas), ["latest", "Keep me"]);
  assert.deepEqual(canvas.blocks, [code, sibling], "the original baseline survives until save");
  assert.equal(canvas.hasPendingChanges(), true);
  assert.equal(canvas.flushPendingChanges(), true);
  assert.deepEqual(batches, [[{ op: "patch-block", id: "sample", patch: { value: "latest" } }]]);
});

test("hasPendingChanges sees the captured code edit before projection", async (t) => {
  const { canvas, batches, type } = await setup(t);
  assert.equal(canvas.hasPendingChanges(), false);
  type();
  assert.equal(canvas.hasPendingChanges(), true);
  assert.equal(canvas._editor.state.doc.firstChild.attrs.value, "before", "probing does not project");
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

const toc = { id: "contents", type: "toc", items: [{ text: "Research | Development", level: 1 }] };

test("checking an untouched TOC never parses its literal pipe as an anchor", async (t) => {
  const { canvas, batches } = await mount([toc, sibling]);
  t.after(() => canvas.remove());
  const doc = canvas._editor.state.doc;
  let flushes = 0;
  const entries = canvas.querySelector('[data-test-id="paper-toc-items"]');
  entries.closest("[data-bp-type]").addEventListener("bp-flush-node", () => flushes++);
  entries.focus();
  assert.equal(canvas.hasPendingChanges(), false);
  entries.blur();
  assert.equal(canvas.flushPendingChanges(), false);
  assert.equal(flushes, 0, "clean nodes receive no flush event");
  assert.equal(canvas._editor.state.doc, doc);
  assert.deepEqual(canvas.blocks[0].items, toc.items);
  assert.deepEqual(batches, []);
});

test("a focused but untouched field label never overwrites the remote label", async (t) => {
  const field = { id: "name", type: "field-string", label: "Previous", value: "value" };
  const { canvas, batches } = await mount([field, sibling]);
  t.after(() => canvas.remove());
  const label = canvas.querySelector(".bp-canvas-field-label");
  label.focus();
  assert.equal(document.activeElement, label);
  canvas.applyServerBlocks([{ ...field, label: "Remote" }, sibling]);
  assert.equal(canvas._editor.state.doc.firstChild.attrs.label, "Remote");
  assert.equal(canvas.hasPendingChanges(), false);
  assert.equal(canvas.flushPendingChanges(), false);
  label.blur();
  assert.equal(label.textContent, "Remote");
  assert.equal(canvas._editor.state.doc.firstChild.attrs.label, "Remote");
  assert.equal(canvas.hasPendingChanges(), false);
  assert.deepEqual(batches, []);
});

test("changing TOC numbering leaves untouched entry text alone", async (t) => {
  const { canvas, batches } = await mount([toc, sibling]);
  t.after(() => canvas.remove());
  const numbered = canvas.querySelector('[data-test-id="paper-toc-numbered"]');
  numbered.checked = true;
  numbered.dispatchEvent(new window.Event("change", { bubbles: true }));
  assert.equal(canvas.flushPendingChanges(), true);
  assert.deepEqual(batches, [[{ op: "patch-block", id: toc.id, patch: { numbered: true, items: toc.items } }]]);
  assert.deepEqual(canvas.blocks[0].items, toc.items);
});

test("a field label and value buffered together survive a replacement and flush once", async (t) => {
  const field = { id: "name", type: "field-string", label: "Previous", value: "value" };
  const { canvas, batches } = await mount([field, sibling]);
  t.after(() => canvas.remove());
  const label = canvas.querySelector(".bp-canvas-field-label");
  const value = canvas.querySelector(".bp-canvas-field-control");
  label.textContent = "Edited";
  label.dispatchEvent(new window.Event("input", { bubbles: true }));
  assert.equal(canvas.hasPendingChanges(), true);
  assert.equal(canvas._editor.state.doc.firstChild.attrs.label, "Previous");
  value.value = "latest";
  value.dispatchEvent(new window.Event("input", { bubbles: true }));
  canvas.applyServerBlocks([sibling]);
  assert.equal(canvas.flushPendingChanges(), true);
  assert.equal(canvas.flushPendingChanges(), false);
  assert.deepEqual(batches, [[{ op: "patch-block", id: field.id, patch: { label: "Edited", value: "latest" } }]]);
});

test("reverting an outline edit before flush preserves literal pipes", async (t) => {
  const { canvas, batches } = await mount([toc, sibling]);
  t.after(() => canvas.remove());
  const entries = canvas.querySelector('[data-test-id="paper-toc-items"]');
  const original = entries.value;
  entries.value += "!";
  entries.dispatchEvent(new window.Event("input", { bubbles: true }));
  assert.equal(canvas.hasPendingChanges(), true);
  entries.value = original;
  entries.dispatchEvent(new window.Event("input", { bubbles: true }));
  assert.equal(canvas.flushPendingChanges(), false);
  assert.equal(canvas.hasPendingChanges(), false);
  assert.deepEqual(canvas.blocks[0].items, toc.items);
  assert.deepEqual(batches, []);
});

function edit(control, value) {
  control.focus();
  control.value = value;
  control.dispatchEvent(new window.Event("input", { bubbles: true }));
}

test("blurring an untouched action label preserves a pending URL edit", async (t) => {
  const block = { id: "link", type: "action", label: "Read", href: "/before" };
  const { canvas, batches } = await mount([block, sibling]);
  t.after(() => canvas.remove());
  edit(canvas.querySelector(".bp-canvas-action-href"), "/latest");
  const label = canvas.querySelector('[data-test-id="paper-action-label"]');
  label.focus();
  label.blur();
  assert.equal(canvas.hasPendingChanges(), true);
  assert.equal(canvas.flushPendingChanges(), true);
  assert.deepEqual(batches, [[{ op: "patch-block", id: block.id, patch: { label: block.label, href: "/latest" } }]]);
  assert.equal(canvas.hasPendingChanges(), false);
  assert.equal(canvas.flushPendingChanges(), false);
});

test("a blurred string field keeps the accepted server value without sending a patch", async (t) => {
  const field = { id: "field", type: "field-string", value: "Original" };
  const { canvas, batches } = await mount([field, sibling]);
  t.after(() => canvas.remove());
  const control = canvas.querySelector(".bp-canvas-field-control");
  edit(control, "Local");
  control.blur();
  assert.equal(canvas.hasPendingChanges(), true);
  canvas.resolveConflictWithServerBlocks([{ ...field, value: "Remote" }, sibling]);
  assert.equal(canvas.flushPendingChanges(), false);
  assert.equal(canvas.querySelector(".bp-canvas-field-control").value, "Remote");
  await new Promise(resolve => setTimeout(resolve, 350));
  assert.equal(canvas._editor.state.doc.firstChild.attrs.value, "Remote");
  assert.equal(canvas.hasPendingChanges(), false);
  assert.deepEqual(batches, []);
});

test("a buffered field edit never patches a new field inserted before it", async (t) => {
  const field = { id: "field", type: "field-string", value: "Original" };
  const inserted = { id: "new-field", type: "field-string", value: "Inserted" };
  const { canvas, batches } = await mount([code, field, sibling]);
  t.after(() => canvas.remove());
  const control = canvas.querySelector(".bp-canvas-field-control");
  edit(canvas.querySelector(".bp-canvas-code-area"), "review");
  edit(control, "Local");
  control.blur();
  assert.equal(canvas.hasPendingChanges(), true);
  assert.equal(canvas.resolveConflictWithServerBlocksV2([
    { ...code, value: "Remote" }, inserted, { ...field, label: "Remote label" }, sibling,
  ], { discardIds: [code.id], token: canvas.pendingInputScope().token }), true);
  // Changing the original label prevents a suffix match, so ProseMirror
  // reuses the buffered control for new-field. Exercise its actual timer.
  assert.equal(canvas.querySelector(".bp-canvas-field-control"), control);
  await new Promise(resolve => setTimeout(resolve, 350));
  canvas.flushPendingChanges();
  assert.deepEqual(batches.flat().filter(op => op.op === "patch-block" && op.id === inserted.id), []);
  assert.deepEqual(batches.flat(), [{ op: "patch-block", id: field.id, patch: { value: "Local" } }]);
  assert.equal(canvas._editor.state.doc.child(1).attrs.bpId, inserted.id);
  assert.equal(canvas._editor.state.doc.child(1).attrs.value, inserted.value);
  assert.equal(canvas.querySelector(".bp-canvas-field-control").value, inserted.value);
});
