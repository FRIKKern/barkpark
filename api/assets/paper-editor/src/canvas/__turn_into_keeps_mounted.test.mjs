// __turn_into_keeps_mounted.test.mjs — a block turned into another kind, or moved, keeps the caret and every word.
//
// The turn-into keys left a whole list selected, so the next letter erased it, and put the caret of a line at its start.
// The block menu left the page without focus. In a callout, a note or a card the keys threw the title away.
// Run: node src/canvas/__turn_into_keeps_mounted.test.mjs
import assert from "node:assert/strict";
// First: the editor's libraries read which computer this is as they load, and Node's own answer on a Mac makes Mod the Cmd key.
import { mount, paragraph, press, run, select, tick, type, words } from "./__mounted_canvas.mjs";
import { AllSelection, NodeSelection } from "@tiptap/pm/state";
import { buildCommandRegistry } from "./command-palette.js";
import { applyOps } from "./patch-fold.js";

const cases = [];
const test = (name, check) => cases.push([name, check]);
const digit = (canvas, n, held) => press(canvas, String(n), { code: `Digit${n}`, keyCode: 48 + n, ctrlKey: true, ...held });
const shift = (n) => [`Mod-Shift-${n}`, (canvas) => digit(canvas, n, { shiftKey: true })];
const alt = (n) => [`Mod-Alt-${n}`, (canvas) => digit(canvas, n, { altKey: true })];
const doc = (canvas) => canvas._editor.state.doc;
const caret = (canvas) => canvas._editor.state.selection;
const lines = (canvas) => { const out = []; doc(canvas).descendants((node) => { if (node.isTextblock) out.push(node.textContent); }); return out; };
const kind = (canvas, i) => doc(canvas).child(i).type.name + (doc(canvas).child(i).attrs.level ?? "");
/** The place `letter` letters into `text`. */
function at(canvas, text, letter = 0) {
  let found = null;
  doc(canvas).descendants((node, pos) => {
    if (found == null && node.isTextblock && node.textContent.includes(text)) found = pos + 1 + node.textContent.indexOf(text) + letter;
  });
  assert.notEqual(found, null, `"${text}" is on the page`);
  return found;
}
const NAMES = ["Alpha", "Beta", "Gamma"];
const list = (more = {}) => ({ id: "k", type: "list", ...more, items: NAMES.map((name) => words(name)) });
const tasks = { id: "k", type: "list", task: true, items: NAMES.map((name) => ({ content: words(name), checked: name === "Beta" })) };
const between = (block) => [paragraph("a", "Above"), block, paragraph("z", "Below")];

