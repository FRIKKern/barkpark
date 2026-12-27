// __picker_right_picture_mounted.test.mjs — a chosen picture lands in the picture block just inserted, or nowhere.
//
// Where the page refused an Image insert, the insert still answered true, the picker opened, and the chosen picture went
// into the nearest picture block without a file, over the alt text written there. Now a refused insert answers false, no
// picker opens, and a picture from the toolbar or the palette says why it did not come in.
// Run: node src/canvas/__picker_right_picture_mounted.test.mjs
import assert from "node:assert/strict";
import { Plugin } from "@tiptap/pm/state";
import { mount, paragraph, run, select, tick, type, words } from "./__mounted_canvas.mjs";

const LOCKED = "The picture was not added. A block below is part of the document template and cannot move.";
const NOT_HERE = "The picture was not added. It cannot be placed here.";
const FIXED = { ...paragraph("f", "Fixed"), locked: true };
const EMPTY = { id: "far", type: "image", src: "", alt: "A gull at sea" };
const NEXT = [paragraph("p", "Here"), FIXED, paragraph("q", "Below"), EMPTY];
const KITE = { src: "/media/kite.png", alt: "A kite" };

const cases = [];
const test = (name, check) => cases.push([name, check]);
const doc = (canvas) => canvas._editor.state.doc;
const end = (canvas, text) => { let at = null; doc(canvas).descendants((node, pos) => { if (node.isTextblock && node.textContent === text) at = pos + 1 + node.content.size; }); assert.notEqual(at, null, text); return at; };
const pictures = (canvas) => { const out = []; doc(canvas).descendants((node) => { if (node.type.name === "bpImage") out.push([node.attrs.src || "", node.attrs.alt || ""]); }); return out; };
const notices = (canvas) => [...canvas.querySelectorAll("[data-bp-paste-notice]")].map((notice) => notice.textContent);

const command = (canvas, id) => { canvas._openPalette(); return canvas._palette._baseItems.find((each) => each.id === id); };
// The answer of the insert, as each way gives it.
const WAYS = {
  toolbar: (canvas, kind) => canvas.insertBlock(kind),
  palette: (canvas, kind) => {
    const picked = command(canvas, `insert-${kind}`);
    let answer = null;
    canvas._choosePaletteCommand({ ...picked, run: (editor) => { answer = picked.run(editor); } });
    return answer;
  },
};
async function page(blocks, attributes = {}) {
  const canvas = await mount(attributes, blocks);
  canvas.asked = [];
  canvas.mediaPicker = () => new Promise((choose) => canvas.asked.push(choose));
  return canvas;
}
async function choose(canvas) { canvas.asked.at(-1)(KITE); await tick(20); }

