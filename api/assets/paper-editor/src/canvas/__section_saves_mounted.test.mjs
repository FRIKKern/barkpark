// __section_saves_mounted.test.mjs — work inside a section or a fold-out always gets saved, and only whole.
//
// A change in a section goes out as patches of its children and one of its title. The check that a save holds all
// the author wrote (pending-input.js, coverage) has to count them together: a section is wholly sent when the
// stored one, with this save's patches on it, is the one on the page. Each way here once left a section that
// nobody had to send, and then no later save on the page went out.
import assert from "node:assert/strict";
import { mount as open, paragraph, run, select, tick, window } from "./__mounted_canvas.mjs";
import { applyOps } from "./__section_saves_server.mjs";

const cases = [];
const test = (name, check) => cases.push([name, check]);

const HOLDERS = {
  section: (blocks) => ({ id: "s", type: "section", title: "Title", blocks }),
  "section without a title": (blocks) => ({ id: "s", type: "section", blocks }),
  "fold-out": (blocks) => ({ id: "s", type: "expandable", summary: "Title", blocks }),
  "fold-out with children": (blocks) => ({ id: "s", type: "expandable", summary: "Title", children: blocks }),
};
const CHILDREN = {
  paragraph: paragraph("k", "one"),
  code: { id: "k", type: "code", value: "one" },
  "code with a list for its language": { id: "k", type: "code", value: "one", lang: ["js"] },
  "code with an object for its language": { id: "k", type: "code", value: "one", lang: { name: "js" } },
};

/** A page whose host holds each save until it is told what became of it. */
async function page(blocks) {
  const canvas = await open({}, [paragraph("p", "Top"), ...[blocks].flat()]);
  const host = { canvas, stored: structuredClone(canvas.blocks ?? canvas._blocks), sent: [], out: null, errors: 0 };
  canvas.addEventListener("bp-error", () => { host.errors += 1; });
  // Before the harness's own listener, which says yes at once.
  canvas.addEventListener("bp-canvas-ops", (event) => {
    event.stopImmediatePropagation();
    host.out = event.detail;
    host.sent.push(event.detail.ops);
  }, { capture: true });
  host.save = () => canvas.flushPendingChanges();
  host.accept = () => { const { seq, ops } = host.out; host.out = null; host.stored = applyOps(host.stored, ops); canvas.acknowledgeOps(seq, true); };
  host.refuse = () => { const { seq } = host.out; host.out = null; canvas.discardInflightOps(seq); };
  return host;
}
const at = (canvas, id) => { let found; canvas._editor.state.doc.descendants((node, pos) => { if (node.attrs.bpId === id) found ??= pos; }); return found; };
const change = (canvas, make) => canvas._editor.view.dispatch(make(canvas._editor.state.tr, canvas._editor.schema));
const input = (control, value) => {
  if (control.matches("input, textarea")) control.value = value; else control.textContent = value;
  control.dispatchEvent(new window.Event("input", { bubbles: true }));
};
const title = (canvas, value) => input(canvas.querySelector('[data-test-id="paper-section-title"], .bp-expandable__summary'), value);
const write = (canvas, value) => {
  const box = canvas.querySelector("textarea.bp-canvas-code-area");
  if (box) input(box, value); else { select(canvas, at(canvas, "k") + 1); canvas._editor.commands.insertContent(value); }
};
const elsewhere = (canvas, value) => { select(canvas, 1); canvas._editor.commands.insertContent(value); };
const end = (canvas, id) => at(canvas, id) + canvas._editor.state.doc.nodeAt(at(canvas, id)).nodeSize;
const add = (canvas) => change(canvas, (tr, schema) => tr.insert(end(canvas, "q"), schema.nodes.paragraph.create({ bpType: "paragraph" }, schema.text("extra"))));
const drop = (canvas) => { const from = end(canvas, "q"); change(canvas, (tr) => tr.delete(from, from + tr.doc.nodeAt(from).nodeSize)); };
const swap = (canvas, first, second) => change(canvas, (tr) => { const node = tr.doc.nodeAt(at(canvas, second)); return tr.delete(at(canvas, second), end(canvas, second)).insert(at(canvas, first), node); });
/** The save as an incomplete diff would give it: without what it says about one block. */
const without = (canvas, id) => { const diff = canvas._ro; canvas._ro = (...args) => diff.apply(canvas, args)?.filter((op) => op.id !== id); return () => { canvas._ro = diff; }; };

