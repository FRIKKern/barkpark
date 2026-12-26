// __paste_in_cell_mounted.test.mjs — what is pasted in a table's cell stays in that cell.
//
// Two lines in a cell took the table apart: a cell holds one run of words, and ProseMirror made room for more. Now each
// line is a line of the cell, and what a cell can't hold is refused in words. Typing in a cell that holds a line break
// was refused too, whoever had put it there: the break was read back from the page as a node a cell can't store.
// Run: node src/canvas/__paste_in_cell_mounted.test.mjs
import assert from "node:assert/strict";
import { mount, paragraph, paste, run, select, tick, window, words } from "./__mounted_canvas.mjs";

const cases = [];
const test = (name, check) => cases.push([name, check]);
const doc = (canvas) => canvas._editor.state.doc;
const spots = (canvas) => { const out = []; doc(canvas).descendants((node, pos) => { if (node.isTextblock) out.push({ node, cell: /Cell$/.test(node.type.name), text: node.textContent, from: pos + 1, to: pos + 1 + node.content.size }); }); return out; };
const texts = (canvas) => spots(canvas).filter((spot) => spot.cell).map((spot) => spot.text);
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
const drawn = (canvas) => [...canvas.querySelectorAll("table.bp-table tr")].flatMap((row) => [...row.cells].map((cell) => cell.textContent));
const notice = (canvas) => canvas.querySelector("[data-bp-paste-notice]")?.textContent ?? "";
const NOTHING = /^Nothing was pasted\./;

const TABLE = { id: "t", type: "table", head: ["Ship", "Port", "Year"].map(words), rows: [["a1", "b1", "c1"], ["a2", "", "c2"], ["a3", "b3", "c3"]].map((row) => row.map(words)) };
const MERGED = { ...TABLE, spans: [{ row: 0, col: 0, rowspan: 2, colspan: 1 }, { row: 2, col: 1, rowspan: 1, colspan: 2 }] };
const PLACES = {
  "on the page": (blocks) => blocks,
  "in a section": (blocks) => [{ id: "s", type: "section", title: "S", blocks }],
  "in a tab": (blocks) => [{ id: "s", type: "tabs", tabs: [{ id: "x", label: "S", blocks }] }],
};
const LINES = {
  "two lines": ["", "Tea\nCake", "Tea\nCake"],
  "Windows line ends": ["", "Tea\r\nCake\r\n", "Tea\nCake"],
  "one cell from a spreadsheet": ["", "Tea\r\n", "Tea"],
  "a Markdown list": ["", "- Tea\n- Cake", "Tea\nCake"],
  "one numbered line": ["", "1. Tea", "1. Tea"],
  "one numbered line that begins with spaces": ["", "   1. Tea", "   1. Tea"],
  "a name that begins with a letter and a full stop": ["", " C. Hansen", " C. Hansen"],
  "paragraphs": ["<p>Tea <b>hot</b></p><p>Cake <a href=\"https://example.com/c\">here</a></p>", "Tea hot\nCake here", "Tea hot\nCake here"],
  "a nested list": ["<ul><li>Tea<ul><li>Green</li></ul></li><li>Cake</li></ul>", "Tea\nGreen\nCake", "Tea\nGreen\nCake"],
  "a line break": ["<p>Tea<br>Cake</p>", "Tea\nCake", "Tea\nCake"],
};
const HOLDS_NOT = {
  "a picture": ["<p>Tea</p><p><img src=\"https://example.com/c.png\"></p><p>Cake</p>", "Tea\nCake"],
  "a divider": ["<p>Tea</p><hr><p>Cake</p>", "Tea\nCake"],
  "code": ["<p>Tea</p><pre>x = 1</pre>", "Tea\nx = 1"],
  "Markdown code": ["", "Tea\n```\nx = 1\n```"],
};
for (const [name, table] of Object.entries({ "a table": TABLE, "a table with merged cells": MERGED })) for (const [where, hold] of Object.entries(PLACES)) {
  const page = () => mount({}, hold([paragraph("p", "Above"), table, paragraph("q", "Below")]));
  const last = table.spans ? "b3" : "c3"; // a merged b3 covers the place of c3, which is not there

  test(`lines stay in a cell of ${name} ${where}, and one undo takes them away`, async () => {
    for (const [way, [html, text, want]] of Object.entries(LINES)) for (const cell of ["Ship", "a1", "b3"]) {
      const canvas = await page();
      const before = doc(canvas);
      const was = texts(canvas);
      const at = spot(canvas, cell).from + 1;
      select(canvas, at);
      paste(canvas, html, text);
      await tick();
      const now = was.map((each) => (each === cell ? cell[0] + want + cell.slice(1) : each));
      assert.deepEqual(texts(canvas), now, way);
      assert.deepEqual(drawn(canvas), now, `${way}, on the page`);
      assert.deepEqual(widths(canvas), [[3, 3, 3, 3]], way);
      assert.equal(canvas._editor.state.selection.head, at + want.length, `${way}: the caret stands after it`);
      assert.equal(notice(canvas), "", way);
      canvas.undo();
      assert.deepEqual(doc(canvas).toJSON(), before.toJSON(), `${way}, one undo`);
      canvas.remove();
    }
  });
  test(`what a cell can't hold is refused in words ${where}, ${name}`, async () => {
    for (const [way, [html, text]] of Object.entries(HOLDS_NOT)) for (const to of ["a1", "c2"]) {
      const canvas = await page();
      select(canvas, spot(canvas, "a1").from, spot(canvas, to).to);
      const { doc: before, selection } = canvas._editor.state;
      paste(canvas, html, text);
      await tick();
      assert.ok(doc(canvas).eq(before), `${way}: nothing is pasted, and nothing taken away`);
      assert.ok(canvas._editor.state.selection.eq(selection), way);
      assert.match(notice(canvas), NOTHING, way);
      canvas.remove();
    }
  });
  test(`a paste over several cells, and out of ${name} ${where}`, async () => {
    for (const [from, to, lands] of [["b1", "c2", "b1"], ["Above", "a1", null], [last, "Below", last]]) {
      const canvas = await page();
      const before = doc(canvas);
      select(canvas, spot(canvas, from).from + 1, spot(canvas, to).from + 1);
      paste(canvas, "", "Tea\nCake");
      await tick();
      assert.deepEqual(widths(canvas), [[3, 3, 3, 3]], `${from} to ${to}`);
      if (lands) assert.ok(texts(canvas).includes(`${lands[0]}Tea\nCake`), JSON.stringify(texts(canvas)));
      else assert.ok(!texts(canvas).join("").includes("Tea"), "the caret was above the table, and so are the lines");
      canvas.undo();
      assert.deepEqual(doc(canvas).toJSON(), before.toJSON(), `${from} to ${to}, one undo`);
      assert.equal(canvas.can("undo"), false, "it was one step");
      canvas.remove();
    }
  });
}
test("marks and links are kept, and the lines are saved", async () => {
  const canvas = await mount({}, [TABLE]);
  select(canvas, spot(canvas, "b1").to);
  paste(canvas, ...LINES.paragraphs);
  const cell = canvas.recoverySnapshot().blocks[0].rows[0][1];
  assert.deepEqual(cell.map(({ type }) => type), ["text", "strong", "text", "link"]);
  assert.equal(cell[2].value, "\nCake ");
});
test("lines dropped in a cell stay in it", async () => {
  const canvas = await mount({}, [TABLE]);
  const { view } = canvas._editor;
  const pos = spot(canvas, "b1").to;
  view.posAtCoords = () => ({ pos, inside: pos });
  const event = new window.Event("drop", { bubbles: true, cancelable: true });
  Object.defineProperty(event, "dataTransfer", { value: { files: [], getData: (kind) => (kind === "text/plain" ? "Tea\nCake" : "") } });
  view.dom.dispatchEvent(event);
  await tick();
  assert.ok(texts(canvas).includes("b1Tea\nCake"), JSON.stringify(texts(canvas)));
  assert.deepEqual(widths(canvas), [[3, 3, 3, 3]]);
});

