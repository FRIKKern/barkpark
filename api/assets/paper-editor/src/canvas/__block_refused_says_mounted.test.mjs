// __block_refused_says_mounted.test.mjs — a block the page refuses says so, once, whichever way it was inserted.
//
// Above a block of the document template every insert is refused, for it would move that block. Only a picture from the
// toolbar or the palette said why. Now every block does, from the toolbar, the palette and "/", in one notice; where the
// Figure's own rule refuses it, that rule's notice is the one.
// Run: node src/canvas/__block_refused_says_mounted.test.mjs
import assert from "node:assert/strict";
import { Plugin } from "@tiptap/pm/state";
import { mount, paragraph, press, run, select, tick, type, words } from "./__mounted_canvas.mjs";

const LOCKED = "The block was not added. A block below is part of the document template and cannot move.";
const NOT_HERE = "The block was not added. It cannot be placed here.";
const SEVERAL = "The blocks were not added. A block below is part of the document template and cannot move.";
const SEVERAL_NOT_HERE = "The blocks were not added. They cannot be placed here.";
const PICTURE_LOCKED = "The picture was not added. A block below is part of the document template and cannot move.";
const FIGURE = "A Figure keeps one content block. Enter cannot split or remove it.";
const FIXED = { ...paragraph("f", "Fixed"), locked: true };
const KINDS = ["heading", "callout", "code", "divider", "table"];

const cases = [];
const test = (name, check) => cases.push([name, check]);
const list = (text) => ({ id: "l", type: "list", items: ["One", text].map(words) });
const doc = (canvas) => canvas._editor.state.doc;
const end = (canvas, text) => { let at = null; doc(canvas).descendants((node, pos) => { if (node.isTextblock && node.textContent === text) at = pos + 1 + node.content.size; }); assert.notEqual(at, null, text); return at; };
const notices = (canvas) => [...canvas.querySelectorAll("[data-bp-paste-notice], [data-bp-text-boundary], [data-bp-figure-constraint]")].map((notice) => notice.textContent);

// Of these, only the masthead is several blocks.
const several = (kind) => (kind.preset ?? kind) === "masthead" || kind === "preset-masthead";
const pick = (canvas, id) => { canvas._openPalette(); canvas._choosePaletteCommand(canvas._palette._baseItems.find((each) => each.id === id)); };
// Each way in, the text its caret stands in, and more it can put in than one block.
const WAYS = {
  toolbar: { text: "Here", insert: (canvas, kind) => canvas.insertBlock(kind), more: [] },
  palette: { text: "Here", insert: (canvas, kind) => pick(canvas, /-/.test(kind) ? kind : `insert-${kind}`), more: ["compound-cards-grid", "preset-masthead"] },
  slash: { text: "/x", insert: (canvas, kind) => canvas._chooseSlash(typeof kind === "string" ? { type: kind } : kind), more: [{ type: "cards-grid", compound: "cards-grid" }, { type: "masthead", preset: "masthead" }] },
};