// What the author does; `sent` says that the first save is refused on the way.
const WAYS = {
  "a paragraph added and deleted again, with words in another": async ({ canvas }) => { add(canvas); write(canvas, "NEW"); drop(canvas); },
  "two swapped and swapped back, with words in one": async ({ canvas }) => { swap(canvas, "k", "q"); write(canvas, "NEW"); swap(canvas, "q", "k"); },
  "title and words sent, the title undone, the save refused": async (host) => { write(host.canvas, "NEW"); title(host.canvas, "Other"); host.save(); host.canvas.undo(); host.refuse(); },
  "title and words sent, both undone, the title back, the save refused": async (host) => { write(host.canvas, "NEW"); title(host.canvas, "Other"); host.save(); host.canvas.undo(); host.canvas.undo(); host.canvas.redo(); host.refuse(); },
  "title and words sent, the title written back by hand, the save refused": async (host) => { write(host.canvas, "NEW"); title(host.canvas, "Other"); host.save(); title(host.canvas, host.stored[1].title ?? host.stored[1].summary ?? ""); host.refuse(); },
  "words sent, a paragraph added and deleted, the save refused": async (host) => { write(host.canvas, "NEW"); host.save(); add(host.canvas); drop(host.canvas); host.refuse(); },
  "the section moved and words sent, moved back, the save refused": async (host) => {
    write(host.canvas, "NEW"); host.canvas.run("moveBlock", { from: 1, to: 0 }); host.save(); host.canvas.run("moveBlock", { from: 0, to: 1 }); host.refuse();
  },
  "a title written and emptied by hand, with words": async ({ canvas }) => { const was = canvas._blocks[1]; title(canvas, "Other"); title(canvas, was.title ?? was.summary ?? ""); write(canvas, "NEW"); },
};
for (const [holder, hold] of Object.entries(HOLDERS)) for (const [child, block] of Object.entries(CHILDREN)) for (const [way, work] of Object.entries(WAYS)) {
  const start = () => page(hold([structuredClone(block), paragraph("q", "two")]));
  test(`${way}: it is saved / ${child} / ${holder}`, async () => {
    const host = await start();
    await work(host);
    host.save();
    elsewhere(host.canvas, "LATER");
    if (host.out) host.accept();
    host.save();
    if (host.out) host.accept();
    assert.equal(host.errors, 0, "nothing was held back");
    assert.equal(host.canvas.hasPendingChanges(), false, "nothing is unsaved");
    assert.match(JSON.stringify(host.stored), /NEW/);
    assert.match(JSON.stringify(host.stored), /LATER/);
    assert.deepEqual(host.canvas._rt(host.stored), host.canvas._rt(host.canvas.recoverySnapshot().blocks), "what is stored is what is shown");
  });
}