// ── the keys ─────────────────────────────────────────────────────────────────
const TURNED = { 0: "paragraph", 1: "heading1", 2: "heading2", 3: "heading3", 4: "taskList", 5: "bulletList", 6: "orderedList", 8: "bulletList" };
const LISTS = { "a numbered list": list({ ordered: true }), "a bulleted list": list(), "a checklist": tasks };
const LINES = {
  "a paragraph": paragraph("k", "Beta"), "a heading": { id: "k", type: "heading", level: 2, content: words("Beta") },
  "a quote": { id: "k", type: "blockquote", content: words("Beta") }, "a pullquote": { id: "k", type: "pullquote", content: words("Beta") },
  "a lead": { id: "k", type: "ingress", content: words("Beta") }, "an eyebrow": { id: "k", type: "eyebrow", text: "Beta" }, "a byline": { id: "k", type: "byline", items: ["Beta"] },
};
for (const [name, block] of Object.entries({ ...LISTS, ...LINES })) for (const [n, want] of Object.entries(TURNED)) {
  test(`Mod-Shift-${n} in ${name}: typing goes on at the same letter, and undo brings the block back`, async () => {
    const canvas = await mount({}, between(block));
    const was = doc(canvas);
    select(canvas, at(canvas, "Beta", 2));
    assert.equal(shift(n)[1](canvas).prevented, true);
    assert.equal(kind(canvas, 1), want);
    assert.equal(caret(canvas).empty, true, "nothing is selected");
    assert.equal(caret(canvas).head, at(canvas, "Beta", 2));
    const after = lines(canvas);
    type(canvas, "X");
    assert.deepEqual(lines(canvas), after.map((line) => (line === "Beta" ? "BeXta" : line)));
    canvas.undo();
    if (!doc(canvas).eq(was)) canvas.undo();
    assert.deepEqual(doc(canvas).toJSON(), was.toJSON());
    assert.equal(caret(canvas).head, at(canvas, "Beta", 2), "the caret after the undo");
  });
}
test("the words typed just before a turn are still there after its undo, and redo turns the block again with its id", async () => {
  const canvas = await mount({}, between(list({ ordered: true })));
  select(canvas, at(canvas, "Beta", 4));
  type(canvas, " and more");
  const was = doc(canvas).toJSON();
  shift(8)[1](canvas);
  const turned = doc(canvas).toJSON();
  assert.equal(doc(canvas).child(1).attrs.bpId, "k");
  canvas.undo();
  assert.deepEqual(doc(canvas).toJSON(), was);
  canvas.redo();
  assert.deepEqual(doc(canvas).toJSON(), turned);
});
test("what was selected is selected afterwards, forwards and backwards", async () => {
  for (const [, turn] of [shift(8), shift(4), shift(2)]) for (const flip of [false, true]) {
    const canvas = await mount({}, between(list({ ordered: true })));
    const ends = () => (flip ? [at(canvas, "Beta", 2), at(canvas, "Alpha", 3)] : [at(canvas, "Alpha", 3), at(canvas, "Beta", 2)]);
    select(canvas, ...ends());
    turn(canvas);
    assert.deepEqual([caret(canvas).anchor, caret(canvas).head], ends());
    canvas.remove();
  }
});
test("a line break counts as one letter", async () => {
  const canvas = await mount({}, [paragraph("k", "One\ntwo")]);
  for (const [, turn] of [shift(1), shift(8)]) for (let i = 0; i <= 7; i += 1) {
    const from = at(canvas, "One", i);
    const letter = canvas._editor.state.doc.resolve(from).parentOffset;
    select(canvas, from);
    turn(canvas);
    assert.deepEqual([caret(canvas).empty, caret(canvas).$head.parentOffset], [true, letter]);
    if (kind(canvas, 0) !== "paragraph") canvas.undo();
  }
});