for (const [way, { text, insert, more }] of Object.entries(WAYS)) {
  test(`${way}, a template block below: one sentence, and the page as it was`, async () => {
    for (const [blocks, attributes] of [[[list(text), FIXED]], [[list(text)], { "data-locked-tail": "true" }]]) for (const kind of [...KINDS, ...more]) {
      const canvas = await mount(attributes, blocks);
      select(canvas, end(canvas, text));
      const before = doc(canvas).toJSON();
      insert(canvas, kind);
      await tick(60);
      assert.deepEqual([doc(canvas).toJSON(), notices(canvas)], [before, [several(kind) ? SEVERAL : LOCKED]], JSON.stringify(kind));
      canvas.remove();
    }
  });
  test(`${way}, another rule refuses it: it cannot be placed here`, async () => {
    const canvas = await mount({}, [paragraph("p", text)]);
    canvas._editor.registerPlugin(new Plugin({ filterTransaction: (tr) => !tr.docChanged }));
    select(canvas, end(canvas, text));
    for (const kind of ["callout", ...more]) {
      insert(canvas, kind);
      assert.deepEqual(notices(canvas), [several(kind) ? SEVERAL_NOT_HERE : NOT_HERE], JSON.stringify(kind));
    }
  });
  test(`${way}, refused: the selection, the focus and what can be undone and redone stay`, async () => {
    const canvas = await mount({}, [list(text), FIXED]);
    canvas._editor.view.focus();
    select(canvas, end(canvas, text));
    type(canvas, "y");
    const typed = doc(canvas).toJSON();
    canvas.undo();
    const at = end(canvas, text), first = doc(canvas).toJSON();
    select(canvas, at);
    insert(canvas, "callout");
    await tick(60);
    assert.deepEqual([canvas._editor.state.selection.from, canvas._editor.state.selection.to], [at, at]);
    assert.ok(canvas._editor.view.dom.contains(document.activeElement), "the focus is in the page");
    canvas.redo();
    assert.deepEqual(doc(canvas).toJSON(), typed);
    canvas.undo();
    assert.deepEqual(doc(canvas).toJSON(), first);
  });
  test(`${way}, in a Figure: the Figure's own notice, and no other`, async () => {
    document.body.setAttribute("data-paper-container-kind", "figure");
    try {
      for (const kind of ["callout", "image"]) {
        const canvas = await mount({}, [paragraph("p", text)]);
        select(canvas, end(canvas, text));
        insert(canvas, kind);
        await tick(60);
        assert.deepEqual(notices(canvas), [FIGURE], kind);
        canvas.remove();
      }
    } finally { document.body.removeAttribute("data-paper-container-kind"); }
  });
  test(`${way}, taken: nothing is said`, async () => {
    for (const kind of [...KINDS, ...more]) {
      const canvas = await mount({}, [paragraph("p", text), paragraph("q", "Below")]);
      select(canvas, end(canvas, text));
      const before = doc(canvas);
      insert(canvas, kind);
      await tick(60);
      assert.ok(!doc(canvas).eq(before), JSON.stringify(kind));
      assert.deepEqual(notices(canvas), [], JSON.stringify(kind));
      canvas.remove();
    }
  });
}
test("a picture picked from \"/\" says it too, no picker opens, and what was typed stays", async () => {
  const canvas = await mount({}, [list("/image"), FIXED]);
  let asked = 0;
  canvas.mediaPicker = async () => { asked += 1; return null; };
  select(canvas, end(canvas, "/image"));
  const before = doc(canvas).toJSON();
  canvas._chooseSlash({ type: "image" });
  await tick(60);
  assert.deepEqual([asked, doc(canvas).toJSON(), notices(canvas)], [0, before, [PICTURE_LOCKED]]);
});
test("a \"/\" in the template's own title: no block below is blamed", async () => {
  const canvas = await mount({}, [{ id: "h", type: "heading", level: 1, locked: true, content: words("/x") }, paragraph("q", "Below")]);
  select(canvas, end(canvas, "/x"));
  canvas._chooseSlash({ type: "callout" });
  assert.deepEqual(notices(canvas), [NOT_HERE]);
});
test("the code chord says it too", async () => {
  const canvas = await mount({}, [list("Here"), FIXED]);
  select(canvas, end(canvas, "Here"));
  press(canvas, "c", { code: "KeyC", ctrlKey: true, altKey: true });
  assert.deepEqual(notices(canvas), [LOCKED]);
});
test("refused twice, and after an older notice: still one", async () => {
  const canvas = await mount({}, [paragraph("p", "Here"), FIXED]);
  canvas._showFigureConstraint("Something older.");
  select(canvas, end(canvas, "Here"));
  for (const kind of ["callout", "table"]) {
    canvas.insertBlock(kind);
    assert.deepEqual(notices(canvas), [LOCKED]);
  }
});
test("refused after the notice of a list item's second paragraph: the older one gives way", async () => {
  for (const { text, insert } of Object.values(WAYS)) {
    const canvas = await mount({}, [list(text), FIXED]);
    const { state, view } = canvas._editor;
    view.dispatch(state.tr.insert(end(canvas, "One") + 1, state.schema.nodes.paragraph.create(null, state.schema.text("Two"))));
    assert.match(notices(canvas).join(), /^Multiple paragraphs per list item/);
    select(canvas, end(canvas, text));
    insert(canvas, "callout");
    await tick(60);
    assert.deepEqual(notices(canvas), [LOCKED]);
    canvas.remove();
  }
});

