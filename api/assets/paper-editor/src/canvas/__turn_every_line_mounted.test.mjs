// __turn_every_line_mounted.test.mjs — "Turn into" and the host's toolbar turn every line, or none and say so.
//
// setBlockStyle looked at the first selected line only: "normal" said yes and did nothing in a list, and when headings
// came after a paragraph. The block menu had no "Turn into" for a checklist, and a heading left some items of a list with
// lists in it behind.
// Run: node src/canvas/__turn_every_line_mounted.test.mjs
import assert from "node:assert/strict";
import { mount, paragraph, press, run, select, tick, type, window, words } from "./__mounted_canvas.mjs";
import { applyOps } from "./patch-fold.js";

// jsdom has no layout. Here every block is 40 px high, one each 50 px.
const EACH = 50, HIGH = 40;
window.innerHeight = 1000;
window.HTMLElement.prototype.getBoundingClientRect = function () {
  const box = (top, height) => ({ x: 100, y: top, left: 100, right: 700, width: 600, top, bottom: top + height, height });
  const page = document.querySelector("bp-paper-canvas .ProseMirror");
  if (page && (this === page || this.contains(page))) return box(0, page.children.length * EACH);
  if (page && this.parentElement === page) return box([...page.children].indexOf(this) * EACH, HIGH);
  return { ...box(0, 0), left: 0, right: 0, width: 0 };
};

const cases = [];
const test = (name, check) => cases.push([name, check]);
const doc = (canvas) => canvas._editor.state.doc;
const caret = (canvas) => canvas._editor.state.selection;
const ids = (canvas) => doc(canvas).content.content.map((node) => node.attrs.bpId);
const kinds = (canvas) => doc(canvas).content.content.map((node) => node.type.name + (node.attrs.level ?? ""));
/** Every line's words with their marks and objects. */
const lines = (canvas) => { const out = []; doc(canvas).descendants((node) => { if (node.isTextblock) out.push(node.content.toJSON()); }); return out; };
/** The place `letter` letters into the first line that begins with `text`. */
function at(canvas, text, letter = 0) {
  let found = null;
  doc(canvas).descendants((node, pos) => { if (found == null && node.isTextblock && node.textContent.startsWith(text)) found = pos + 1 + letter; });
  assert.notEqual(found, null, `"${text}" is on the page`);
  return found;
}
/** A canvas whose saves are folded into `stored`. */
async function saved(blocks, attributes = {}) {
  const canvas = await mount(attributes, blocks);
  let stored = structuredClone(blocks);
  canvas.addEventListener("bp-canvas-ops", (event) => { stored = applyOps(stored, structuredClone(event.detail.ops)); });
  return { canvas, save: async () => { canvas.flushPendingChanges(); await tick(5); return stored; } };
}
const mouse = (on, name, clientY = 0) => on.dispatchEvent(new window.MouseEvent(name, { bubbles: true, cancelable: true, button: 0, clientY }));
const menu = () => document.querySelector(".bp-block-menu");
function open(canvas, row) {
  mouse(canvas, "mousemove", row * EACH + 20);
  const grip = canvas.querySelector(".bp-block-handle__grip");
  mouse(grip, "pointerdown", row * EACH + 20);
  mouse(grip, "pointerup", row * EACH + 20);
  assert.ok(menu(), "the menu is open");
}
const choose = (action) => menu().querySelector(`[data-action="${action}"]`).click();
const actions = () => [...menu().querySelectorAll("[data-action]")].map((row) => row.dataset.action);

const heading = (id, level, text) => ({ id, type: "heading", level, content: words(text) });
const LIST = { id: "k", type: "list", ordered: false, items: [
  { content: [{ type: "text", value: "One " }, { type: "strong", children: words("bold") }, { type: "link", href: "/table", children: words(" a table") }],
    children: [{ type: "list", ordered: true, items: [words("Kid"), { content: words("Beta"), children: [{ type: "list", ordered: false, items: [words("Deep")] }] }] }] },
  words("Last"),
] };
const TASKS = { id: "k", type: "list", ordered: false, task: true, items: [
  { content: words("One"), checked: true },
  { content: words("Beta"), checked: false, children: [{ type: "list", task: true, items: [{ content: words("Kid"), checked: true }] }] },
  { content: words("Last"), checked: true },
] };
const between = (block) => [paragraph("a", "Above"), block, paragraph("z", "Below")];

