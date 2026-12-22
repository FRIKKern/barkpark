// What is pasted follows the field at every depth, keeps its words, and only a real table is read as one.
// Run: node src/canvas/__paste_every_depth_mounted.test.mjs
import assert from "node:assert/strict";
import { leaves, mount, paragraph, paste, press, run, select, tick, type } from "./__mounted_canvas.mjs";

const cases = [];
const test = (name, check) => cases.push([name, check]);
const field = (over) => ({ "data-vocabulary": JSON.stringify({ styles: ["normal"], lists: [], marks: ["em"], annotations: [{ name: "link" }], of: [], ...over }) });
const live = (canvas) => canvas.recoverySnapshot().blocks;
const text = (blocks) => leaves(blocks).map((leaf) => leaf.text).join("").replace(/\s+/g, "");
async function pasted(attributes, html, plain, { blocks, at = 1 } = {}) {
  const canvas = await mount(attributes, blocks);
  select(canvas, ...[at].flat());
  paste(canvas, html, plain);
  await tick(20);
  return canvas;
}
// Every list of the canvas, outermost first: "bullet", "number" or "task".
function kinds(canvas) {
  const found = [];
  canvas._editor.state.doc.descendants((node) => {
    const kind = { bulletList: "bullet", orderedList: "number", taskList: "task" }[node.type.name];
    if (kind) found.push(kind);
  });
  return found;
}

// ── lists in lists ───────────────────────────────────────────────────────────
const MIXED = "<ol><li>Coat<ul><li>Wool<ol><li>Red dye</li></ol></li></ul></li><li>Boots</li></ol>";
for (const kind of ["bullet", "number"]) {
  test(`a field with ${kind} lists alone: a pasted list is one at every level`, async () => {
    const canvas = await pasted(field({ lists: [kind] }), MIXED, "Coat\nWool\nRed dye\nBoots");
    assert.deepEqual(kinds(canvas), [kind, kind, kind]);
    assert.equal(text(live(canvas)), "CoatWoolReddyeBoots");
    assert.equal(canvas.undo(), true);
    assert.equal(text(live(canvas)), "", "one undo takes it back");
  });
}
test("a field with both kinds, and a paper, keep each level as it was", async () => {
  for (const attributes of [field({ lists: ["bullet", "number"] }), {}]) {
    const canvas = await pasted(attributes, MIXED, "");
    assert.deepEqual(kinds(canvas), ["number", "bullet", "number"]);
    canvas.remove();
  }
});

const NESTED = (ordered) => [{ id: "l-1", type: "list", ordered: false, items: [
  { content: [{ type: "text", value: "Coat" }], children: [{ type: "list", ordered, items: [[{ type: "text", value: "Wool" }]] }] },
] }];
test("a numbered list cannot be made inside a bulleted one where numbers are not held", async () => {
  const canvas = await mount(field({ lists: ["bullet"] }), NESTED(false));
  let wool = 0;
  canvas._editor.state.doc.descendants((node, pos) => { if (node.text === "Wool") wool = pos; });
  select(canvas, wool);
  canvas._editor.commands.toggleOrderedList();
  assert.deepEqual(kinds(canvas), ["bullet", "bullet"]);
  type(canvas, "x");
  assert.equal(text(live(canvas)), "CoatxWool", "and typing goes on");
});
test("a document that came with such a list can be edited, and is still held to the field elsewhere", async () => {
  const canvas = await mount(field({ lists: ["bullet"] }), [...NESTED(true), paragraph("p-1", "Boots")]);
  assert.deepEqual(kinds(canvas), ["bullet", "number"]);
  const end = canvas._editor.state.doc.content.size - 1;
  select(canvas, end);
  type(canvas, "!");
  assert.equal(text(live(canvas)), "CoatWoolBoots!");
  press(canvas, "1", { code: "Digit1", keyCode: 49, ctrlKey: true, altKey: true });
  assert.equal(live(canvas).at(-1).type, "paragraph", "no heading");
});