// ── left alone ───────────────────────────────────────────────────────────────
const HELD = {
  "a callout": { type: "callout", tone: "info", title: "Remember", content: words("Body text") },
  "a note": { type: "note", label: "Label", lead: "Lead", text: "Body text" },
  "a card": { type: "card", slots: { title: [{ id: "ct", type: "heading", level: 3, text: "Title" }], body: [paragraph("cb", "Body text")] } },
  "a quote with a name": { type: "blockquote", content: words("Body text"), cite: "Ada Example" },
};
const PLACES = {
  "on the page": (block) => block,
  "in a section": (...blocks) => ({ id: "s", type: "section", title: "S", blocks }),
  "in a tab": (...blocks) => ({ id: "s", type: "tabs", tabs: [{ id: "t", label: "S", blocks }] }),
};
const KEYS = [...[0, 1, 2, 3, 4, 5, 6, 7, 8, 9].map(shift), ...[0, 1, 2, 3, 4, 5, 6].map(alt)];
function untouched(canvas, turn, name) {
  const before = canvas._editor.state;
  const answer = turn(canvas);
  assert.ok(doc(canvas).eq(before.doc), `${name} changed the page`);
  assert.ok(caret(canvas).eq(before.selection), `${name} moved the caret`);
  return answer;
}
for (const [name, block] of Object.entries(HELD)) for (const [where, hold] of Object.entries(PLACES)) {
  test(`no turn-into key and no palette row touches ${name} ${where}`, async () => {
    const canvas = await mount({}, between(hold({ id: "k", ...block })));
    select(canvas, at(canvas, "Body text", 4));
    for (const [key, turn] of KEYS) assert.equal(untouched(canvas, turn, key).prevented, true, `${key} goes no further`);
    const rows = buildCommandRegistry(canvas._editor).filter((row) => row.id.startsWith("turn-"));
    assert.equal(rows.length, 10);
    for (const row of rows) untouched(canvas, () => row.run(canvas._editor), row.id);
    assert.equal(canvas.can("undo"), false, "there is nothing to undo");
  });
}
test("all of a page with a callout on it is left alone by the keys that turn what is selected", async () => {
  const canvas = await mount({}, between({ id: "k", ...HELD["a callout"] }));
  canvas._editor.view.dispatch(canvas._editor.state.tr.setSelection(new AllSelection(doc(canvas))));
  for (const [key, turn] of [...[0, 1, 2, 3, 4, 5, 6].map(alt), shift(7), shift(9)]) untouched(canvas, turn, key);
});
test("in a section and a tab, Mod-Alt and Mod-Shift-7 still turn the line the caret is in", async () => {
  for (const hold of Object.values(PLACES)) for (const [[key, turn], want] of [[alt(2), "heading"], [shift(7), "orderedList"]]) {
    const canvas = await mount({}, between(hold(paragraph("k", "Body text"))));
    select(canvas, at(canvas, "Body text", 4));
    turn(canvas);
    const kinds = [];
    doc(canvas).descendants((node) => { kinds.push(node.type.name); });
    assert.ok(kinds.includes(want), key);
    assert.equal(caret(canvas).head, at(canvas, "Body text", 4), key);
    canvas.remove();
  }
});
const BOXES = {
  "in a section": PLACES["in a section"], "in a tab": PLACES["in a tab"],
  "in a step": (...blocks) => ({ id: "s", type: "steps", steps: [{ id: "t", title: "S", blocks }] }),
  "in an expandable": (...blocks) => ({ id: "s", type: "expandable", summary: "S", blocks }),
};
/** Each line on the page: what it is in, itself and its words. */
const each = (canvas) => { const out = []; doc(canvas).descendants((node, _pos, parent) => { if (node.isTextblock) out.push(`${/Item$/.test(parent.type.name) ? `${parent.type.name} ` : ""}${node.type.name}${node.attrs.level ?? ""} ${node.textContent}`); }); return out; };
const LINE = { 1: "heading1", 2: "heading2", 3: "heading3", 4: "taskItem paragraph", 5: "listItem paragraph", 6: "listItem paragraph", 8: "listItem paragraph" };
for (const [where, hold] of Object.entries(BOXES)) test(`Mod-Shift-1 to 8 ${where} turn the line the caret is in, and no other`, async () => {
  for (const [n, want] of Object.entries(LINE)) for (const more of [[], [paragraph("m", "More")]]) {
    const canvas = await mount({}, between(hold(paragraph("k", "Body text"), ...more)));
    const was = doc(canvas);
    select(canvas, at(canvas, "Body text", 4));
    const turned = ["paragraph Above", `${want} Body text`, ...more.map(() => "paragraph More"), "paragraph Below"];
    for (const again of [false, true]) {
      assert.equal(shift(n)[1](canvas).prevented, true, n);
      assert.deepEqual(each(canvas), turned, `${n}${again ? ", pressed again" : ""}`);
      assert.deepEqual([caret(canvas).empty, caret(canvas).head], [true, at(canvas, "Body text", 4)]);
    }
    canvas.undo();
    assert.deepEqual(doc(canvas).toJSON(), was.toJSON(), `${n}, one undo`);
    canvas.remove();
  }
  const canvas = await mount({}, between(hold({ id: "k", type: "heading", level: 2, content: words("Body text") }, paragraph("m", "More"))));
  select(canvas, at(canvas, "Body text", 4));
  shift(0)[1](canvas);
  assert.deepEqual(each(canvas), ["paragraph Above", "paragraph Body text", "paragraph More", "paragraph Below"]);
});
test("a line that can't be turned where it is leaves the key to the page", async () => {
  const canvas = await mount({}, between({ id: "k", type: "columns", cols: 2, columns: [[paragraph("c1", "Body text")], [paragraph("c2", "More")]] }));
  select(canvas, at(canvas, "Body text", 4));
  assert.equal(untouched(canvas, shift(4)[1], "a checklist in a column").prevented, false);
  assert.equal(shift(2)[1](canvas).prevented, true);
  assert.deepEqual(each(canvas), ["paragraph Above", "heading2 Body text", "paragraph More", "paragraph Below"]);
});
/** What a page that saves would hold after `turn`, and the operations it was sent. */
async function saved(blocks, turn) {
  const canvas = await mount({}, structuredClone(blocks));
  const ops = [];
  canvas.addEventListener("bp-canvas-ops", (event) => ops.push(...structuredClone(event.detail.ops)));
  turn(canvas);
  await tick(5);
  canvas.flushPendingChanges();
  await tick(20);
  return { canvas, ops, stored: applyOps(structuredClone(blocks), ops) };
}
const HIDDEN = [{ type: "image", id: "im", src: "/x.png", alt: "Hidden" }];
for (const [where, hold] of Object.entries(BOXES)) test(`an item that stores a picture under its words is not turned ${where}, and its neighbour is`, async () => {
  for (const children of [HIDDEN, [paragraph("e", "Extra words"), ...HIDDEN]]) {
    const blocks = between(hold({ id: "L", type: "list", ordered: false, items: [{ content: words("One"), children }, { content: words("Two") }] }));
    for (const [key, turn] of KEYS) {
      const { canvas, ops } = await saved(blocks, (it) => {
        select(it, at(it, "One", 1));
        assert.equal(untouched(it, turn, key).prevented, true, `${key} goes no further`);
      });
      assert.deepEqual(ops, [], key);
      canvas.remove();
    }
    const { canvas, stored } = await saved(blocks, (it) => { select(it, at(it, "Two", 1)); shift(2)[1](it); });
    assert.ok(each(canvas).includes("heading2 Two"));
    assert.ok(JSON.stringify(stored).includes(JSON.stringify(children)), "all that the other item stores");
    canvas.remove();
  }
});
test("a turn into a list that can't be done changes nothing, also no id", async () => {
  const section = between(PLACES["in a section"](paragraph("k", "Body text")));
  const column = between({ id: "k", type: "columns", cols: 2, columns: [[paragraph("c1", "Body text")], [paragraph("c2", "More")]] });
  for (const [blocks, to, digits] of [[section, "Below", [4, 5, 6, 7, 8, 9]], [column, "Body text", [4, 9]]]) for (const n of digits) {
    const { canvas, ops } = await saved(blocks, (it) => {
      select(it, at(it, "Body text", 1), at(it, to, 3));
      // Tiptap has keys of its own for 7, 8 and 9.
      assert.equal(untouched(it, shift(n)[1], `Mod-Shift-${n}`).prevented, n > 6, `Mod-Shift-${n}`);
    });
    assert.deepEqual(ops, [], `Mod-Shift-${n}`);
    canvas.remove();
  }
});
const BESIDE = { 4: { task: true }, 5: {}, 6: { ordered: true }, 7: { ordered: true }, 8: {}, 9: { task: true } };
for (const [where, up, down] of [["above", true, false], ["below", false, true], ["above and below", true, true], ["nowhere near", false, false]]) test(`a line turned into a list in a section, with such a list ${where}: the other lines keep their list, start, id and ticks`, async () => {
  for (const [n, more] of Object.entries(BESIDE)) {
    const beside = (id, start) => ({ id, type: "list", ordered: false, ...more, ...(more.ordered ? { start } : {}), items: [`${id}1`, `${id}2`].map((name) => ({ content: words(name), ...(more.task ? { checked: true } : {}) })) });
    const [above, below] = [beside("u", 12), beside("d", 24)];
    const blocks = between(PLACES["in a section"](...(up ? [above] : []), paragraph("k", "Body text"), ...(down ? [below] : [])));
    const { canvas, stored } = await saved(blocks, (it) => {
      const was = doc(it);
      select(it, at(it, "Body text", 4));
      shift(n)[1](it);
      assert.equal(caret(it).head, at(it, "Body text", 4), n);
      it.undo();
      assert.deepEqual(doc(it).toJSON(), was.toJSON(), `${n}, one undo`);
      it.redo();
    });
    const now = stored[1].blocks;
    assert.equal(now.length, down ? 2 : 1, n);
    const own = now[0];
    assert.equal(own.type, "list", n);
    if (up) assert.deepEqual({ ...own, items: own.items.slice(0, 2) }, above, n);
    assert.equal(own.items.length, up ? 3 : 1, n);
    if (!up) assert.equal(own.start, undefined, n);
    if (down) assert.deepEqual(now[1], below, n);
    canvas.remove();
  }
});
test("a bulleted list in a section turned into a numbered one keeps its id, and joins no other list", async () => {
  const numbered = (id, start) => ({ id, type: "list", ordered: true, start, items: [{ content: words(id) }] });
  const [above, below] = [numbered("u", 12), numbered("d", 24)];
  for (const n of [6, 7]) {
    const { canvas, stored } = await saved(between(PLACES["in a section"](above, list(), below)), (it) => { select(it, at(it, "Beta", 2)); shift(n)[1](it); });
    const [first, own, last] = stored[1].blocks;
    assert.deepEqual([first, last], [above, below]);
    assert.deepEqual([own.id, own.ordered, own.items.length], ["k", true, 3]);
    canvas.remove();
  }
});
for (const [where, hold] of Object.entries(PLACES)) test(`a callout without a title is turned by the keys, the palette, "# " and the toolbar ${where}`, async () => {
  const TURNS = {
    ...Object.fromEntries([...[1, 2, 3, 4, 5, 6, 8].map(shift), ...[1, 2, 3].map(alt)]),
    palette: (canvas) => buildCommandRegistry(canvas._editor).find((row) => row.id === "turn-h2").run(canvas._editor),
    "# ": (canvas) => { select(canvas, at(canvas, "Body text")); type(canvas, "# "); },
    toolbar: (canvas) => { assert.equal(canvas.can("setBlockStyle", { style: "h2" }), true); assert.equal(canvas.setBlockStyle("h2"), true); },
  };
  for (const [name, turn] of Object.entries(TURNS)) {
    const canvas = await mount({}, between(hold({ id: "k", type: "callout", tone: "info", content: words("Body text") })));
    select(canvas, at(canvas, "Body text", 4));
    turn(canvas);
    assert.match(each(canvas)[1], /^(heading\d|(task|list)Item paragraph) Body text$/, name);
    assert.deepEqual(lines(canvas), ["Above", "Body text", "Below"], name);
    canvas.remove();
  }
});

