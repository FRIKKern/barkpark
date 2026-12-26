// __list_buttons_join_mounted.test.mjs — the palette's and the host's list buttons, and Mod-Shift-4, 5, 6 and 8, join text
// and a list that stand side by side, as Mod-Shift-7 does, and the palette's Paragraph says no when it was held back.
//
// The buttons ran Tiptap's own commands, which put the list into the item of the text above it, or left lines out. The
// keys turned one of the selected blocks only.
// Run: node src/canvas/__list_buttons_join_mounted.test.mjs
import assert from "node:assert/strict";
import { buildCommandRegistry } from "./command-palette.js";
import { mount, paragraph, press, run, select, tick, words } from "./__mounted_canvas.mjs";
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
const taken = (canvas, digit) => assert.equal(list(canvas, digit).prevented, true);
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
const PLACES = [["Above", "Beta"], ["Beta", "Below"], ["Below", "Above"]];
const BUTTONS = {
  "the palette's Bullet list": ["bulletList", (canvas) => row(canvas, "turn-bullet")],
  "the palette's Ordered list": ["orderedList", (canvas) => row(canvas, "turn-ordered")],
  "the host's bullet": ["bulletList", (canvas) => canvas.toggleList("bullet"), "bullet"],
  "the host's number": ["orderedList", (canvas) => canvas.toggleList("number"), "number"],
  "Mod-Shift-4": ["taskList", (canvas) => taken(canvas, 4)],
  "Mod-Shift-5": ["bulletList", (canvas) => taken(canvas, 5)],
  "Mod-Shift-6": ["orderedList", (canvas) => taken(canvas, 6)],
  "Mod-Shift-8": ["bulletList", (canvas) => taken(canvas, 8)],
};

