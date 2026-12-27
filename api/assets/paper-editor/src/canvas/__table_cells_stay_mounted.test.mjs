// __table_cells_stay_mounted.test.mjs — deleting letters never deletes a table's cells.
//
// Backspace first in a cell joined it to the cell before, Delete in an empty one removed it, and Backspace, Delete, cut or a
// typed letter over several cells left one of them. The words to the right then stood under the wrong heading.
// Run: node src/canvas/__table_cells_stay_mounted.test.mjs
import assert from "node:assert/strict";
import { mount, paragraph, press, run, select, tick, type, window, words } from "./__mounted_canvas.mjs";

const cases = [];
const test = (name, check) => cases.push([name, check]);
const doc = (canvas) => canvas._editor.state.doc;
const caret = (canvas) => canvas._editor.state.selection;
const spots = (canvas) => { const out = []; doc(canvas).descendants((node, pos) => { if (node.isTextblock) out.push({ node, cell: /Cell$/.test(node.type.name), text: node.textContent, from: pos + 1, to: pos + 1 + node.content.size }); }); return out; };
const cells = (canvas) => spots(canvas).filter((spot) => spot.cell);
const lines = (canvas) => spots(canvas).filter((spot) => !spot.cell).map((spot) => spot.text);
const texts = (canvas) => cells(canvas).map((cell) => cell.text);
const spot = (canvas, text) => { const [found, more] = spots(canvas).filter((each) => each.text === text); assert.ok(found && !more, `one "${text}"`); return found; };
/** The columns each row covers: its own colspans, and the rowspans that reach it from above. */
function widths(canvas) {
  const out = [];
  doc(canvas).descendants((table) => {
    if (table.type.name !== "bpTable") return;
    const rows = Array(table.childCount).fill(0);
    table.forEach((row, _offset, at) => row.forEach(({ attrs }) => { for (let each = at; each < at + attrs.rowspan; each++) rows[each] += attrs.colspan; }));
    out.push(rows);
  });
  return out;
}
/** The rows on the page itself, not in the editor's document. */
const drawn = (canvas) => [...canvas.querySelectorAll("table.bp-table tr")].map((row) => [...row.cells].map((cell) => cell.textContent));

const erase = (canvas, held) => press(canvas, "Backspace", { code: "Backspace", keyCode: 8, ...held });
const remove = (canvas, held) => press(canvas, "Delete", { code: "Delete", keyCode: 46, ...held });
function cut(canvas) {
  const data = {};
  const event = new window.Event("cut", { bubbles: true, cancelable: true });
  Object.defineProperty(event, "clipboardData", { value: { clearData() {}, setData: (kind, value) => { data[kind] = value; } } });
  canvas._editor.view.dom.dispatchEvent(event);
  return data;
}
/** What a phone's keyboard says: no key, only what the browser is about to do. */
function input(canvas, inputType, data = null) {
  const event = new window.InputEvent("beforeinput", { inputType, data, bubbles: true, cancelable: true });
  canvas._editor.view.dom.dispatchEvent(event);
  return event.defaultPrevented;
}
const GESTURES = { Backspace: erase, Delete: remove, cut, "a typed letter": (canvas) => type(canvas, "x"), "a phone's Backspace": (canvas) => input(canvas, "deleteContentBackward"), "a phone's letter": (canvas) => input(canvas, "insertText", "x") };
const typed = (name) => (name.endsWith("letter") ? "x" : "");

