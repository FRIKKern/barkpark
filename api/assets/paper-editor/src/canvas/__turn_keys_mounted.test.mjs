// __turn_keys_mounted.test.mjs — Mod-Alt-1 to 6 turn each selected line of a list as the palette does, a locked list
// keeps its kind, the palette's "Paragraph" takes one line out of a list, and Mod-Shift-9 joins text and a list.
//
// Tiptap's own commands left some of the lines in the list, or put the list into the item of the text above it.
// Run: node src/canvas/__turn_keys_mounted.test.mjs
import assert from "node:assert/strict";
import { buildCommandRegistry } from "./command-palette.js";
import { mount, paragraph, press, run, select, tick, type, words } from "./__mounted_canvas.mjs";
import { applyOps } from "./patch-fold.js";

const cases = [];
const test = (name, check) => cases.push([name, check]);
const doc = (canvas) => canvas._editor.state.doc;
const caret = (canvas) => canvas._editor.state.selection;
const ids = (canvas) => doc(canvas).content.content.map((node) => node.attrs.bpId);
/** Each line: its words with marks, its kind, the kinds of the lists it stands in, and its tick. */
function lines(canvas) {
  const out = [];
  doc(canvas).descendants((node, pos) => {
    if (!node.isTextblock) return true;
    const $line = doc(canvas).resolve(pos + 1);
    const lists = [];
    for (let depth = 1; depth < $line.depth; depth += 1) if ($line.node(depth).type.name.endsWith("List")) lists.push($line.node(depth).type.name);
    const ticked = $line.node(-1).type.name === "taskItem" ? $line.node(-1).attrs.checked : null;
    out.push({ said: node.content.toJSON(), text: node.textContent, kind: node.type.name + (node.attrs.level ?? ""), lists, ticked });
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
async function saved(blocks) {
  const canvas = await mount({}, blocks);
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
const heading = (canvas, level) => press(canvas, String(level), { code: `Digit${level}`, keyCode: 48 + level, ctrlKey: true, altKey: true });
const list = (canvas, digit) => press(canvas, String(digit), { code: `Digit${digit}`, keyCode: 48 + digit, ctrlKey: true, shiftKey: true });
const row = (canvas, id) => canvas._choosePaletteCommand(buildCommandRegistry(canvas._editor).find((command) => command.id === id));
async function menu(canvas, kind) {
  canvas._handle._index = 1;
  canvas._handle._openMenu();
  document.querySelector(`.bp-block-menu [data-action="turn:${kind}"]`).click();
  await tick(60);
}

const RICH = [{ type: "text", value: "Kid " }, { type: "strong", children: words("bold") }, { type: "link", href: "/table", children: words(" a table") }];
const inner = (items, more = {}) => ({ type: "list", ordered: false, ...more, items });
const NESTED = { id: "k", type: "list", ordered: false, items: [words("One"), { content: words("Beta"), children: [inner([RICH])] }, words("Last")] };
const TICKED = { id: "k", type: "list", ordered: false, task: true, items: [
  { content: words("One"), checked: true },
  { content: words("Beta"), checked: false, children: [inner([{ content: RICH, checked: true }], { task: true })] },
  { content: words("Last"), checked: false },
] };
const FLAT_TICKED = { ...TICKED, items: [TICKED.items[0], { content: words("Beta"), checked: false }] };
const between = (block) => [paragraph("a", "Above"), block, paragraph("z", "Below")];
const KINDS = [["a bulleted list", NESTED], ["a checklist", TICKED]];

/** What is on the page is saved with ids of its own and opens the same; one undo brings back the page and what was stored. */
async function whole(canvas, save, blocks, before) {
  const after = lines(canvas);
  const stored = await save();
  assert.equal(new Set(stored.map((block) => block.id)).size, stored.length, "each id once");
  const again = await mount({}, stored);
  assert.deepEqual(lines(again), after, "opened again");
  again.remove();
  canvas.undo();
  assert.deepEqual(lines(canvas), before);
  assert.equal(canvas.can("undo"), false, "one undo");
  assert.deepEqual(await save(), blocks);
}

// ── the heading keys ─────────────────────────────────────────────────────────
for (const [name, block] of KINDS) for (const [from, to] of [["Beta", "Beta"], ["One", "Beta"], ["Last", "Kid"], ["One", "Last"], ["Above", "Below"]]) {
  test(`Mod-Alt-2 from ${from} to ${to} in ${name}: those lines and no other, as the palette's row; again: text`, async () => {
    const { canvas, save } = await saved(between(block));
    const places = () => [at(canvas, from, 1), at(canvas, to, 2)];
    select(canvas, ...places());
    const before = lines(canvas);
    const [first, last] = [from, to].map((text) => before.findIndex((line) => line.text.startsWith(text))).sort((a, b) => a - b);
    const expected = (kind) => before.map((line, i) => (i >= first && i <= last ? [line.said, kind, null] : [line.said, line.kind, line.lists.at(-1) ?? null]));
    const now = () => lines(canvas).map((line) => [line.said, line.kind, line.lists.at(-1) ?? null]);
    assert.equal(heading(canvas, 2).prevented, true);
    assert.deepEqual(now(), expected("heading2"));
    assert.deepEqual([caret(canvas).anchor, caret(canvas).head], places());
    await whole(canvas, save, between(block), before);
    row(canvas, "turn-h2");
    assert.deepEqual(now(), expected("heading2"), "the palette's row");
    heading(canvas, 2);
    assert.deepEqual(now(), expected("paragraph"));
    heading(canvas, 6);
    assert.deepEqual(now(), expected("heading6"));
    await tick(60);
    assert.equal(canvas._editor.view.hasFocus(), true);
  });
}
test("Mod-Alt-2 on an item that stores a picture under its words: nothing, and the key is taken", async () => {
  const canvas = await mount({}, between({ ...NESTED, items: [words("One"), { content: words("Beta"), children: [{ type: "image", src: "/lamp.png", alt: "A lamp" }] }] }));
  select(canvas, at(canvas, "Above", 1), at(canvas, "Beta", 2));
  const was = doc(canvas);
  assert.equal(heading(canvas, 2).prevented, true);
  assert.equal(doc(canvas).eq(was), true);
});

// ── a locked list ────────────────────────────────────────────────────────────
const WAYS = {
  "the palette's Bullet list": (canvas) => row(canvas, "turn-bullet"),
  "the palette's Ordered list": (canvas) => row(canvas, "turn-ordered"),
  "Mod-Shift-7": (canvas) => list(canvas, 7),
  "Mod-Shift-8": (canvas) => list(canvas, 8),
  "Mod-Shift-9": (canvas) => list(canvas, 9),
  "the menu's Bulleted list": (canvas) => menu(canvas, "bullet"),
  "the menu's Numbered list": (canvas) => menu(canvas, "ordered"),
  "the menu's Checklist": (canvas) => menu(canvas, "task"),
};
for (const [way, turn] of Object.entries(WAYS)) test(`${way} on a locked list: it stays as it is, and can still be written in`, async () => {
  for (const block of [NESTED, TICKED, FLAT_TICKED]) for (const [from, to] of [["Beta", "Beta"], ["Beta", "Below"], ...(block === FLAT_TICKED ? [] : [["Kid", "Kid"]])]) {
    const canvas = await mount({}, between({ ...block, locked: true }));
    select(canvas, at(canvas, from, 1), at(canvas, to, 1));
    const was = doc(canvas);
    await turn(canvas);
    assert.equal(doc(canvas).eq(was), true, `${from} to ${to}`);
    assert.equal(canvas.can("undo"), false);
    select(canvas, at(canvas, "Beta", 2));
    type(canvas, "X");
    assert.ok(at(canvas, "BeXta"));
    canvas.remove();
    await tick();
  }
});

// ── "Paragraph" on one line ──────────────────────────────────────────────────
for (const [name, block] of KINDS) for (const line of ["One", "Beta", "Kid", "Last"]) test(`the palette's Paragraph on ${line} in ${name}: that line and no other, with its marks and the caret`, async () => {
  const { canvas, save } = await saved(between(block));
  select(canvas, at(canvas, line, 2));
  const before = lines(canvas);
  row(canvas, "turn-paragraph");
  assert.deepEqual(
    lines(canvas).map((each) => [each.said, each.kind, each.lists.at(-1) ?? null, each.ticked]),
    before.map((each) => [each.said, "paragraph", ...(each.text.startsWith(line) ? [null, null] : [each.lists.at(-1) ?? null, each.ticked])]),
  );
  assert.deepEqual([caret(canvas).empty, caret(canvas).head], [true, at(canvas, line, 2)]);
  await tick(60);
  assert.equal(canvas._editor.view.hasFocus(), true);
  await whole(canvas, save, between(block), before);
});
test("the palette's Paragraph on the only item: the text keeps the list's id", async () => {
  const canvas = await mount({}, between({ id: "k", type: "list", ordered: false, items: [words("One")] }));
  select(canvas, at(canvas, "One", 1));
  row(canvas, "turn-paragraph");
  assert.deepEqual(ids(canvas), ["a", "k", "z"]);
  assert.equal(doc(canvas).child(1).type.name, "paragraph");
});

// ── Mod-Shift-9 across text and a list ───────────────────────────────────────
for (const [name, block] of KINDS) for (const [from, to] of [["Above", "Beta"], ["Beta", "Below"], ["Below", "Above"]]) test(`Mod-Shift-9 from ${from} to ${to}, ${name} between: one checklist with the list's id, an item a line`, async () => {
  const { canvas, save } = await saved(between(block));
  const places = () => [at(canvas, from, 1), at(canvas, to, 2)];
  select(canvas, ...places());
  const before = lines(canvas);
  const joined = (line) => !["Above", "Below"].includes(line.text) || [from, to].includes(line.text);
  assert.equal(list(canvas, 9).prevented, true);
  assert.deepEqual(lines(canvas), before.map((line) => (joined(line) ? {
    ...line, lists: ["taskList", ...line.lists.slice(1)], ticked: line.lists.length > 1 || block === TICKED && line.lists.length ? line.ticked : false,
  } : line)));
  assert.deepEqual(ids(canvas), ["a", "k", "z"].filter((id) => id === "k" || ![from, to].includes(id === "a" ? "Above" : "Below")));
  assert.deepEqual([caret(canvas).anchor, caret(canvas).head], places());
  assert.equal(canvas._editor.view.hasFocus(), true);
  await whole(canvas, save, between(block), before);
});

await run(cases);