for (const [way, insert] of Object.entries(WAYS)) {
  test(`${way}, above a locked block: false, no picker, one sentence, and the page as it was`, async () => {
    for (const [blocks, attributes] of [[NEXT], [[EMPTY, paragraph("p", "Here")], { "data-locked-tail": "true" }]]) {
      const canvas = await page(blocks, attributes);
      select(canvas, end(canvas, "Here"));
      const before = doc(canvas).toJSON();
      assert.equal(insert(canvas, "image"), false);
      await tick(60);
      assert.equal(canvas.asked.length, 0, "no picker");
      assert.deepEqual(notices(canvas), [LOCKED], "said once, and it stays");
      assert.deepEqual(doc(canvas).toJSON(), before);
      canvas.remove();
    }
  });
  test(`${way}, refused: the selection, the focus and what can be undone and redone stay`, async () => {
    const canvas = await page(NEXT);
    canvas._editor.view.focus();
    select(canvas, end(canvas, "Here"));
    const first = doc(canvas).toJSON();
    type(canvas, "x");
    const typed = doc(canvas).toJSON();
    canvas.undo();
    const at = end(canvas, "Here");
    select(canvas, at - 2, at);
    assert.equal(insert(canvas, "image"), false);
    await tick(60);
    assert.deepEqual([canvas._editor.state.selection.from, canvas._editor.state.selection.to], [at - 2, at]);
    assert.ok(canvas._editor.view.dom.contains(document.activeElement), "the focus is in the page");
    canvas.redo();
    assert.deepEqual(doc(canvas).toJSON(), typed);
    select(canvas, end(canvas, "Herex"));
    assert.equal(insert(canvas, "image"), false);
    canvas.undo();
    assert.deepEqual(doc(canvas).toJSON(), first, "one undo takes the letter");
  });
  test(`${way}, where something other than a lock refuses it: it cannot be placed here`, async () => {
    const canvas = await page([paragraph("p", "Here")]);
    canvas._editor.registerPlugin(new Plugin({ filterTransaction: (tr) => !tr.docChanged }));
    select(canvas, end(canvas, "Here"));
    assert.equal(insert(canvas, "image"), false);
    assert.deepEqual([canvas.asked.length, notices(canvas)], [0, [NOT_HERE]]);
  });
  test(`${way}, another block above a locked one: false, and one sentence`, async () => {
    for (const kind of ["heading", "callout", "code", "divider", "table"]) {
      const canvas = await page(NEXT);
      select(canvas, end(canvas, "Here"));
      const before = doc(canvas).toJSON();
      assert.equal(insert(canvas, kind), false, kind);
      assert.deepEqual([doc(canvas).toJSON(), notices(canvas)], [before, [LOCKED.replace("picture", "block")]], kind);
      canvas.remove();
    }
  });
  test(`${way}, taken: the picture lands in the new block, not in an older empty one, and one undo takes both`, async () => {
    for (const blocks of [[EMPTY, paragraph("p", "Here"), paragraph("q", "Below")], [paragraph("p", "Here"), EMPTY]]) {
      const canvas = await page(blocks);
      select(canvas, end(canvas, "Here"));
      const before = pictures(canvas);
      assert.equal(insert(canvas, "image"), true);
      assert.equal(canvas.asked.length, 1);
      await choose(canvas);
      assert.deepEqual(pictures(canvas).filter(([src]) => src), [[KITE.src, KITE.alt]]);
      assert.deepEqual(pictures(canvas).filter(([src]) => !src), before);
      assert.deepEqual(notices(canvas), []);
      canvas.undo();
      assert.deepEqual(pictures(canvas), before);
      canvas.remove();
    }
  });
  test(`${way}, the new block gone before the person chose: nothing changes`, async () => {
    const canvas = await page([EMPTY, paragraph("p", "Here")]);
    select(canvas, end(canvas, "Here"));
    assert.equal(insert(canvas, "image"), true);
    canvas.undo();
    const before = doc(canvas).toJSON();
    await choose(canvas);
    assert.deepEqual(doc(canvas).toJSON(), before);
  });
}
test("a slash pick refused in a list: no picker, and the empty picture block keeps its alt text", async () => {
  const canvas = await page([{ id: "l", type: "list", items: ["One", "/image"].map(words) }, FIXED, EMPTY]);
  select(canvas, end(canvas, "/image"));
  const before = doc(canvas).toJSON();
  canvas._chooseSlash({ type: "image" });
  await tick(20);
  assert.equal(canvas.asked.length, 0);
  assert.deepEqual(doc(canvas).toJSON(), before);
});
test("a slash pick that is taken opens the picker for its own block", async () => {
  const canvas = await page([EMPTY, paragraph("p", "/image"), paragraph("q", "Below")]);
  select(canvas, end(canvas, "/image"));
  canvas._chooseSlash({ type: "image" });
  assert.equal(canvas.asked.length, 1);
  await choose(canvas);
  assert.deepEqual(pictures(canvas), [["", "A gull at sea"], [KITE.src, KITE.alt]]);
});

await run(cases);