// ── the host's toolbar ───────────────────────────────────────────────────────
const PAGE = [paragraph("a", "Above"), heading("h", 2, "Head"), LIST, heading("i", 3, "Second"), { id: "q", type: "blockquote", content: words("Quote") }, paragraph("z", "Below")];
const PICKS = [["Above", "Below", 10], ["Below", "Above", 10], ["Kid", "Deep", 3], ["Deep", "Kid", 3], ["Beta", "Beta", 1], ["Head", "Second", 7]];
for (const [style, kind] of [["normal", "paragraph"], ["h2", "heading2"], ["h5", "heading5"]]) for (const [from, to, count] of PICKS) test(`${style} from ${from} to ${to}: each line that is selected, in one undo`, async () => {
  const { canvas, save } = await saved(PAGE);
  canvas._editor.view.focus();
  select(canvas, at(canvas, from, 1), at(canvas, to, 2));
  const was = doc(canvas).toJSON();
  const before = lines(canvas);
  assert.equal(canvas.can("setBlockStyle", { style }), true);
  assert.equal(canvas.setBlockStyle(style), true);
  const picked = [];
  doc(canvas).nodesBetween(caret(canvas).from, caret(canvas).to, (node, _pos, parent) => {
    if (node.isTextblock) picked.push(parent === doc(canvas) ? node.type.name + (node.attrs.level ?? "") : "in a list");
    return !node.isTextblock;
  });
  assert.deepEqual(picked, Array(count).fill(kind));
  assert.deepEqual(lines(canvas), before);
  assert.deepEqual([caret(canvas).anchor, caret(canvas).head], [at(canvas, from, 1), at(canvas, to, 2)], "what was selected");
  await save();
  canvas.undo();
  assert.deepEqual(lines(canvas), before);
  assert.equal(canvas.can("undo"), false, "one undo");
  if (count === 10) assert.deepEqual(doc(canvas).toJSON(), was);
  assert.deepEqual(await save(), PAGE);
  await tick(60);
  assert.equal(canvas._editor.view.hasFocus(), true);
});
test("everything selected: every line, and the blocks keep their ids", async () => {
  for (const [style, kind] of [["normal", "paragraph"], ["h2", "heading2"]]) {
    const { canvas, save } = await saved(PAGE);
    canvas._editor.view.focus();
    canvas._editor.commands.selectAll();
    assert.equal(canvas.setBlockStyle(style), true);
    assert.deepEqual(kinds(canvas), Array(10).fill(kind));
    assert.deepEqual(ids(canvas), ["a", "h", "k", null, null, null, null, "i", "q", "z"]);
    assert.deepEqual((await save()).map(({ id }) => id), ids(canvas));
    canvas.remove();
    await tick();
  }
});
test("Quote takes every selected block; with a list among them it says no and turns none", async () => {
  const canvas = await mount({}, [paragraph("a", "Above"), heading("h", 2, "Head"), paragraph("b", "Bread"), LIST]);
  select(canvas, at(canvas, "Above", 1), at(canvas, "Bread", 1));
  assert.equal(canvas.setBlockStyle("blockquote"), true);
  assert.deepEqual(kinds(canvas), ["blockquote", "blockquote", "blockquote", "bulletList"]);
  assert.deepEqual(ids(canvas), ["a", "h", "b", "k"]);
  canvas.undo();
  select(canvas, at(canvas, "Above", 1), at(canvas, "Kid", 1));
  const was = doc(canvas);
  assert.equal(canvas.can("setBlockStyle", { style: "blockquote" }), false);
  assert.equal(canvas.setBlockStyle("blockquote"), false);
  assert.equal(doc(canvas).eq(was), true);
});
test("one line that can't be turned, or a field or a lock that says no: nothing is turned, and the answer is no", async () => {
  const vocabulary = (declared) => ({ "data-vocabulary": JSON.stringify({ lists: ["bullet", "number"], marks: ["strong"], annotations: ["link"], ...declared }) });
  for (const [blocks, style, attributes] of [
    [[heading("h", 2, "Above"), { id: "c", type: "callout", tone: "info", title: "Boats", content: words("Body") }, paragraph("z", "Below")], "normal"],
    [[paragraph("a", "Above"), { id: "q", type: "blockquote", content: words("Quote"), cite: "Kim" }, paragraph("z", "Below")], "h2"],
    [between({ ...LIST, items: [words("One"), { content: words("Beta"), children: [{ type: "image", src: "/lamp.png", alt: "A lamp" }] }] }), "normal"],
    [between(LIST), "h1", vocabulary({ styles: ["normal", "h2"] })],
    [[heading("a", 2, "Above"), LIST, heading("z", 2, "Below")], "normal", vocabulary({ styles: ["h2"] })],
    [between(LIST), "normal", { "data-locked-tail": "true" }],
    [[{ ...heading("t", 1, "Above"), locked: true, role: "title" }, LIST, paragraph("z", "Below")], "normal"],
  ]) {
    const canvas = await mount(attributes ?? {}, blocks);
    select(canvas, at(canvas, "Above", 1), at(canvas, "Below", 1));
    const was = doc(canvas);
    assert.equal(canvas.setBlockStyle(style), false, style);
    assert.equal(doc(canvas).eq(was), true);
    canvas.remove();
    await tick();
  }
});

