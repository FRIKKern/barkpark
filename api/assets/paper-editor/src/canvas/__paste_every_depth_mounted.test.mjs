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
test("undo and redo go back to a list the field does not hold, when the document came with it", async () => {
  const task = { id: "l-1", type: "list", ordered: false, task: true, items: [{ content: [{ type: "text", value: "Milk" }], checked: true }] };
  for (const [held, blocks] of [["bullet", [...NESTED(true), paragraph("p-1", "Boots")]], ["number", [task, paragraph("p-1", "Boots")]]]) {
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
// The stored form has no place for the rest of such an item, so with one in the paste no list is converted
// at depth: each of these pastes as it did before that, or is refused as it was.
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
for (const [kind, simple] of [["bullet", "<ul><li>Red<ol><li>Dye</li></ol></li></ul>"], ["number", "<ol><li>Red<ul><li>Dye</li></ul></li></ol>"]]) {
  const tag = kind === "bullet" ? "ul" : "ol";
  for (const [name, item, of = []] of [
    ["two paragraphs", PARAS], ["a table", `<li>Outer${CELLS}</li>`], ["a table, in a field with tables", `<li>Outer${CELLS}</li>`, ["table"]],
    ["an image, in a field with images", `<li>Outer${IMAGE}</li>`, ["image"]], ["a quote", "<li>Outer<blockquote>Said</blockquote></li>"],
    ["two paragraphs in an inner list", `<li>Outer<ol>${PARAS}</ol></li>`],
  ]) for (const first of [true, false]) test(`a list that could be converted ${first ? "before" : "after"} one with ${name}, ${kind}: all of it is refused in words`, async () => {
    const other = `<${tag}>${item}</${tag}>`;
    const canvas = await pasted(field({ lists: [kind], of }), first ? simple + other : other + simple, "x");
    assert.equal(text(live(canvas)), "", "nothing went in");
    assert.match(canvas.querySelector("[data-bp-text-boundary]")?.textContent ?? "", /This edit was not applied/);
  });
}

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
test("and stays a checklist where bullets are held", async () => {
  assert.deepEqual(kinds(await pasted(field({ lists: ["bullet"] }), "", TASKS[0])), ["task"]);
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

test("a held table pasted with something that had to be fitted leaves the text around it alone", async () => {
  for (const other of [`<ul><li>Red<ol><li>Dye</li></ol></li></ul>`, "<h2>Head</h2>"]) for (const html of [other + CELLS, CELLS + other]) for (const [at, before, after] of [[1, "", "Alamp"], [3, "A", "lamp"], [7, "Alamp", ""]]) {
    const canvas = await pasted(field({ lists: ["bullet"], of: ["table"] }), html, "x", { blocks: [paragraph("p-1", "A lamp")], at });
    const blocks = live(canvas);
    assert.equal(text(blocks.filter((block) => block.type === "table")), "NorthSouth", `the table alone, at ${at}`);
    const words = text(blocks.filter((block) => block.type !== "table"));
    assert.equal(words, before + (other.startsWith("<ul") ? "RedDye" : "Head") + after, `the words, in order, at ${at}`);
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