// ── the block menu ───────────────────────────────────────────────────────────
async function choose(canvas, index, action) {
  canvas._handle._index = index;
  canvas._handle._openMenu();
  assert.equal(canvas._editor.view.hasFocus(), false, "the open menu has the focus");
  document.querySelector(`.bp-block-menu [data-action="${action}"]`).click();
  await tick(60);
  assert.equal(document.querySelector(".bp-block-menu"), null);
}
for (const action of ["turn:bullet", "turn:task", "turn:h2", "turn:ordered"]) for (const [where, from, to] of [["in the block", ["Beta", 2], ["Beta", 2]], ["elsewhere", ["Below", 2], ["Gamma", 5]]]) {
  test(`${action} in the block menu with the caret ${where}: the editor has the focus and typing goes on`, async () => {
    const canvas = await mount({}, between(list({ ordered: true })));
    canvas._editor.view.focus();
    select(canvas, at(canvas, ...from));
    await choose(canvas, 1, action);
    assert.equal(canvas._editor.view.hasFocus(), true);
    assert.deepEqual([caret(canvas).empty, caret(canvas).head], [true, at(canvas, ...to)]);
  });
}
test("words selected before the block menu are not erased by a letter after it", async () => {
  const canvas = await mount({}, between(list({ ordered: true })));
  canvas._editor.view.focus();
  select(canvas, at(canvas, "Alpha"), at(canvas, "Gamma", 2));
  await choose(canvas, 1, "turn:bullet");
  type(canvas, "X");
  assert.deepEqual(lines(canvas), ["Above", "Alpha", "Beta", "GaXmma", "Below"]);
});