// ── checklists ───────────────────────────────────────────────────────────────
// A checklist is stored, and counted by the server, as a bulleted list.
const TASKS = ["- [x] Coat\n- [ ] Boots", '<ul data-type="taskList"><li data-type="taskItem" data-checked="true"><p>Coat</p></li><li data-type="taskItem"><p>Boots</p></li></ul>'];
test("a pasted checklist is a numbered list where only numbers are held", async () => {
  for (const [plain, html] of [[TASKS[0], ""], ["Coat\nBoots", TASKS[1]]]) {
    const canvas = await pasted(field({ lists: ["number"] }), html, plain);
    assert.deepEqual(kinds(canvas), ["number"]);
    assert.equal(text(live(canvas)), "CoatBoots");
    const [list] = live(canvas);
    assert.deepEqual([list.ordered, list.task ?? false, JSON.stringify(list).includes("checked")], [true, false, false]);
    canvas.remove();
  }
});
test("a checklist cannot be made there, and still can where bullets are held", async () => {
  for (const [held, want] of [["number", []], ["bullet", ["task"]]]) {
    const canvas = await mount(field({ lists: [held] }), [paragraph("p-1", "Coat")]);
    select(canvas, 2);
    canvas._editor.commands.toggleTaskList();
    assert.deepEqual(kinds(canvas), want, held);
    canvas.remove();
    const other = await pasted(field({ lists: ["bullet"] }), "", TASKS[0]);
    assert.deepEqual(kinds(other), ["task"]);
    other.remove();
  }
});

// ── a table in name only ─────────────────────────────────────────────────────
for (const [name, html] of [
  ["a comment", "<!-- <table> --><p>new</p>"],
  ["an attribute", '<p title="<table>">new</p>'],
  ["a script", "<script>var a = '<table>';</script><p>new</p>"],
]) {
  test(`the word table in ${name}: the text goes into the line`, async () => {
    const canvas = await pasted(field(), html, "new", { blocks: [paragraph("p-1", "A lamp")], at: 3 });
    assert.deepEqual(live(canvas).map((block) => text([block])), ["Anewlamp"]);
  });
}
test("a real table beside such a comment is still read cell by cell", async () => {
  const canvas = await pasted(field(), "<!-- <table> --><table><tr><td>North</td><td>South</td></tr></table>", "North\tSouth");
  assert.deepEqual(live(canvas).map((block) => text([block])), ["North", "South"]);
});

// ── a table over a selection ─────────────────────────────────────────────────
test("a table pasted over a selection that starts in a list goes in, wherever the selection ends", async () => {
  const blocks = [...NESTED(false), paragraph("p-1", "Last")];
  const attributes = field({ lists: ["bullet"] });
  const spots = [];
  const first = await mount(attributes, blocks);
  first._editor.state.doc.descendants((node, pos) => { if (node.isText) spots.push(pos, pos + 2, pos + node.nodeSize); });
  first.remove();
  assert.equal(spots.length, 9);
  for (const from of spots.slice(0, 6)) for (const to of spots) {
    if (to <= from) continue;
    const canvas = await pasted(attributes, "<table><tr><td>North</td><td>South</td></tr></table>", "", { blocks, at: [from, to] });
    assert.match(text(live(canvas)), /North.*South/, `${from} to ${to}`);
    canvas.remove();
  }
});

// ── a mark the field lacks around one it holds ───────────────────────────────
const inline = (canvas) => live(canvas).flatMap((block) => block.content);
const link = (value) => ({ type: "link", href: "https://example.com", children: [{ type: "text", value }] });
for (const [plain, want] of [
  ["**[lamp](https://example.com)**", [{ type: "text", value: "**" }, link("lamp"), { type: "text", value: "**" }]],
  ["a **big [lamp](https://example.com) here** b", [{ type: "text", value: "a **big " }, link("lamp"), { type: "text", value: " here** b" }]],
  ["~~**[lamp](https://example.com)**~~", [{ type: "text", value: "~~**" }, link("lamp"), { type: "text", value: "**~~" }]],
  ["**bold** and [lamp](https://example.com)", [{ type: "text", value: "**bold** and " }, link("lamp")]],
]) {
  test(`Markdown "${plain}" keeps its characters and its link`, async () => {
    assert.deepEqual(inline(await pasted(field(), "", plain)), want);
  });
}
test("where links are not held, italic inside one is still italic", async () => {
  const canvas = await pasted(field({ annotations: [] }), "", "[a *lamp*](https://example.com)");
  assert.deepEqual(inline(canvas), [{ type: "text", value: "[a " }, { type: "em", children: [{ type: "text", value: "lamp" }] }, { type: "text", value: "](https://example.com)" }]);
});

await run(cases);
