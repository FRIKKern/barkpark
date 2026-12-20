import assert from "node:assert/strict";
import { after, test } from "node:test";
import { DEBOUNCE_MS } from "../contract.js";
import { window, mount, liveTexts, watchValueWrites } from "./source-flush-mounted-harness.mjs";

const code = (id, value) => ({ id, type: "code", value });
const area = (canvas, id) => canvas._editor.view.nodeDOM(canvas._topLevelPos(id)).querySelector("textarea");
const type = (canvas, id, value) => watchValueWrites(area(canvas, id)).type(value);
const patch = (id, value) => ({ op: "patch-block", id, patch: { value } });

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
  canvas.resolveConflictWithServerBlocks([code("a", "server")]);
  const painted = area(canvas, "a").value;
  settle();
  assert.deepEqual(batches.flat(), []);
  assert.equal(painted, "server");
  assert.deepEqual(liveTexts(canvas), ["server"]);
});

test("Use latest preserves another block and the same id in another canvas", async (t) => {
  const other = await mount([code("a", "original")]);
  t.after(() => other.canvas.remove());
  const sibling = code("b", "unchanged");
  const { canvas, batches, settle } = await setup(t, [code("a", "original"), sibling]);
  type(canvas, "a", "local");
  type(canvas, "b", "sibling edit");
  type(other.canvas, "a", "other edit");
  canvas.resolveConflictWithServerBlocks([code("a", "server"), sibling]);
  settle();
  assert.deepEqual(other.batches.flat(), [patch("a", "other edit")]);
  assert.deepEqual(batches.flat(), [patch("b", "sibling edit")]);
  assert.deepEqual(liveTexts(canvas), ["server", "sibling edit"]);
});

test("inserting code before a changed block cannot send its buffer to the new id", async (t) => {
  const { canvas, batches, settle } = await setup(t, [code("a", "original")]);
  const original = area(canvas, "a");
  type(canvas, "a", "local");
  canvas.resolveConflictWithServerBlocks([code("new", "inserted"), code("a", "server")]);
  assert.equal(area(canvas, "new"), original, "ProseMirror reused the original control");
  settle();
  assert.deepEqual(batches.flat(), []);
  assert.deepEqual(liveTexts(canvas), ["inserted", "server"]);
  assert.equal(area(canvas, "new").value, "inserted");
});

test("a normal server repaint keeps input for the same id", async (t) => {
  const { canvas, batches, settle } = await setup(t, [code("a", "original")]);
  type(canvas, "a", "local");
  canvas.applyServerBlocks([code("a", "remote")]);
  assert.deepEqual(liveTexts(canvas), ["remote"]);
  assert.equal(area(canvas, "a").value, "local");
  settle();
  assert.deepEqual(batches.flat(), [patch("a", "local")]);
});

test("reuse outside conflict resolution also drops the old write and allows new input", async (t) => {
  const { canvas, batches, settle } = await setup(t, [code("a", "original")]);
  const original = area(canvas, "a");
  type(canvas, "a", "local");
  canvas.applyServerBlocks([code("new", "original"), code("a", "remote")]);
  assert.equal(area(canvas, "new"), original, "the control changed id without changing its stored value");
  assert.equal(original.value, "original");
  settle();
  assert.deepEqual(batches.flat(), []);
  type(canvas, "new", "fresh");
  settle();
  assert.deepEqual(batches.flat(), [patch("new", "fresh")]);
});