// ── moving ───────────────────────────────────────────────────────────────────
const move = (canvas, key) => press(canvas, key, { ctrlKey: true, shiftKey: true });
test("Mod-Shift-Up and Down move the block and the caret stays at its letter, as often as they are pressed", async () => {
  const canvas = await mount({}, between(list()));
  select(canvas, at(canvas, "Beta", 3));
  for (const [key, want] of [["ArrowUp", [...NAMES, "Above", "Below"]], ["ArrowDown", ["Above", ...NAMES, "Below"]], ["ArrowDown", ["Above", "Below", ...NAMES]]]) {
    move(canvas, key);
    assert.deepEqual(lines(canvas), want);
    assert.deepEqual([caret(canvas).empty, caret(canvas).head], [true, at(canvas, "Beta", 3)]);
  }
});
test("a selected divider that is moved is still selected", async () => {
  const canvas = await mount({}, between({ id: "k", type: "divider" }));
  canvas._editor.view.dispatch(canvas._editor.state.tr.setSelection(NodeSelection.create(doc(canvas), doc(canvas).child(0).nodeSize)));
  move(canvas, "ArrowDown");
  assert.equal(kind(canvas, 2), "divider");
  assert.equal(caret(canvas).node?.type.name, "divider");
});

await run(cases);
