// __turn_nested_list_mounted.test.mjs — "Checklist" on a list with lists in it keeps it one list, and the palette's
// headings turn each selected line of a list and no other.
//
// Tiptap's own commands took the items out of the list, at other depths, or left some as they were.
// Run: node src/canvas/__turn_nested_list_mounted.test.mjs
import assert from "node:assert/strict";
import { buildCommandRegistry } from "./command-palette.js";
import { mount, paragraph, press, run, select, tick, type, words } from "./__mounted_canvas.mjs";
import { applyOps } from "./patch-fold.js";

const cases = [];
const test = (name, check) => cases.push([name, check]);
const doc = (canvas) => canvas._editor.state.doc;
const caret = (canvas) => canvas._editor.state.selection;
const ids = (canvas) => doc(canvas).content.content.map((node) => node.attrs.bpId);
/** Each line: its words with marks and objects, its kind, and the kinds of the lists it stands in, with its tick. */
function lines(canvas) {
  const out = [];
  doc(canvas).descendants((node, pos) => {
    if (!node.isTextblock) return true;
    const $line = doc(canvas).resolve(pos + 1);
    const lists = [];
    for (let depth = 1; depth < $line.depth; depth += 1) if ($line.node(depth).type.name.endsWith("List")) lists.push($line.node(depth).type.name);
    const tick_ = $line.node(-1).type.name === "taskItem" ? $line.node(-1).attrs.checked : null;
    out.push({ text: node.textContent, said: node.content.toJSON(), kind: node.type.name + (node.attrs.level ?? ""), lists, tick: tick_ });
    return false;
  });
  return out;
}
/** The place `letter` letters into the first line that begins with `text`. */
function at(canvas, text, letter = 0) {
  let found = null;
  doc(canvas).descendants((node, pos) => { if (found == null && node.isTextblock && node.textContent.startsWith(text)) found = pos + 1 + letter; });
  assert.notEqual(found, null, `"${text}" is on the page`);
  return found;
}
/** A canvas whose saves are folded into `stored`. A list that says `task: false` is the same as one that says nothing. */
async function saved(blocks, attributes = {}) {
  const canvas = await mount(attributes, blocks);
  let stored = structuredClone(blocks);
  canvas.addEventListener("bp-canvas-ops", (event) => { stored = applyOps(stored, structuredClone(event.detail.ops)); });
  const save = async () => {
    canvas.flushPendingChanges();
    await tick(5);
    return JSON.parse(JSON.stringify(stored, (key, value) => (key === "task" && value === false ? undefined : value)));
  };
  canvas._editor.view.focus();
  return { canvas, save };
}
const key = (canvas) => press(canvas, "9", { code: "Digit9", keyCode: 57, ctrlKey: true, shiftKey: true });
async function menu(canvas) {
  canvas._handle._index = 1;
  canvas._handle._openMenu();
  document.querySelector('.bp-block-menu [data-action="turn:task"]').click();
  await tick(60);
}
const row = (canvas, id) => canvas._choosePaletteCommand(buildCommandRegistry(canvas._editor).find((command) => command.id === id));

const RICH = [{ type: "text", value: "Kid " }, { type: "strong", children: words("bold") }, { type: "link", href: "/table", children: words(" a table") }];
const inner = (items, more = {}) => ({ type: "list", ordered: false, ...more, items });
const NESTED = { id: "k", type: "list", ordered: false, items: [
  words("One"),
  { content: words("Beta"), children: [inner([RICH, { content: words("Other"), children: [inner([words("Deep")])] }])] },
  words("Last"),
] };
const NUMBERED = { ...NESTED, ordered: true, start: 4 };
const TICKED = { ...NESTED, items: [words("One"), { content: words("Beta"), children: [inner([{ content: RICH, checked: true }, { content: words("Other"), checked: false }], { task: true })] }, words("Last")] };
const between = (block) => [paragraph("a", "Above"), block, paragraph("z", "Below")];
/** `before`, with the lines that stand in `deep` lists and in no checklist as open items of one. */
const asTicks = (before, deep) => before.map((line) => (line.lists.length < deep ? line : {
  ...line, lists: line.lists.with(deep - 1, "taskList"), tick: line.lists.length === deep ? false : line.tick,
}));