// "/" in a nested list: One > /x. The item is lifted out of both lists before the block takes its line.
const nested = (text) => ({ id: "l", type: "list", items: [{ id: "i1", text: "One", children: [{ id: "n", type: "list", items: [{ id: "i2", text }] }] }] });
const PICKS = [["callout", { type: "callout" }], ["image", { type: "image" }], ...WAYS.slash.more.map((item) => [item.type, item])];
const holds = (canvas, text) => { let found = false; doc(canvas).descendants((node) => { found ||= node.isTextblock && node.textContent === text; }); return found; };
const blocksOnTop = (node) => { let n = 0; node.forEach((child) => { if (!/List$|^paragraph$/.test(child.type.name)) n += 1; }); return n; };
// What refuses the block: a template block below, one after this part of the page, or a rule that lets the lift through.
const RULES = {
  "a template block below": [[FIXED], {}],
  "a template block after this part": [[], { "data-locked-tail": "true" }],
  "a rule against the block only": [[paragraph("q", "Below")], {}, new Plugin({ filterTransaction: (tr) => blocksOnTop(tr.doc) === 0 })],
};
for (const [rule, [below, attributes, plugin]] of Object.entries(RULES)) for (const [name, item] of PICKS) {
  test(`"/" for ${name} in a nested list, refused by ${rule}: the line stays where it was`, async () => {
    const canvas = await mount(attributes, [nested("/x"), ...below]);
    let asked = 0;
    canvas.mediaPicker = async () => { asked += 1; return null; };
    if (plugin) canvas._editor.registerPlugin(plugin);
    select(canvas, end(canvas, "/x"));
    const first = doc(canvas).toJSON();
    type(canvas, "y");
    const typed = doc(canvas).toJSON();
    canvas.undo();
    const at = end(canvas, "/x");
    select(canvas, at);
    canvas._chooseSlash(item);
    await tick(60);
    assert.deepEqual(doc(canvas).toJSON(), first);
    assert.deepEqual([canvas._editor.state.selection.from, canvas._editor.state.selection.to, asked, notices(canvas).length], [at, at, 0, 1]);
    canvas.redo();
    assert.deepEqual(doc(canvas).toJSON(), typed, "what was undone can still be redone");
    canvas.undo();
    assert.deepEqual(doc(canvas).toJSON(), first);
  });
}
test("\"/\" in a nested list, taken: the block stands below the list, and undo brings the line back", async () => {
  for (const [name, item] of PICKS) {
    const canvas = await mount({}, [nested("/x"), paragraph("q", "Below")]);
    canvas.mediaPicker = async () => null;
    select(canvas, end(canvas, "/x"));
    const before = doc(canvas).toJSON();
    canvas._chooseSlash(item);
    await tick(60);
    assert.ok(blocksOnTop(doc(canvas)) > 0, name);
    assert.ok(!holds(canvas, "/x"), name);
    assert.deepEqual(notices(canvas), [], name);
    for (let i = 0; i < 8 && JSON.stringify(doc(canvas).toJSON()) !== JSON.stringify(before); i += 1) canvas.undo();
    assert.deepEqual(doc(canvas).toJSON(), before, name);
    canvas.remove();
  }
});

await run(cases);
