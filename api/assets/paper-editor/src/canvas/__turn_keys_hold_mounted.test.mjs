// __turn_keys_hold_mounted.test.mjs — Mod-Shift-0 to 3 turn every block the selection touches, as the palette's rows and
// Mod-Alt-0 to 3 do, and each block keeps its id. No way to text takes a line out of a list of the document's template.
//
// Before, Mod-Shift turned the first block only, the palette and Mod-Alt gave several blocks new ids, and Mod-Alt-0 took
// the last line out of a locked list.
// Run: node src/canvas/__turn_keys_hold_mounted.test.mjs
import assert from "node:assert/strict";
import { mount, paragraph, press, run, select, tick, type, words } from "./__mounted_canvas.mjs";
import { buildCommandRegistry } from "./command-palette.js";
import { applyOps } from "./patch-fold.js";

const LOST = "Can't change this: something in it would be lost, such as its title, name or picture.";
const TEMPLATE = "Can't change this: the document template doesn't allow it.";
const HERE = "Can't change this: that kind of block can't be used here.";

const cases = [];
const test = (name, check) => cases.push([name, check]);
const doc = (canvas) => canvas._editor.state.doc;
const said = (canvas) => [...canvas.querySelectorAll("[data-bp-paste-notice], [data-bp-text-boundary], [data-bp-figure-constraint]")].map((notice) => notice.textContent);
/** Each line: its kind, its words with marks, its id and the list it stands in. */
function lines(canvas) {
  const out = [];
  doc(canvas).descendants((node, pos) => {
    if (!node.isTextblock) return true;
    const list = doc(canvas).resolve(pos + 1).depth > 2 ? doc(canvas).resolve(pos + 1).node(-2) : null;
    out.push({ kind: node.type.name + (node.attrs.level ?? ""), said: node.content.toJSON(), text: node.textContent, id: node.attrs.bpId, list: list?.type.name.endsWith("List") ? list.attrs.bpId : null });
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
const shift = (digit) => (canvas) => assert.equal(press(canvas, String(digit), { code: `Digit${digit}`, keyCode: 48 + digit, ctrlKey: true, shiftKey: true }).prevented, true);
const alt = (digit) => (canvas) => assert.equal(press(canvas, String(digit), { code: `Digit${digit}`, keyCode: 48 + digit, ctrlKey: true, altKey: true }).prevented, true);
const row = (digit) => (canvas) => canvas._choosePaletteCommand(buildCommandRegistry(canvas._editor).find((command) => command.id === (digit ? `turn-h${digit}` : "turn-paragraph")));
const WAYS = [["Mod-Shift", shift], ["Mod-Alt", alt], ["the palette", row]];
const KIND = ["paragraph", "heading1", "heading2", "heading3"];

const RICH = [{ type: "text", value: "Above " }, { type: "strong", children: words("bold") }, { type: "link", href: "/table", children: words(" a table") }];
const heading = (id, level, content, more = {}) => ({ id, type: "heading", level, content, ...more });
const [above, beside, below] = [{ id: "a", type: "paragraph", content: RICH }, paragraph("b", "Beside"), paragraph("z", "Below")];
const list = (more) => ({ id: "k", type: "list", ordered: false, items: [words("One"), words("Two"), words("Three")], ...more });
const title = heading("t", 1, words("Title"), { role: "title", locked: true });
const callout = { id: "c", type: "callout", tone: "info", title: "Lamp", content: words("Call") };

/** A page with one undo step behind it, the text from `from` to `to` selected, and its saves folded into `stored`. */
async function open(blocks, from, to = from, attributes = {}) {
  const page = [...blocks, paragraph("e", "End")];
  const canvas = await mount(attributes, page);
  let stored = structuredClone(page);
  canvas.addEventListener("bp-canvas-ops", (event) => { stored = applyOps(stored, structuredClone(event.detail.ops)); });
  canvas._editor.view.focus();
  select(canvas, at(canvas, "End", 3));
  type(canvas, "!");
  select(canvas, at(canvas, from, 1), at(canvas, to, 2));
  await tick(5);
  const save = async () => { canvas.flushPendingChanges(); await tick(5); return stored; };
  return { canvas, save };
}

// ── several blocks ───────────────────────────────────────────────────────────
const turns = (name, digit, act, blocks, from, to, expected) => test(name, async () => {
  const { canvas, save } = await open(blocks, from, to);
  const places = () => [at(canvas, from, 1), at(canvas, to, 2)];
  const was = doc(canvas);
  const before = lines(canvas);
  act(canvas);
  await tick(60);
  assert.deepEqual(lines(canvas).map((line) => line.kind), expected);
  assert.deepEqual(lines(canvas).map((line) => line.said), before.map((line) => line.said), "words, marks and links");
  lines(canvas).forEach((line, i) => { if (before[i].id) assert.equal(line.id, before[i].id, `the id of "${line.text}"`); });
  assert.deepEqual([canvas._editor.state.selection.anchor, canvas._editor.state.selection.head], places());
  assert.equal(canvas._editor.view.hasFocus(), true);
  assert.deepEqual(said(canvas), []);
  const stored = await save();
  assert.equal(new Set(stored.map((block) => block.id)).size, stored.length, "each id once");
  for (const line of before) if (line.id && !blocks.some((block) => block.type === "section")) assert.ok(stored.some((block) => block.id === line.id), `${line.id} is stored`);
  canvas.undo();
  assert.equal(doc(canvas).eq(was), true, "one undo");
  canvas.undo();
  assert.equal(doc(canvas).lastChild.textContent, "End", "and the next is the person's own last change");
});
for (const digit of [0, 1, 2, 3]) for (const [way, act] of WAYS) {
  const kind = KIND[digit];
  const mixed = [above, heading("b", 5, words("Beside")), { id: "q", type: "blockquote", content: words("Quote") }, below];
  turns(`${way}-${digit} over text, a heading and a quote`, digit, act(digit), mixed, "Above", "Below", [kind, kind, kind, kind, "paragraph"]);
  turns(`${way}-${digit} from text into a list: the lines that are selected`, digit, act(digit), [heading("a", 5, RICH), list(), below], "Above", "Two", [kind, kind, kind, "paragraph", "paragraph", "paragraph"]);
}
for (const [way, act] of WAYS) {
  turns(`${way}-2 on two blocks in a section`, 2, act(2), [{ id: "s", type: "section", title: "Part", blocks: [above, beside] }, below], "Above", "Beside", ["heading2", "heading2", "paragraph", "paragraph"]);
  turns(`${way}-2 on headings 2: text again`, 2, act(2), [heading("a", 2, RICH), heading("z", 2, words("Below"))], "Above", "Below", ["paragraph", "paragraph", "paragraph"]);
}
test("a selection made from the end to the start", async () => {
  const { canvas } = await open([above, beside, below], "Above");
  select(canvas, at(canvas, "Below", 2), at(canvas, "Above", 1));
  shift(3)(canvas);
  assert.deepEqual(lines(canvas).map((line) => line.kind), ["heading3", "heading3", "heading3", "paragraph"]);
});

// ── one block: as before ─────────────────────────────────────────────────────
for (const digit of [0, 1, 2, 3]) for (const [where, from, to] of [["a caret in a list", "Two"], ["two lines of a list", "One", "Two"]]) test(`Mod-Shift-${digit}, ${where}: the whole list`, async () => {
  const { canvas } = await open([above, list(), below], from, to);
  if (!to) select(canvas, at(canvas, from, 1));
  shift(digit)(canvas);
  assert.deepEqual(lines(canvas).map((line) => line.kind), ["paragraph", KIND[digit], KIND[digit], KIND[digit], "paragraph", "paragraph"]);
  assert.equal(lines(canvas)[1].id, "k");
});
test("Mod-Shift-2 on one heading 2: it stays", async () => {
  const { canvas } = await open([heading("a", 2, RICH), below], "Above");
  const was = doc(canvas);
  shift(2)(canvas);
  assert.equal(doc(canvas).eq(was), true);
});

// ── refused: a sentence, and nothing else ────────────────────────────────────
const refused = (name, sentence, act, ...page) => test(name, async () => {
  const { canvas } = await open(...page);
  const { doc: was, selection } = canvas._editor.state;
  act(canvas);
  await tick(60);
  assert.deepEqual(said(canvas), [sentence]);
  assert.equal(doc(canvas).eq(was), true, "the page stands");
  assert.equal(canvas._editor.state.selection.eq(selection), true, "and the selection");
  assert.equal(canvas._editor.view.hasFocus(), true);
  canvas.undo();
  assert.equal(doc(canvas).lastChild.textContent, "End", "the next undo is the person's own last change");
});
const locked = list({ locked: true });
const FIELD = { "data-vocabulary": JSON.stringify({ styles: ["normal", "h2"], lists: ["bullet"], marks: ["strong"], annotations: ["link"], of: [] }) };
for (const [way, act] of WAYS) {
  for (const digit of [0, 2]) {
    refused(`${way}-${digit} over a callout with a title`, LOST, act(digit), [above, callout, below], "Above", "Below");
    refused(`${way}-${digit} from the locked title to text`, TEMPLATE, act(digit), [title, below], "Title", "Below");
    refused(`${way}-${digit} from text into a locked list`, TEMPLATE, act(digit), [above, locked, below], "Above", "Three");
    refused(`${way}-${digit} from a locked list to text`, TEMPLATE, act(digit), [above, locked, below], "Three", "Below");
    for (const line of ["One", "Two", "Three"]) refused(`${way}-${digit} on ${line} in a locked list`, TEMPLATE, act(digit), [above, locked, below], line);
    refused(`${way}-${digit} on the only line of a locked list`, TEMPLATE, act(digit), [above, { ...locked, items: [words("One")] }, below], "One");
  }
  refused(`${way}-1 over two blocks in a field without it`, HERE, act(1), [paragraph("a", "Above"), below], "Above", "Below", FIELD);
}
// A lock holds the title in its place. Its level is the person's own, as the server has it.
for (const [way, act] of WAYS) test(`${way}-2 on the locked title: a heading 2, still locked`, async () => {
  const { canvas, save } = await open([title, below], "Title");
  act(2)(canvas);
  await tick(5);
  const { level, bpId, locked: held } = doc(canvas).firstChild.attrs;
  assert.deepEqual([level, bpId, held], [2, "t", true]);
  assert.deepEqual(said(canvas), []);
  const [stored] = await save();
  assert.deepEqual([stored.type, stored.level, stored.locked, stored.role], ["heading", 2, true, "title"]);
});

await run(cases);
