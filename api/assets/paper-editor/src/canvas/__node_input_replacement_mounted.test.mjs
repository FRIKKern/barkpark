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
  assert.equal(canvas._editor.state.doc.firstChild.attrs.value, "before", "checking leaves the timer private");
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
  if (control.matches("input, textarea")) control.value = value;
  else control.textContent = value;
  control.dispatchEvent(new window.Event("input", { bubbles: true }));
}

test("Use latest discards a blurred field edit before painting the accepted value", async (t) => {
  const field = { id: "name", type: "field-string", value: "Original" };
  const { canvas, batches } = await mount([field, sibling]);
  t.after(() => canvas.remove());
  const value = canvas.querySelector(".bp-canvas-field-control");
  edit(value, "Local");
  value.blur();
  assert.equal(canvas.hasPendingChanges(), true);
  canvas.resolveConflictWithServerBlocks([{ ...field, value: "Remote" }, sibling], { discardLocal: [field.id] });
  assert.equal(canvas.flushPendingChanges(), false);
  assert.equal(canvas.querySelector(".bp-canvas-field-control").value, "Remote");
  assert.equal(canvas.hasPendingChanges(), false);
  await new Promise(resolve => setTimeout(resolve, 350));
  assert.equal(canvas._editor.state.doc.firstChild.attrs.value, "Remote");
  assert.deepEqual(batches, []);
});

test("Use latest clears simultaneous private writes without remounting clean siblings", async (t) => {
  const field = { id: "name", type: "field-string", label: "Before", value: "Original" };
  const diagram = { id: "flow", type: "diagram", source: "A-->B", caption: "Before" };
  const { canvas, batches } = await mount([code, field, diagram, toc, sibling]);
  t.after(() => canvas.remove());
  const entries = canvas.querySelector('[data-test-id="paper-toc-items"]');
  const caption = canvas.querySelector(".bp-canvas-diagram-figure figcaption");
  edit(canvas.querySelector(".bp-canvas-code-area"), "Local code");
  edit(canvas.querySelector(".bp-canvas-field-control"), "Local value");
  edit(caption, "Local caption");
  assert.equal(canvas.hasPendingChanges(), true);
  canvas.resolveConflictWithServerBlocks([
    code, { ...field, value: "Remote" }, { ...diagram, caption: "Remote caption" }, toc, sibling,
  ], { discardLocal: [code.id, field.id, diagram.id] });
  assert.equal(canvas.querySelector(".bp-canvas-code-area").value, code.value);
  assert.equal(canvas.querySelector(".bp-canvas-field-control").value, "Remote");
  assert.equal(caption.textContent, "Remote caption");
  assert.equal(canvas.querySelector('[data-test-id="paper-toc-items"]'), entries);
  assert.equal(canvas.hasPendingChanges(), false);
  assert.equal(canvas.flushPendingChanges(), false);
  assert.deepEqual(batches, []);
});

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