const TABLE = { id: "t", type: "table", head: ["Ship", "Port", "Year"].map(words), rows: [["a1", "b1", "c1"], ["a2", "", "c2"], ["a3", "b3", "c3"]].map((row) => row.map(words)) };
const MERGED = { ...TABLE, spans: [{ row: 0, col: 0, rowspan: 2, colspan: 1 }, { row: 2, col: 1, rowspan: 1, colspan: 2 }] };
const PLACES = {
  "on the page": (blocks) => blocks,
  "in a section": (blocks) => [{ id: "s", type: "section", title: "S", blocks }],
  "in a tab": (blocks) => [{ id: "s", type: "tabs", tabs: [{ id: "x", label: "S", blocks }] }],
};
for (const [name, table] of Object.entries({ "a table": TABLE, "a table with merged cells": MERGED })) for (const [where, hold] of Object.entries(PLACES)) {
  const page = () => mount({}, hold([paragraph("p", "Above"), table, paragraph("q", "Below")]));

  test(`Backspace first and Delete last in every cell of ${name} ${where}`, async () => {
    const canvas = await page();
    const before = doc(canvas);
    for (let at = 0; at < cells(canvas).length; at++) for (const [act, edge] of [[erase, "from"], [remove, "to"]]) for (const held of [{}, { ctrlKey: true }, { altKey: true }, { shiftKey: true }]) {
      select(canvas, cells(canvas)[at][edge]);
      const { selection } = canvas._editor.state;
      assert.equal(act(canvas, held).prevented, true, "the browser deletes nothing either");
      assert.ok(doc(canvas).eq(before), `cell ${at}: ${JSON.stringify(texts(canvas))}`);
      assert.ok(caret(canvas).eq(selection), "the caret stays");
    }
    assert.equal(canvas.can("undo"), false, "there is nothing to undo");
  });
  test(`a selection over the cells of ${name} ${where} empties them, and one undo brings the words back`, async () => {
    for (const [gesture, act] of Object.entries(GESTURES)) {
      const canvas = await page();
      const before = doc(canvas);
      const was = texts(canvas);
      const [first, last] = [was.indexOf("b1"), was.indexOf("c2")];
      const from = spot(canvas, "b1").from + 1;
      select(canvas, from, spot(canvas, "c2").from + 1);
      const data = act(canvas);
      const want = was.map((text, at) => (at === first ? `b${typed(gesture)}` : at === last ? "2" : at > first && at < last ? "" : text));
      assert.deepEqual(texts(canvas), want, gesture);
      assert.deepEqual(widths(canvas), [[3, 3, 3, 3]], gesture);
      assert.deepEqual(drawn(canvas).flat(), want, `${gesture}, on the page`);
      assert.equal(caret(canvas).head, from + typed(gesture).length, "the caret is in the first cell");
      if (gesture === "cut") assert.match(data["text/plain"], /1[^]*c1[^]*c/, "the words are on the clipboard");
      canvas.undo();
      assert.deepEqual(doc(canvas).toJSON(), before.toJSON(), `${gesture}, one undo`);
      canvas.remove();
    }
  });
  test(`a selection that starts or ends outside ${name} ${where} leaves every row whole`, async () => {
    for (const [gesture, act] of Object.entries(GESTURES)) for (const side of ["above", "below"]) {
      const canvas = await page();
      const before = doc(canvas);
      side === "above" ? select(canvas, spot(canvas, "Above").from + 2, spot(canvas, "c1").from + 1) : select(canvas, spot(canvas, "c1").from + 1, spot(canvas, "Below").from + 2);
      act(canvas);
      const what = `${gesture}, ${side}`;
      assert.deepEqual(widths(canvas), [[3, 3, 3, 3]], what);
      assert.deepEqual(lines(canvas), side === "above" ? [`Ab${typed(gesture)}`, "Below"] : ["Above", "low"], what);
      assert.ok(texts(canvas).includes(side === "above" ? "1" : `c${typed(gesture)}`), what);
      canvas.undo();
      assert.deepEqual(doc(canvas).toJSON(), before.toJSON(), `${what}, one undo`);
      canvas.remove();
    }
  });
}
test("a phone's keyboard at a cell's edge, and inside a cell", async () => {
  const canvas = await mount({}, [TABLE]);
  const before = doc(canvas);
  for (const text of ["b1", ""]) {
    select(canvas, spot(canvas, text).from);
    assert.equal(input(canvas, "deleteContentBackward"), true);
    select(canvas, spot(canvas, text).to);
    assert.equal(input(canvas, "deleteContentForward"), true);
  }
  select(canvas, spot(canvas, "b1").from + 1);
  assert.equal(input(canvas, "deleteContentBackward"), false, "the letter is the browser's to delete");
  await tick(80);
  assert.ok(doc(canvas).eq(before));
});
test("a cell keeps its alignment and what is stored with it", async () => {
  const canvas = await mount({}, [{ ...TABLE, rows: [[{ content: words("a1"), align: "right" }, words("b1"), { content: words("c1"), align: "center" }]] }]);
  const looks = () => cells(canvas).map(({ node }) => node.attrs);
  const before = looks();
  select(canvas, spot(canvas, "a1").from, spot(canvas, "c1").to);
  erase(canvas);
  assert.deepEqual(looks(), before);
});
test("two tables, and a table that is taken whole", async () => {
  const other = { id: "u", type: "table", rows: [["n1", "n2"].map(words)] };
  const both = await mount({}, [TABLE, paragraph("m", "Middle"), other]);
  select(both, spot(both, "b1").from, spot(both, "n1").to);
  erase(both);
  assert.deepEqual([widths(both), lines(both)], [[[3, 3, 3, 3], [2]], []]);
  for (const [from, to, left] of [["Above", "Below", ["Ablow"]], ["Above", "c3", ["Ab", "Below"]]]) {
    const canvas = await mount({}, [paragraph("p", "Above"), TABLE, paragraph("q", "Below")]);
    select(canvas, spot(canvas, from).from + 2, spot(canvas, to).from + 2);
    erase(canvas);
    assert.deepEqual([widths(canvas), lines(canvas)], [[], left]);
    canvas.undo();
    assert.deepEqual(widths(canvas), [[3, 3, 3, 3]]);
    canvas.remove();
  }
});
test("Enter from the line above into a table breaks the line, not the rows", async () => {
  const canvas = await mount({}, [paragraph("p", "Above"), TABLE]);
  const before = doc(canvas);
  select(canvas, spot(canvas, "Above").from + 2, spot(canvas, "b1").from + 1);
  press(canvas, "Enter", { code: "Enter", keyCode: 13 });
  assert.deepEqual([widths(canvas), lines(canvas)], [[[3, 3, 3, 3]], ["Ab", ""]]);
  canvas.undo();
  assert.deepEqual(doc(canvas).toJSON(), before.toJSON());
});
test("on a Mac, Ctrl+D in a table deletes forward and Cmd+D duplicates; elsewhere Ctrl+D duplicates; the same with Caps Lock on", async () => {
  let key = "d";
  const d = (canvas, held) => press(canvas, key, { code: "KeyD", keyCode: 68, ...held });
  const tables = (canvas) => widths(canvas).length;
  for (const mac of [true, false]) for (key of ["d", "D"]) {
    if (mac) Object.defineProperty(navigator, "platform", { configurable: true, value: "MacIntel" });
    try {
      const canvas = await mount({}, [paragraph("p", "Above"), TABLE, paragraph("q", "Below")]);
      const before = doc(canvas);
      select(canvas, spot(canvas, "a1").to);
      d(canvas, { metaKey: true });
      assert.equal(tables(canvas), 2, "Cmd+D");
      canvas.undo();
      select(canvas, spot(canvas, "a1").to);
      const { prevented } = d(canvas, { ctrlKey: true });
      assert.deepEqual([prevented, tables(canvas)], [true, mac ? 1 : 2]);
      if (!mac) continue;
      assert.ok(doc(canvas).eq(before), "last in a cell nothing goes");
      select(canvas, spot(canvas, "a1").from + 1);
      assert.equal(d(canvas, { ctrlKey: true }).prevented, false, "in a word the letter is the browser's to delete");
      assert.ok(doc(canvas).eq(before));
      select(canvas, spot(canvas, "b1").from + 1, spot(canvas, "c1").from + 1);
      d(canvas, { ctrlKey: true });
      assert.deepEqual([texts(canvas).slice(3, 6), widths(canvas)], [["a1", "b", "1"], [[3, 3, 3, 3]]]);
      select(canvas, spot(canvas, "Below").from);
      d(canvas, { ctrlKey: true });
      assert.deepEqual(lines(canvas), ["Above", "Below", "Below"], "outside a table as before");
    } finally {
      if (mac) delete navigator.platform;
    }
  }
});
test("an input method or a dead key over several cells empties them and writes in the first", async () => {
  const scroll = window.scrollBy;
  window.scrollBy = () => {}; // jsdom has none
  const compose = (canvas, kind, data) => canvas._editor.view.dom.dispatchEvent(new window.CompositionEvent(kind, { bubbles: true, data }));
  for (const [from, to, want, left] of [
    ["b1", "c2", ["a1", "b\u00e9", "", "", "", "2"], ["Above", "Below"]],
    ["Above", "b1", ["", "1", "c1", "a2", "", "c2"], ["A\u00e9", "Below"]],
  ]) {
    const canvas = await mount({}, [paragraph("p", "Above"), TABLE, paragraph("q", "Below")]);
    const { view } = canvas._editor;
    const before = doc(canvas);
    view.focus();
    select(canvas, spot(canvas, from).from + 1, spot(canvas, to).from + 1);
    compose(canvas, "compositionstart", "");
    assert.deepEqual(widths(canvas), [[3, 3, 3, 3]], "no cell goes");
    assert.equal(view.composing, true, "it goes on");
    // What the browser does then: it writes where the caret is, and says it is done.
    const { node } = view.domAtPos(caret(canvas).from);
    const letters = node.nodeType === 3 ? node : node.firstChild;
    letters.data += "\u00e9";
    window.getSelection().collapse(letters, letters.length);
    await tick(20);
    compose(canvas, "compositionend", "\u00e9");
    await tick(80);
    assert.deepEqual(texts(canvas).slice(3, 9), want);
    assert.deepEqual([widths(canvas), lines(canvas)], [[[3, 3, 3, 3]], left]);
    for (let i = 0; i < 2 && !doc(canvas).eq(before); i++) canvas.undo();
    assert.deepEqual(doc(canvas).toJSON(), before.toJSON(), "undo brings the words back");
    canvas.remove();
  }
  window.scrollBy = scroll;
});