// ── text and a list side by side ─────────────────────────────────────────────
for (const [button, [kind, act, toolbar]] of Object.entries(BUTTONS)) for (const [name, block] of KINDS) for (const [from, to] of PLACES) {
  test(`${button} from ${from} to ${to}, ${name} between: one list with the list's id, an item a line`, async () => {
    const { canvas, save } = await saved(between(block));
    const places = () => [at(canvas, from, 1), at(canvas, to, 2)];
    select(canvas, ...places());
    const before = lines(canvas);
    const joined = (line) => !["Above", "Below"].includes(line.text) || [from, to].includes(line.text);
    // A checklist in a checklist goes along, as from the block menu. Any other list in the list stays what it is.
    const under = (line) => line.lists.slice(1).map((each) => (each === "taskList" ? kind : each));
    // In a checklist a line that was no item of one is open. The others keep their ticks.
    const tickOf = (line) => (kind !== "taskList" ? null : line.lists.length > 1 ? line.ticked : line.ticked ?? false);
    if (toolbar) assert.equal(canvas.can("toggleList", { kind: toolbar }), true);
    const answer = act(canvas);
    if (toolbar) assert.equal(answer, true);
    const after = lines(canvas);
    assert.deepEqual(after, before.map((line) => (joined(line) ? { ...line, lists: [kind, ...under(line)], ticked: tickOf(line) } : line)));
    assert.deepEqual(ids(canvas), ["a", "k", "z"].filter((id) => id === "k" || ![from, to].includes(id === "a" ? "Above" : "Below")));
    assert.deepEqual([caret(canvas).anchor, caret(canvas).head], places());
    await tick(60);
    assert.equal(canvas._editor.view.hasFocus(), true);
    if (kind === "orderedList") {
      const keyed = await mount({}, between(block));
      select(keyed, at(keyed, from, 1), at(keyed, to, 2));
      assert.equal(list(keyed, 7).prevented, true);
      assert.deepEqual(lines(keyed), after, "as Mod-Shift-7");
      assert.deepEqual(ids(keyed), ids(canvas));
      keyed.remove();
    }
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
for (const [button, [, act, toolbar]] of Object.entries(BUTTONS)) test(`${button} across text and a list, one of them locked: nothing, and no`, async () => {
  for (const blocks of [between({ ...NESTED, locked: true }), [{ ...paragraph("a", "Above"), locked: true }, NESTED]]) {
    const canvas = await mount({}, blocks);
    select(canvas, at(canvas, "Above", 1), at(canvas, "Beta", 2));
    const was = doc(canvas);
    if (toolbar) assert.equal(canvas.can("toggleList", { kind: toolbar }), false);
    const answer = act(canvas);
    if (toolbar) assert.equal(answer, false);
    assert.equal(doc(canvas).eq(was), true);
    assert.equal(canvas.can("undo"), false);
    canvas.remove();
    await tick();
  }
});
test("the host's list buttons on a list alone, and in an item with a list under it: as before", async () => {
  const canvas = await mount({}, between(NESTED));
  select(canvas, at(canvas, "One", 1), at(canvas, "Last", 2));
  assert.equal(canvas.toggleList("number"), true);
  assert.deepEqual([doc(canvas).child(1).type.name, ids(canvas)], ["orderedList", ["a", "k", "z"]]);
  canvas.undo();
  select(canvas, at(canvas, "Beta", 1), at(canvas, "Kid", 2));
  assert.equal(canvas.toggleList("number"), true);
  assert.deepEqual([doc(canvas).child(1).type.name, ids(canvas)], ["orderedList", ["a", "k", "z"]]);
  assert.deepEqual(lines(canvas).find((line) => line.text.startsWith("Kid")).lists.length, 2);
});
test("Mod-Shift-4, 5, 6 and 8 on one block: a list changes kind with its id, a line of text becomes a list of its own", async () => {
  for (const [digit, kind, block] of [[4, "taskList", NESTED], [5, "bulletList", { ...NESTED, ordered: true }], [6, "orderedList", NESTED], [8, "bulletList", TICKED]]) {
    const canvas = await mount({}, between(block));
    select(canvas, at(canvas, "Last", 1));
    taken(canvas, digit);
    assert.deepEqual([doc(canvas).child(1).type.name, ids(canvas)], [kind, ["a", "k", "z"]]);
    canvas.undo();
    assert.deepEqual(ids(canvas), ["a", "k", "z"]);
    canvas.remove();
    const text = await mount({}, between(paragraph("b", "Beta")));
    select(text, at(text, "Beta", 1));
    taken(text, digit);
    assert.deepEqual(doc(text).content.content.map((node) => node.type.name), ["paragraph", kind, "paragraph"]);
    text.undo();
    assert.deepEqual(ids(text), ["a", "b", "z"]);
    text.remove();
    await tick();
  }
});

// ── a field's own rules ──────────────────────────────────────────────────────
const field = (rules) => ({ "data-vocabulary": JSON.stringify({ styles: ["normal"], lists: ["bullet"], marks: [], ...rules }) });
test("Mod-Shift-6 across text and a list in a field without numbered lists: nothing, and the key is taken", async () => {
  const canvas = await mount(field(), between({ id: "k", type: "list", ordered: false, items: [words("One"), words("Beta")] }));
  select(canvas, at(canvas, "Above", 1), at(canvas, "Beta", 2));
  const was = doc(canvas);
  taken(canvas, 6);
  assert.equal(doc(canvas).eq(was), true);
  assert.equal(canvas.can("undo"), false);
});
test("the palette's Paragraph in a field without plain text: nothing, and no", async () => {
  const canvas = await mount(field({ styles: ["h2"] }), [{ id: "h", type: "heading", level: 2, content: words("Head") }, { id: "k", type: "list", ordered: false, items: [words("One"), words("Beta")] }]);
  for (const [from, to] of [["Head", "Head"], ["Beta", "Beta"], ["Head", "Beta"]]) {
    select(canvas, at(canvas, from, 1), at(canvas, to, 2));
    const was = doc(canvas);
    assert.equal(buildCommandRegistry(canvas._editor).find((command) => command.id === "turn-paragraph").run(canvas._editor), false, `${from} to ${to}`);
    assert.equal(doc(canvas).eq(was), true);
  }
});

// ── Paragraph's answer ───────────────────────────────────────────────────────
test("Paragraph in the middle of a locked list: nothing; the palette's row and the host say no, and the key is taken", async () => {
  const canvas = await mount({}, between({ ...NESTED, locked: true }));
  canvas._editor.view.focus();
  select(canvas, at(canvas, "One", 1), at(canvas, "Beta", 2));
  const was = doc(canvas);
  const paragraphRow = () => buildCommandRegistry(canvas._editor).find((command) => command.id === "turn-paragraph").run(canvas._editor);
  assert.equal(paragraphRow(), false);
  assert.equal(canvas.setBlockStyle("normal"), false);
  assert.equal(turn(canvas, 0).prevented, true);
  assert.equal(doc(canvas).eq(was), true);
  select(canvas, at(canvas, "Above", 1));
  assert.equal(paragraphRow(), true, "text already");
  canvas.remove();
  const open = await mount({}, between(NESTED));
  select(open, at(open, "One", 1), at(open, "Beta", 2));
  assert.equal(buildCommandRegistry(open._editor).find((command) => command.id === "turn-paragraph").run(open._editor), true);
  assert.deepEqual(lines(open).find((line) => line.text === "One").lists, []);
});

await run(cases);