// ── the block menu ───────────────────────────────────────────────────────────
test("a checklist has the same rows as a bulleted list", async () => {
  const seen = [];
  for (const block of [LIST, TASKS]) {
    const canvas = await mount({}, between(block));
    open(canvas, 1);
    seen.push(actions());
    canvas.remove();
    await tick();
  }
  assert.ok(seen[0].includes("turn:task"));
  assert.deepEqual(seen[1], seen[0]);
});
for (const [action, kind] of [["bullet", "bulletList"], ["ordered", "orderedList"]]) test(`${action} on a checklist: the id and every word stay, also in the list in it, and the ticks go; one undo brings them back`, async () => {
  const { canvas, save } = await saved(between(TASKS));
  canvas._editor.view.focus();
  select(canvas, at(canvas, "Kid", 2));
  const was = doc(canvas).toJSON();
  const before = lines(canvas);
  open(canvas, 1);
  choose(`turn:${action}`);
  assert.deepEqual([kinds(canvas), ids(canvas), lines(canvas)], [["paragraph", kind, "paragraph"], ["a", "k", "z"], before]);
  assert.equal(canvas.querySelector('.ProseMirror input[type="checkbox"]'), null, "no boxes are left");
  await tick(60);
  assert.equal(canvas._editor.view.hasFocus(), true);
  assert.deepEqual([caret(canvas).empty, caret(canvas).head], [true, at(canvas, "Kid", 2)]);
  const stored = await save();
  assert.equal(stored[1].id, "k");
  assert.equal(JSON.stringify(stored[1].items).includes("checked"), false);
  canvas.undo();
  assert.deepEqual(doc(canvas).toJSON(), was);
  assert.equal(canvas.querySelectorAll('.ProseMirror input[type="checkbox"]').length, 4);
  assert.deepEqual(await save(), between(TASKS));
  canvas.redo();
  type(canvas, "X");
  assert.equal(doc(canvas).textContent, "AboveOneBetaKiXdLastBelow");
});
const key = (digit) => (canvas) => { select(canvas, at(canvas, "Beta", 2)); press(canvas, `${digit}`, { code: `Digit${digit}`, keyCode: 48 + digit, ctrlKey: true, shiftKey: true }); };
const pick = (action) => (canvas) => { open(canvas, 1); choose(action); };
const ticks = (canvas) => { const out = []; doc(canvas).descendants((node) => { if (node.type.name === "taskItem") out.push(node.attrs.checked); }); return out; };
for (const [way, turn, kind] of [["the menu's Bulleted list", pick("turn:bullet"), "bulletList"], ["the menu's Numbered list", pick("turn:ordered"), "orderedList"], ["Mod-Shift-5", key(5), "bulletList"], ["Mod-Shift-6", key(6), "orderedList"]]) test(`${way} on a checklist, saved and opened again: no boxes; undone and saved: the ticks are back`, async () => {
  const { canvas, save } = await saved(between(TASKS));
  canvas._editor.view.focus();
  turn(canvas);
  const stored = structuredClone(await save());
  assert.deepEqual([stored[1].id, stored[1].task], ["k", false]);
  const again = await mount({}, stored);
  assert.deepEqual([kinds(again)[1], ticks(again)], [kind, []]);
  again.remove();
  canvas.undo();
  const back = structuredClone(await save());
  assert.deepEqual(back, between(TASKS));
  assert.deepEqual(ticks(await mount({}, back)), [true, false, true, true]);
});
test("a list that never was a checklist is saved without a word about it", async () => {
  const canvas = await mount({}, between(LIST));
  const sent = [];
  canvas.addEventListener("bp-canvas-ops", (event) => sent.push(...event.detail.ops));
  canvas._editor.view.focus();
  key(6)(canvas);
  type(canvas, "X");
  canvas.flushPendingChanges();
  await tick(5);
  assert.ok(sent.length);
  assert.equal(JSON.stringify(sent).includes('"task"'), false);
});
test("Checklist on a checklist: nothing happens, and the page has the focus", async () => {
  const canvas = await mount({}, between(TASKS));
  canvas._editor.view.focus();
  select(canvas, at(canvas, "Beta", 2));
  const was = doc(canvas);
  open(canvas, 1);
  choose("turn:task");
  await tick(60);
  assert.equal(doc(canvas).eq(was), true);
  assert.equal(menu(), null);
  assert.equal(canvas._editor.view.hasFocus(), true);
  assert.equal(caret(canvas).head, at(canvas, "Beta", 2));
  assert.equal(canvas.can("undo"), false);
});
for (const block of [LIST, TASKS]) for (const level of [1, 4]) test(`Heading ${level} on ${block.task ? "a checklist" : "a list"} with lists in it: each item, in order, with all its words; one undo`, async () => {
  const { canvas, save } = await saved(between(block));
  canvas._editor.view.focus();
  select(canvas, at(canvas, "Beta", 2));
  const was = doc(canvas).toJSON();
  const before = lines(canvas);
  open(canvas, 1);
  choose(`turn:h${level}`);
  assert.deepEqual(kinds(canvas), ["paragraph", ...before.slice(2).map(() => `heading${level}`), "paragraph"]);
  assert.deepEqual(lines(canvas), before);
  assert.deepEqual(ids(canvas), ["a", "k", ...before.slice(3).map(() => null), "z"]);
  assert.deepEqual([caret(canvas).empty, caret(canvas).head], [true, at(canvas, "Beta", 2)]);
  const stored = await save();
  assert.ok(stored.slice(1, -1).every((each) => each.type === "heading" && each.level === level));
  await tick(60);
  assert.equal(canvas._editor.view.hasFocus(), true);
  canvas.undo();
  assert.deepEqual(doc(canvas).toJSON(), was, "one undo");
  assert.equal(canvas.can("undo"), false);
  assert.deepEqual(await save(), between(block));
});
test("an item that stores a picture under its words: no heading is made", async () => {
  const canvas = await mount({}, between({ ...LIST, items: [words("One"), { content: words("Beta"), children: [{ type: "image", src: "/lamp.png", alt: "A lamp" }] }] }));
  const was = doc(canvas).toJSON();
  open(canvas, 1);
  choose("turn:h2");
  assert.deepEqual(doc(canvas).toJSON(), was);
});

await run(cases);
