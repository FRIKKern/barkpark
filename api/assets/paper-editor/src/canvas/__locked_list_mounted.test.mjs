// __locked_list_mounted.test.mjs — the host's list buttons leave a list of the document's template as it is, no way of
// turning empties such a list or makes it another kind, and Mod-Shift-7 and 8 join text and a list.
//
// Tiptap's own commands took lines out of the locked list, or put the list into the item of the text above it.
// Run: node src/canvas/__locked_list_mounted.test.mjs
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
const list = (canvas, digit) => press(canvas, String(digit), { code: `Digit${digit}`, keyCode: 48 + digit, ctrlKey: true, shiftKey: true });
const turn = (canvas, digit) => press(canvas, String(digit), { code: `Digit${digit}`, keyCode: 48 + digit, ctrlKey: true, altKey: true });
const row = (canvas, id) => canvas._choosePaletteCommand(buildCommandRegistry(canvas._editor).find((command) => command.id === id));

const RICH = [{ type: "text", value: "Kid " }, { type: "strong", children: words("bold") }, { type: "link", href: "/table", children: words(" a table") }];
const inner = (items, more = {}) => ({ type: "list", ordered: false, ...more, items });
const NESTED = { id: "k", type: "list", ordered: false, items: [words("One"), { content: words("Beta"), children: [inner([RICH])] }, words("Last")] };
const TICKED = { id: "k", type: "list", ordered: false, task: true, items: [
  { content: words("One"), checked: true },
  { content: words("Beta"), checked: false, children: [inner([{ content: RICH, checked: true }], { task: true })] },
  { content: words("Last"), checked: false },
] };
const between = (block) => [paragraph("a", "Above"), block, paragraph("z", "Below")];
const KINDS = [["a bulleted list", NESTED], ["a numbered list", { ...NESTED, ordered: true }], ["a checklist", TICKED]];
const PLACES = [["One", "One"], ["Beta", "Beta"], ["Kid", "Kid"], ["Last", "Last"], ["Beta", "Last"], ["One", "Last"], ["Above", "Beta"], ["Last", "Below"], ["Above", "Below"]];

// ── the host's toolbar ───────────────────────────────────────────────────────
for (const [name, block] of KINDS) for (const kind of ["bullet", "number"]) test(`the host's ${kind} on ${name} that is locked: false, and nothing happens`, async () => {
  for (const [from, to] of PLACES) {
    const canvas = await mount({}, between({ ...block, locked: true }));
    select(canvas, at(canvas, from, 1), at(canvas, to, 2));
    const was = doc(canvas);
    assert.equal(canvas.can("toggleList", { kind }), false);
    assert.equal(canvas.toggleList(kind), false, `${from} to ${to}`);
    assert.equal(doc(canvas).eq(was), true, `${from} to ${to}`);
    assert.equal(canvas.can("undo"), false);
    select(canvas, at(canvas, "Beta", 2));
    type(canvas, "X");
    assert.ok(at(canvas, "BeXta"));
    canvas.remove();
    await tick();
  }
});
test("the host's list buttons on a list that is not locked: the other kind with the id, then the item out", async () => {
  const canvas = await mount({}, between(NESTED));
  select(canvas, at(canvas, "Last", 1));
  assert.equal(canvas.can("toggleList", { kind: "number" }), true);
  assert.equal(canvas.toggleList("number"), true);
  assert.deepEqual([doc(canvas).child(1).type.name, ids(canvas)], ["orderedList", ["a", "k", "z"]]);
  assert.equal(canvas.toggleList("number"), true);
  assert.deepEqual(lines(canvas).find((line) => line.text === "Last").lists, []);
});

// ── Paragraph and the headings ───────────────────────────────────────────────
const WAYS = {
  "the palette's Paragraph": (canvas) => row(canvas, "turn-paragraph"),
  "Mod-Alt-0": (canvas) => turn(canvas, 0),
  "the palette's Heading 2": (canvas) => row(canvas, "turn-h2"),
  "Mod-Alt-2": (canvas) => turn(canvas, 2),
  "the host's normal": (canvas) => canvas.setBlockStyle("normal"),
  "the host's h2": (canvas) => canvas.setBlockStyle("h2"),
};
for (const [way, act] of Object.entries(WAYS)) test(`${way} in a locked list: the list keeps its place, its kind and a line, and no word goes`, async () => {
  for (const [, block] of KINDS) for (const [from, to] of PLACES) {
    const { canvas, save } = await saved(between({ ...block, locked: true }));
    select(canvas, at(canvas, from, 1), at(canvas, to, 2));
    const [was, said] = [doc(canvas).child(1), lines(canvas).map((line) => line.said)];
    act(canvas);
    const now = doc(canvas).child(1);
    assert.deepEqual([now.type.name, now.attrs.bpId, now.attrs.locked], [was.type.name, "k", true], `${from} to ${to}`);
    assert.notEqual(now.textContent, "");
    assert.deepEqual(lines(canvas).map((line) => line.said), said);
    const stored = await save();
    assert.deepEqual([stored[1].id, stored[1].locked], ["k", true]);
    canvas.remove();
    await tick();
  }
});

// ── Mod-Shift-7 and 8 across text and a list ─────────────────────────────────
for (const [digit, kind] of [[7, "orderedList"], [8, "bulletList"]]) for (const [name, block] of KINDS) for (const [from, to] of [["Above", "Beta"], ["Beta", "Below"], ["Below", "Above"]]) {
  test(`Mod-Shift-${digit} from ${from} to ${to}, ${name} between: one list with the list's id, an item a line`, async () => {
    const { canvas, save } = await saved(between(block));
    const places = () => [at(canvas, from, 1), at(canvas, to, 2)];
    select(canvas, ...places());
    const before = lines(canvas);
    const joined = (line) => !["Above", "Below"].includes(line.text) || [from, to].includes(line.text);
    // A checklist in a checklist goes along, as from the block menu. Any other list in the list stays what it is.
    const under = (line) => line.lists.slice(1).map((each) => (each === "taskList" ? kind : each));
    assert.equal(list(canvas, digit).prevented, true);
    const after = lines(canvas);
    assert.deepEqual(after, before.map((line) => (joined(line) ? { ...line, lists: [kind, ...under(line)], ticked: null } : line)));
    assert.deepEqual(ids(canvas), ["a", "k", "z"].filter((id) => id === "k" || ![from, to].includes(id === "a" ? "Above" : "Below")));
    assert.deepEqual([caret(canvas).anchor, caret(canvas).head], places());
    assert.equal(canvas._editor.view.hasFocus(), true);
    const stored = await save();
    assert.equal(new Set(stored.map((each) => each.id)).size, stored.length, "each id once");
    const again = await mount({}, stored);
    assert.deepEqual(lines(again), after, "opened again");
    again.remove();
    canvas.undo();
    assert.deepEqual(lines(canvas), before);
    assert.equal(canvas.can("undo"), false, "one undo");
    assert.deepEqual(await save(), JSON.parse(JSON.stringify(between(block))));
  });
}
test("Mod-Shift-7 and 8 across text and a locked list: nothing, and the key is taken", async () => {
  for (const digit of [7, 8]) {
    const canvas = await mount({}, between({ ...NESTED, locked: true }));
    select(canvas, at(canvas, "Above", 1), at(canvas, "Beta", 2));
    const was = doc(canvas);
    assert.equal(list(canvas, digit).prevented, true);
    assert.equal(doc(canvas).eq(was), true);
  }
});

await run(cases);
