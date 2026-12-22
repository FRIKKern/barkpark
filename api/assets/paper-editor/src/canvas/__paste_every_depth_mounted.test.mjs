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

test("undo and redo go back to what the document came with, also what the field does not hold", async () => {
  const task = { id: "l-1", type: "list", ordered: false, task: true, items: [{ content: [{ type: "text", value: "Milk" }], checked: true }] };
  for (const [held, blocks] of [["bullet", [...NESTED(true), paragraph("p-1", "Boots")]], ["number", [task, paragraph("p-1", "Boots")]], ["bullet", [{ id: "h-1", type: "heading", level: 2, text: "Coat" }, paragraph("p-1", "Boots")]]]) {
    const canvas = await mount(field({ lists: [held] }), blocks);
    const came = [text(live(canvas)), kinds(canvas)];
    canvas._editor.commands.selectAll();
    canvas._editor.commands.deleteSelection();
    assert.equal(text(live(canvas)), "");
    for (const step of ["first", "second"]) {
      canvas.undo();
      assert.deepEqual([text(live(canvas)), kinds(canvas)], came, `${step} undo`);
      canvas.redo();
      assert.equal(text(live(canvas)), "", `${step} redo`);
    }
    canvas.remove();
  }
});

// ── items with more than a line and lists ────────────────────────────────────
// The stored form has no place for the rest of such an item, so the lists in it are not converted: each
// of these pastes as it did before lists were fitted at every depth, or is refused as it was.
const CELLS = "<table><tr><td>North</td><td>South</td></tr></table>";
const IMAGE = '<figure data-bp-type="image"><img src="/x.png" alt="lamp"></figure>';
const PARAS = "<li><p>Coat</p><p>Wool</p></li>";
for (const [name, html, inBullets, inNumbers] of [
  ["a table in an inner item", `<ul><li>Outer<ol><li>Inner${CELLS}</li></ol></li></ul>`, "", "OuterInner"],
  ["two paragraphs in an inner item", `<ul><li>Outer<ol>${PARAS}</ol></li></ul>`, "", "OuterCoat"],
  ["an image in an inner item", `<ul><li>Outer<ol><li>Inner${IMAGE}</li></ol></li></ul>`, "", "OuterInner"],
  ["a quote in an inner item", "<ul><li>Outer<ol><li>Inner<blockquote>Said</blockquote></li></ol></li></ul>", "", "OuterInner"],
  ["two paragraphs before an inner list", "<ul><li><p>Coat</p><p>Wool</p><ol><li>Red</li></ol></li></ul>", "", "CoatRed"],
  ["a table in an item", `<ol><li>Outer${CELLS}</li><li>Boots</li></ol>`, "OuterBoots", ""],
  ["two paragraphs in an item", `<ol>${PARAS}<li>Boots</li></ol>`, "CoatBoots", "CoatWoolBoots"],
  ["an image in an item", `<ol><li>Outer${IMAGE}</li><li>Boots</li></ol>`, "OuterBoots", ""],
]) {
  test(`${name}: as before`, async () => {
    for (const [held, want] of [["bullet", inBullets], ["number", inNumbers]]) {
      const canvas = await pasted(field({ lists: [held] }), html, "x", { blocks: [paragraph("p-1", "A")], at: 2 });
      assert.equal(text(live(canvas)), `A${want}`, held);
      canvas.remove();
    }
  });
}
test("a table in an inner item is refused in words", async () => {
  const canvas = await pasted(field({ lists: ["bullet"] }), `<ul><li>Outer<ol><li>Inner${CELLS}</li></ol></li></ul>`, "x");
  assert.match(canvas.querySelector("[data-bp-text-boundary]")?.textContent ?? "", /This edit was not applied/);
});

test("an item that starts with a list, as a browser copies an inner one, keeps its words", async () => {
  for (const outer of ["ol", "ul"]) for (const inner of ["ol", "ul"]) for (const lists of [["bullet"], ["number"], []]) {
    const canvas = await pasted(field({ lists }), `<${outer}><li><${inner}><li>Coat</li><li>Boots</li></${inner}></li></${outer}>`, "x", { blocks: [paragraph("p-1", "A")], at: 2 });
    assert.equal(text(live(canvas)), "ACoatBoots", `${outer} ${inner} in ${lists}`);
    assert.ok(kinds(canvas).every((kind) => lists.includes(kind)), `${outer} ${inner} in ${lists}: ${kinds(canvas)}`);
    canvas.remove();
  }
});
test("an inner list that becomes bulleted has no first number", async () => {
  const canvas = await pasted(field({ lists: ["bullet"] }), '<ol start="5"><li>Coat<ol start="9"><li>Wool</li></ol></li></ol>', "x");
  assert.equal(JSON.stringify(live(canvas)).includes('"start"'), false);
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