// ── the single Table editor ──────────────────────────────────────────────────
await import("../index.js");
const row = (...kinds) => ({ kind: "array", cells: kinds });
const PROTECTED = { kind: "inline-array", inline: { v: 1, anchors: ["text"], opaque: ["text"] } };
function single() {
  const editor = document.createElement("bp-paper-editor");
  editor.setAttribute("data-editor-mode", "table");
  editor.block = { id: "t", type: "table", shape: { v: 2, head: { state: "absent" }, rows: [row("inline-array", "inline-array", PROTECTED)] }, head: null, rows: [["a1", "b1", "c1"].map(words)] };
  document.body.append(editor);
  assert.ok(editor._editor?.isEditable);
  return { editor, status: editor.querySelector("[data-table-edit-status]") };
}
test("the single Table editor: edges stay, cells are emptied, and a protected cell is still refused", async () => {
  const { editor, status } = single();
  for (const [text, act, edge] of [["b1", erase, "from"], ["c1", erase, "from"], ["a1", remove, "to"]]) {
    select(editor, spot(editor, text)[edge]);
    assert.equal(act(editor).prevented, true);
    assert.deepEqual([texts(editor), status.hidden], [["a1", "b1", "c1"], true]);
  }
  select(editor, spot(editor, "b1").from, spot(editor, "c1").to);
  erase(editor);
  assert.deepEqual(texts(editor), ["a1", "b1", "c1"]);
  assert.equal(status.hidden, false);
  assert.match(status.textContent, /protected Table content/);
  select(editor, spot(editor, "a1").from, spot(editor, "b1").to);
  erase(editor);
  assert.deepEqual([texts(editor), status.hidden], [["", "", "c1"], true]);
  editor._editor.commands.undo();
  assert.deepEqual(texts(editor), ["a1", "b1", "c1"]);
  select(editor, spot(editor, "b1").from, spot(editor, "c1").to);
  editor._editor.view.dom.dispatchEvent(new window.CompositionEvent("compositionstart", { bubbles: true, data: "" }));
  assert.deepEqual([texts(editor), caret(editor).empty], [["a1", "b1", "c1"], true], "an input method deletes nothing there");
  editor.remove();
});

await run(cases);