// ── Checklist ────────────────────────────────────────────────────────────────
for (const [name, block] of [["a bulleted list", NESTED], ["a numbered list", NUMBERED], ["a list with a checklist in it", TICKED]]) for (const [way, turn] of [["the block menu", menu], ["Mod-Shift-9", key]]) {
  test(`${way} on ${name}: the same items at the same depth, the id, the ticks in it and the caret; one undo`, async () => {
    const { canvas, save } = await saved(between(block));
    select(canvas, at(canvas, "Beta", 2));
    const was = doc(canvas).toJSON();
    const before = lines(canvas);
    await turn(canvas);
    assert.deepEqual(lines(canvas), asTicks(before, 1));
    assert.deepEqual(ids(canvas), ["a", "k", "z"]);
    assert.equal(canvas._editor.view.hasFocus(), true);
    assert.deepEqual([caret(canvas).empty, caret(canvas).head], [true, at(canvas, "Beta", 2)]);
    const boxes = [...canvas.querySelectorAll('.ProseMirror input[type="checkbox"]')].map((box) => box.checked);
    assert.deepEqual(boxes, block === TICKED ? [false, false, true, false, false] : [false, false, false]);
    const stored = await save();
    assert.deepEqual([stored[1].id, stored[1].task], ["k", true]);
    const again = await mount({}, stored);
    assert.deepEqual(lines(again), lines(canvas), "opened again");
    again.remove();
    canvas.undo();
    assert.deepEqual(doc(canvas).toJSON(), was);
    assert.equal(canvas.can("undo"), false, "one undo");
    assert.equal(caret(canvas).head, at(canvas, "Beta", 2));
    assert.deepEqual(await save(), between(block));
    canvas.redo();
    type(canvas, "X");
    assert.ok(lines(canvas).some((line) => line.text === "BeXta" && line.tick === false));
  });
}
test("Mod-Shift-9 in a list in the list: that one, where it stands", async () => {
  const { canvas, save } = await saved(between(NESTED));
  select(canvas, at(canvas, "Other", 2));
  const before = lines(canvas);
  assert.equal(key(canvas).prevented, true);
  assert.deepEqual(lines(canvas), asTicks(before, 2));
  assert.deepEqual(ids(canvas), ["a", "k", "z"]);
  assert.equal(caret(canvas).head, at(canvas, "Other", 2));
  canvas.undo();
  assert.deepEqual(await save(), between(NESTED));
});
test("Mod-Shift-9 again: the line is text, as before", async () => {
  const canvas = await mount({}, between({ id: "k", type: "list", items: [words("One")] }));
  select(canvas, at(canvas, "One", 1));
  key(canvas);
  assert.equal(doc(canvas).child(1).type.name, "taskList");
  key(canvas);
  assert.equal(doc(canvas).child(1).type.name, "paragraph");
});
test("a locked list, and a list in a column, which holds no checklist: nothing happens", async () => {
  const { id: _id, ...bare } = NESTED;
  for (const [block, turns] of [[{ ...NESTED, locked: true }, [menu, key]], [{ id: "c", type: "columns", columns: [[bare], [paragraph("b", "Bee")]] }, [key]]]) for (const turn of turns) {
    const canvas = await mount({}, between(block));
    select(canvas, at(canvas, "Beta", 2));
    const was = doc(canvas);
    await turn(canvas);
    assert.equal(doc(canvas).eq(was), true);
    assert.equal(canvas.can("undo"), false);
    canvas.remove();
    await tick();
  }
});

// ── the palette's headings ───────────────────────────────────────────────────
for (const [from, to] of [["Beta", "Beta"], ["One", "Beta"], ["Kid", "Last"], ["Last", "Kid"], ["One", "Last"], ["Above", "Other"]]) for (const block of [NESTED, TICKED]) {
  test(`Heading 2 from ${from} to ${to}${block === TICKED ? ", a checklist in it" : ""}: those lines and no other, and again: text`, async () => {
    const { canvas, save } = await saved(between(block));
    select(canvas, at(canvas, from, 1), at(canvas, to, 2));
    const before = lines(canvas);
    const places = [from, to].map((text) => before.findIndex((line) => line.text.startsWith(text))).sort((a, b) => a - b);
    const expected = (kind) => before.map((line, i) => (i >= places[0] && i <= places[1] ? [line.said, kind, null] : [line.said, line.kind, line.lists.at(-1) ?? null]));
    const now = () => lines(canvas).map((line) => [line.said, line.kind, line.lists.at(-1) ?? null]);
    row(canvas, "turn-h2");
    assert.deepEqual(now(), expected("heading2"));
    assert.deepEqual([caret(canvas).anchor, caret(canvas).head], [at(canvas, from, 1), at(canvas, to, 2)]);
    const again = await mount({}, await save());
    assert.deepEqual(lines(again), lines(canvas), "opened again");
    again.remove();
    canvas.undo();
    assert.deepEqual(lines(canvas), before);
    assert.equal(canvas.can("undo"), false, "one undo");
    assert.deepEqual(await save(), between(block));
    canvas.redo();
    row(canvas, "turn-h2");
    assert.deepEqual(now(), expected("paragraph"));
    await tick(60);
    assert.equal(canvas._editor.view.hasFocus(), true);
  });
}
test("an item that stores a picture under its words: no heading is made", async () => {
  const canvas = await mount({}, between({ ...NESTED, items: [words("One"), { content: words("Beta"), children: [{ type: "image", src: "/lamp.png", alt: "A lamp" }] }] }));
  select(canvas, at(canvas, "Beta", 2));
  const was = doc(canvas);
  row(canvas, "turn-h2");
  assert.equal(doc(canvas).eq(was), true);
});

await run(cases);