// The other side of the net: what the save lacks, holds it back.
for (const [holder, hold] of Object.entries(HOLDERS)) for (const [child, block] of Object.entries(CHILDREN)) {
  const start = () => page(hold([structuredClone(block), paragraph("q", "two")]));
  for (const titled of [false, true]) test(`words in a section where a paragraph came and went, left out: held${titled ? ", though the title is there" : ""} / ${child} / ${holder}`, async () => {
    const host = await start();
    add(host.canvas); write(host.canvas, "NEW"); drop(host.canvas); if (titled) title(host.canvas, "Other");
    elsewhere(host.canvas, "LATER");
    const whole = without(host.canvas, "k");
    assert.equal(host.save(), false);
    assert.equal(host.sent.length, 0);
    assert.equal(host.canvas.hasPendingChanges(), true);
    whole();
    assert.equal(host.save(), true);
    assert.match(JSON.stringify(host.sent), /NEW/);
  });
  test(`the title left out, though the words are there: held / ${child} / ${holder}`, async () => {
    const host = await start();
    write(host.canvas, "NEW"); title(host.canvas, "Other");
    const whole = without(host.canvas, "s");
    assert.equal(host.save(), false);
    assert.equal(host.sent.length, 0);
    whole();
    assert.equal(host.save(), true);
    assert.deepEqual(host.sent[0].map((op) => op.id).sort(), ["k", "s"]);
  });
}
// What a stored block leaves out is no change: an equation says display only when it is on, and an old child has no id.
for (const [holder, hold] of Object.entries(HOLDERS)) test(`an equation and the title written in one: it is saved / ${holder}`, async () => {
  const host = await page(hold([{ id: "k", type: "equation", tex: "x" }, paragraph("q", "two")]));
  add(host.canvas); drop(host.canvas);
  input(host.canvas.querySelector('[data-test-id="paper-equation-tex"]'), "NEW");
  title(host.canvas, "Other");
  assert.equal(host.save(), true);
  assert.deepEqual(host.sent[0].map((op) => op.id).sort(), ["k", "s"]);
  host.accept();
  assert.equal(host.canvas.hasPendingChanges(), false);
});
for (const type of ["steps", "tabs"]) test(`the title of a row without ids written and written back: the rest is saved / ${type}`, async () => {
  const key = type === "steps" ? "title" : "label";
  const host = await page({ id: "s", type, [type]: [{ [key]: "Title", blocks: [{ type: "paragraph", content: [{ type: "text", value: "one" }] }] }] });
  const row = (value) => input(host.canvas.querySelector('[data-test-id="paper-step-title"], [data-test-id="paper-tab-title"]'), value);
  row("Other"); row("Title");
  elsewhere(host.canvas, "LATER");
  assert.equal(host.save(), true);
  assert.equal(host.errors, 0);
});
test("the layout of a section and words sent, the layout undone, the save refused: it is saved", async () => {
  const host = await page(HOLDERS.section([paragraph("k", "one"), paragraph("q", "two")]));
  write(host.canvas, "NEW");
  host.canvas.querySelector('[data-test-id="paper-section-mode"]').click();
  assert.equal(host.save(), true);
  host.canvas.undo();
  host.refuse();
  elsewhere(host.canvas, "LATER");
  assert.equal(host.save(), true);
  assert.deepEqual(host.sent.at(-1).map((op) => op.id).sort(), ["k", "p"]);
});
test("a block deleted in a grid, another's change, the block back by undo: the rest is saved, and it keeps its place", async () => {
  const host = await page({ ...HOLDERS.section([{ ...paragraph("k", "one"), span: 1 }, { ...paragraph("q", "two"), span: 2 }]), layout: { mode: "grid", tracks: 2 } });
  host.canvas.liveRemote = true;
  change(host.canvas, (tr) => tr.delete(at(host.canvas, "q"), end(host.canvas, "q")));
  host.stored[0] = paragraph("p", "Theirs");
  host.canvas.applyServerBlocks(structuredClone(host.stored));
  host.canvas.undo();
  assert.notEqual(at(host.canvas, "q"), undefined, "it is back");
  write(host.canvas, "NEW");
  title(host.canvas, "Other");
  host.save();
  if (host.out) host.accept();
  assert.equal(host.errors, 0);
  assert.equal(host.canvas.hasPendingChanges(), false);
  assert.match(JSON.stringify(host.stored), /Other.*NEW/);
  assert.equal(host.stored[1].blocks[1].span, 2);
});
test("the title and the first button of a card written and saved, both undone: it is saved", async () => {
  const host = await page(HOLDERS.section([{ id: "k", type: "card", slots: { title: [{ type: "heading", text: "Card" }], body: [paragraph("b", "one")] } }, paragraph("q", "two")]));
  title(host.canvas, "Other");
  const button = host.canvas._editor.view.nodeDOM(at(host.canvas, "k")).querySelector("input, textarea");
  input(button, "Button");
  button.dispatchEvent(new window.Event("change", { bubbles: true }));
  assert.equal(host.save(), true);
  assert.match(JSON.stringify(host.sent[0]), /Other.*Button/);
  host.accept();
  while (host.canvas.undo());
  assert.match(JSON.stringify(host.canvas.recoverySnapshot().blocks), /"title":"Title"/);
  assert.equal(host.save(), true);
  host.accept();
  assert.equal(host.errors, 0);
  assert.equal(host.canvas.hasPendingChanges(), false);
  assert.doesNotMatch(JSON.stringify(host.stored), /Other|Button/);
});
await tick();
await run(cases);