// Exercise each private-input node view in isolation within one real document.
// A previous control's debounce must never make a later control look saveable.
test("every buffered node type reporting a changed input emits an op on flush", async (t) => {
  const body = id => [paragraph(id, "Body")];
  const cases = [
    [code, ".bp-canvas-code-area"],
    [{ type: "action", label: "Read", href: "/before" }, ".bp-canvas-action-href", "/latest"],
    [{ type: "callout", title: "First", tone: "info", text: "Body" }, '[aria-label="Callout title"]'],
    [{ type: "card", slots: { title: [{ type: "heading", text: "First" }], body: body("card-body") } }, '[data-test-id="paper-card-title"]'],
    [{ type: "diagram", source: "A-->B" }, ".bp-canvas-diagram-area", "A-->C"],
    [{ type: "expandable", summary: "First", blocks: body("details") }, ".bp-expandable__summary"],
    [{ type: "figure", caption: "First", child: { type: "image", src: "/figure.png" } }, ".bp-canvas-figure-caption-input"],
    [{ type: "image", src: "/image.png", alt: "First" }, ".bp-canvas-image-alt"],
    [{ type: "note", label: "First", text: "Body" }, '[data-test-id="paper-note-label"]'],
    [{ type: "section", title: "First", blocks: body("section-body") }, '[data-test-id="paper-section-title"]'],
    [{ type: "stage", title: "First", kind: "release" }, '[data-test-id="paper-stage-title"]'],
    [{ type: "steps", steps: [{ id: "one", title: "First", blocks: body("step-body") }] }, '[data-test-id="paper-step-title"]'],
    [{ type: "tabs", tabs: [{ id: "two", label: "First", blocks: body("tab-body") }] }, '[data-test-id="paper-tab-title"]'],
    [{ type: "task-list", title: "First", query: { label: "team:a" } }, ".bp-canvas-tasklist-title"],
    [{ type: "diff", diff: "+one" }, '[data-bp-type="diff"] .bp-canvas-technical-area', "+latest"],
    [{ type: "filetree", text: "one" }, '[data-bp-type="filetree"] .bp-canvas-technical-area'],
    [{ type: "equation", tex: "x" }, '[data-test-id="paper-equation-tex"]'],
    [{ type: "footnote", notes: [] }, '[data-test-id="paper-footnote-notes"]'],
    [toc, '[data-test-id="paper-toc-items"]'],
    [{ type: "video", src: "/before" }, '[data-test-id="paper-video-src"]', "/latest"],
    ...["cards", "notes", "pipeline", "stats", "stat-grid"].map(type => [
      { type }, `[data-bp-type="${type}"] .bp-fleet-edit-area`, '[{"title":"latest"}]',
    ]),
    ...["tasks", "task-detail", "task-board", "roadmap"].map(type => [
      { type }, `[data-bp-type="${type}"] .bp-fleet-edit-area`, '{"label":"latest"}',
    ]),
    ...[["stat", "label"], ["heatmap", "mode"], ["chart", "series"]].map(([type, key]) => [
      { type }, `[data-bp-type="${type}"] .bp-fleet-edit-area`, JSON.stringify({ [key]: type === "chart" ? [] : "latest" }),
    ]),
    ...["duel", "lineage"].map(type => [
      { type }, `[data-bp-type="${type}"] .bp-fleet-datum-field`,
    ]),
    ...["string", "slug", "text"].map(kind => [
      { type: "field-" + kind, value: "before" }, `[data-field-type="field-${kind}"] .bp-canvas-field-control`,
    ]),
    ...["reference", "image", "boolean", "number", "select", "color", "datetime"].map(kind => [
      { type: "field-" + kind, label: "First" }, `[data-field-type="field-${kind}"] .bp-canvas-field-label`,
    ]),
  ];
  const blocks = cases.map(([block]) => ({ ...block, id: block.type }));
  const { canvas, batches } = await mount([...blocks, sibling]);
  t.after(() => canvas.remove());
  for (const [{ type }, selector, value = "latest"] of cases) {
    await t.test(type, () => {
      const control = () => canvas.querySelector(selector);
      const read = () => control().matches("input, textarea") ? control().value : control().textContent;
      assert.ok(control(), selector);
      assert.equal(canvas.hasPendingChanges(), false);
      const original = read();
      const accepted = canvas.blocks;
      edit(control(), value);
      assert.equal(canvas.hasPendingChanges(), true);
      // The accepted snapshot can equal PM even while the DOM has newer input.
      canvas.resolveConflictWithServerBlocks(accepted, { discardLocal: [type] });
      assert.equal(canvas.hasPendingChanges(), false);
      assert.equal(canvas.flushPendingChanges(), false);
      assert.equal(read(), original, "discard repaints even without a PM change");
      edit(control(), value);
      assert.equal(canvas.hasPendingChanges(), true);
      const before = batches.length;
      assert.equal(canvas.flushPendingChanges(), true);
      assert.ok(batches.slice(before).flat().some(op => op.id === type || op.block?.id === type), type);
      assert.equal(canvas.hasPendingChanges(), false);
      assert.equal(canvas.flushPendingChanges(), false);
    });
  }
});

test("a resync without a discard selection leaves buffered edits pending", async (t) => {
  const field = { id: "name", type: "field-string", value: "Original" };
  const { canvas, batches } = await mount([code, field]);
  t.after(() => canvas.remove());
  edit(canvas.querySelector(".bp-canvas-field-control"), "Unrelated");
  canvas.resolveConflictWithServerBlocks([code, field]);
  assert.equal(canvas.hasPendingChanges(), true);
  assert.equal(canvas.flushPendingChanges(), true);
  assert.deepEqual(batches, [[{ op: "patch-block", id: field.id, patch: { value: "Unrelated" } }]]);
});

for (const reordered of [false, true]) {
  test(`Use latest accepts only the chosen block with sibling drafts, reordered=${reordered}`, async (t) => {
    const field = { id: "name", type: "field-string", value: "Original" };
    const { canvas, batches } = await mount([code, field, sibling]);
    t.after(() => canvas.remove());
    const area = canvas.querySelector(".bp-canvas-code-area");
    edit(area, "Rejected");
    area.closest("[data-bp-type]").dispatchEvent(new window.CustomEvent("bp-flush-node"));
    assert.equal(canvas._editor.state.doc.firstChild.attrs.value, "Rejected");
    const end = canvas._editor.state.doc.content.size - 1;
    canvas._editor.view.dispatch(canvas._editor.state.tr.insertText("!", end));
    edit(canvas.querySelector(".bp-canvas-field-control"), "Unrelated");
    const remote = { ...code, value: "Remote" };
    canvas.resolveConflictWithServerBlocks(reordered ? [field, remote, sibling] : [remote, field, sibling],
      { discardLocal: [code.id] });
    assert.equal(canvas.querySelector(".bp-canvas-code-area").value, "Remote");
    assert.equal(canvas.querySelector(".bp-canvas-field-control").value, "Unrelated");
    assert.equal(canvas.hasPendingChanges(), true);
    assert.equal(canvas.flushPendingChanges(), true);
    assert.deepEqual(batches.flat().map(op => op.id).sort(), [field.id, sibling.id].sort());
    assert.equal(batches.flat().find(op => op.id === field.id).patch.value, "Unrelated");
    assert.equal(batches.flat().find(op => op.id === sibling.id).patch.content[0].value, "Keep me!");
  });
}