/** A letter as a browser types it: in the page, for the editor to read back. */
async function typeOnPage(editor, cell, letter) {
  const { node, offset } = editor.view.domAtPos(cell.to);
  const text = node.nodeType === 3 ? node : node.childNodes[offset - 1];
  text.data += letter;
  await tick(50);
}
const BREAK = "one\ntwo";
test("a letter typed in a cell with a line break goes in, and the break stays", async () => {
  for (const table of [{ ...TABLE, rows: [[words(BREAK), words("a  b"), words("c")]] }, { ...TABLE, head: [BREAK, "Port", "Year"].map(words) }]) {
    const canvas = await mount({}, [table]);
    assert.deepEqual(canvas.recoverySnapshot().blocks[0].rows, table.rows, "unchanged when nobody edits it");
    await typeOnPage(canvas._editor, spot(canvas, BREAK), "x");
    assert.equal(canvas.querySelector("[data-bp-text-boundary]"), null, "the letter is not refused");
    assert.ok(texts(canvas).includes(`${BREAK}x`), JSON.stringify(texts(canvas)));
    assert.match(JSON.stringify(canvas.recoverySnapshot().blocks), /one\\ntwox/);
    canvas.remove();
  }
});
test("the single Table editor: a letter in such a cell, lines pasted in a cell, and a refusal in words", async () => {
  await import("../index.js");
  const row = { kind: "array", cells: ["inline-array", "inline-array"] };
  const block = { id: "t", type: "table", shape: { v: 1, head: { state: "absent" }, rows: [row] }, head: null, rows: [[words(BREAK), words("a  b")]] };
  const host = document.createElement("bp-paper-editor");
  host.setAttribute("data-editor-mode", "table");
  host.block = block;
  const ops = [];
  host.addEventListener("bp-op", (event) => ops.push(event.detail));
  document.body.append(host);
  await tick(30);
  assert.equal(host.hasPendingChanges(), false, "nothing to save when nobody edits it");
  assert.deepEqual(texts(host), [BREAK, "a  b"]);
  await typeOnPage(host._editor, spot(host, BREAK), "x");
  assert.deepEqual(texts(host), [`${BREAK}x`, "a  b"]);
  select(host, spot(host, "a  b").to);
  paste(host, "", "Tea\nCake");
  assert.deepEqual(texts(host), [`${BREAK}x`, "a  bTea\nCake"]);
  host.flushPendingChanges();
  assert.match(JSON.stringify(ops), /one\\ntwox[^]*a  bTea\\nCake/);
  const before = doc(host);
  paste(host, ...HOLDS_NOT["a divider"]);
  assert.ok(doc(host).eq(before));
  assert.notEqual(host.querySelector("[data-table-edit-status]").textContent, "", "it says so");
  host.remove();
});
await run(cases);
