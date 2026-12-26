// __table_buttons_here_mounted.test.mjs — the table's row and column buttons act where the caret is, in a
// mounted canvas: what is stored, what is said, where the caret is, and one undo.
// The grid alone, for every merge and caret: __table_lines.test.mjs.
// Run: node src/canvas/__table_buttons_here_mounted.test.mjs   (or: npm test)
import assert from "node:assert/strict";
import { GapCursor } from "@tiptap/pm/gapcursor";
import { mount, paragraph, press, run, tick, type, words } from "./__mounted_canvas.mjs";
import { docToBlocks } from "./run-convert.js";

const row = (...cells) => cells.map(words);
const fruit = (extra = {}) => ({
  id: "t-1", type: "table", head: row("Fruit", "Price", "Shop"),
  rows: [row("pear", "4", "north"), row("plum", "7", "south"), row("fig", "9", "west")], ...extra,
});
const button = (canvas, title) => canvas.querySelector(`button[title="${title}"]`);
const block = (canvas) => docToBlocks(canvas._editor.getJSON()).find((each) => each.type === "table");
const text = (cell) => (Array.isArray(cell) ? cell : cell.content).map((each) => each.value ?? text(each.content ?? each.children ?? [])).join("");
const grid = (canvas) => block(canvas).rows.map((cells) => cells.map(text).join("|"));
const said = (canvas) => canvas.querySelector("[data-bp-paste-notice]")?.textContent ?? null;
const readOut = (canvas) => canvas.querySelector("[data-bp-paste-status]")?.textContent ?? "";

/** The position just inside the visible cell whose words are `word`, or the n-th empty one. */
function inCell(canvas, word) {
  let found = null;
  canvas._editor.state.doc.descendants((node, pos) => {
    if (found == null && /^bpTable(Header)?Cell$/.test(node.type.name) && node.textContent === word) found = pos + 1;
  });
  assert.notEqual(found, null, `a cell with ${JSON.stringify(word)}`);
  return found;
}
/** Puts the caret, or a selection from one cell to another, where an author would. */
function put(canvas, word, to = word, offset = 0) {
  canvas._editor.view.focus();
  canvas._editor.commands.setTextSelection({ from: inCell(canvas, word) + offset, to: inCell(canvas, to) + offset });
}
/** Selects the whole cell that holds `word`, or its row (`up` = 1). */
function selectCell(canvas, word, up = 0) {
  canvas._editor.view.focus();
  const $in = canvas._editor.state.doc.resolve(inCell(canvas, word));
  canvas._editor.commands.setNodeSelection($in.before($in.depth - up));
}
/** Four rows, with an inline object in row 2 beside "7". */
const CHIP = { type: "chip", text: "ripe" };
const withChip = () => fruit({ rows: [row("pear", "4", "north"), [words("plum"), [...words("7"), CHIP], words("south")], row("fig", "9", "west"), row("lime", "2", "east")] });
const PRESSES = [["Remove row", "removeRow"], ["Remove column", "removeCol"], ["Add row", "addRow"], ["Add column", "addCol"]];
const caretCell = (canvas) => canvas._editor.state.selection.$from.parent.textContent;
async function open(table, ...around) {
  return mount({}, [paragraph("p-1", "Before"), table, ...around]);
}

await run([
  ["1. the buttons act on the caret's row and column, and undo brings it back in one step", async () => {
    const canvas = await open(fruit());
    for (const [title, want, caret] of [
      ["Remove row", ["pear|4|north", "fig|9|west"], "9"],
      ["Remove column", ["pear|north", "plum|south", "fig|west"], "south"],
      ["Add row", ["pear|4|north", "plum|7|south", "||", "fig|9|west"], "7"],
      ["Add column", ["pear|4||north", "plum|7||south", "fig|9||west"], "7"],
    ]) {
      put(canvas, "7", "7", 1);
      const before = [block(canvas), canvas._editor.state.selection.from];
      button(canvas, title).click();
      assert.deepEqual(grid(canvas), want, title);
      assert.equal(caretCell(canvas), caret, `${title}: the caret`);
      canvas._editor.commands.undo();
      assert.deepEqual([block(canvas), canvas._editor.state.selection.from], before, `${title}: undone`);
    }
  }],

  ["7. undo after a press keeps the word typed just before it", async () => {
    const canvas = await open(fruit());
    put(canvas, "7", "7", 1);
    type(canvas, "5");
    button(canvas, "Remove row").click();
    canvas._editor.commands.undo();
    assert.deepEqual(grid(canvas), ["pear|4|north", "plum|75|south", "fig|9|west"]);
  }],

  ["2. the caret in another block: the last row and column, and the caret stays there", async () => {
    const canvas = await open(fruit());
    canvas._editor.view.focus();
    canvas._editor.commands.setTextSelection(3);
    button(canvas, "Remove row").click();
    button(canvas, "Remove column").click();
    assert.deepEqual(grid(canvas), ["pear|4", "plum|7"]);
    button(canvas, "Add row").click();
    button(canvas, "Add column").click();
    assert.deepEqual(grid(canvas), ["pear|4|", "plum|7|", "||"]);
    assert.equal(caretCell(canvas), "Before");
  }],

  ["2. a table first on a page nobody has written in yet: at the end, press after press", async () => {
    const canvas = await mount({}, [fruit()]);
    button(canvas, "Add row").click();
    await tick(20);
    button(canvas, "Add row").click();
    assert.deepEqual(grid(canvas), ["pear|4|north", "plum|7|south", "fig|9|west", "||", "||"]);
  }],

  ["2. Tab in the last cell still adds the row at the end", async () => {
    const canvas = await open(fruit());
    put(canvas, "west");
    canvas._editor.view.dom.dispatchEvent(new window.KeyboardEvent("keydown", { key: "Tab", code: "Tab", keyCode: 9, bubbles: true, cancelable: true }));
    assert.deepEqual(grid(canvas), ["pear|4|north", "plum|7|south", "fig|9|west", "||"]);
  }],

  ["3. the header row: a new first row, and - row says which button to press", async () => {
    const canvas = await open(fruit());
    put(canvas, "Price");
    button(canvas, "Remove row").click();
    assert.match(said(canvas), /header row/);
    assert.equal(readOut(canvas), said(canvas), "a screen reader hears the same");
    assert.equal(block(canvas).rows.length, 3);
    button(canvas, "Add row").click();
    assert.equal(said(canvas), null, "the sentence goes when the author goes on");
    assert.deepEqual(grid(canvas), ["||", "pear|4|north", "plum|7|south", "fig|9|west"]);
    button(canvas, "Remove column").click();
    assert.deepEqual(block(canvas).head.map(text), ["Fruit", "Shop"]);
  }],

  ["4. merged cells: words move to what is left, and a caret in one is pointed to split", async () => {
    const tall = () => fruit({ rows: [row("pear", "4", "north"), [[], words("7"), words("south")], row("fig", "9", "west")], spans: [{ row: 0, col: 0, colspan: 1, rowspan: 2 }] });
    const canvas = await open(tall());
    put(canvas, "4");
    const before = block(canvas);
    button(canvas, "Remove row").click();
    assert.deepEqual(grid(canvas), ["pear|7|south", "fig|9|west"]);
    assert.equal(block(canvas).spans?.length ?? 0, 0);
    canvas._editor.commands.undo();
    assert.deepEqual(block(canvas), before, "undo brings the merged cell back");
    put(canvas, "pear");
    button(canvas, "Remove row").click();
    assert.match(said(canvas), /split/);
    assert.deepEqual(block(canvas), before);
    put(canvas, "4");
    button(canvas, "Add row").click();
    assert.deepEqual(block(canvas).spans, [{ row: 0, col: 0, colspan: 1, rowspan: 3 }]);
  }],

  ["5. more than one row or column selected: a sentence, and new ones after the last", async () => {
    const canvas = await open(fruit());
    put(canvas, "4", "7");
    button(canvas, "Remove row").click();
    assert.match(said(canvas), /More than one row/);
    button(canvas, "Add row").click();
    assert.deepEqual(grid(canvas), ["pear|4|north", "plum|7|south", "||", "fig|9|west"]);
    put(canvas, "pear", "4");
    button(canvas, "Remove column").click();
    assert.match(said(canvas), /More than one column/);
    canvas._editor.commands.selectAll();
    button(canvas, "Remove row").click();
    assert.match(said(canvas), /More than one row/);
    assert.equal(block(canvas).rows.length, 4);
  }],

  ["6. the only body row and the only column: the buttons are off", async () => {
    const canvas = await open(fruit({ head: row("Fruit"), rows: [row("pear")] }));
    assert.equal(button(canvas, "Remove row").disabled, true);
    assert.equal(button(canvas, "Remove column").disabled, true);
    const wide = await open(fruit({ head: undefined, rows: [[words("pear"), [], []], row("plum", "7", "south")], spans: [{ row: 0, col: 0, colspan: 3, rowspan: 1 }] }));
    assert.equal(button(wide, "Remove column").disabled, false, "a first row merged across is not one column");
  }],

  ["marks, widths, column types and alignment follow their column; the header column goes by place", async () => {
    const table = fruit({
      headCol: true, cols: [{ width: 120 }, { type: "num", width: 80 }, { width: 200 }],
      rows: [row("pear", "4", "north"), [words("plum"), { content: [{ type: "strong", children: words("7") }], align: "right" }, words("south")], row("fig", "9", "west")],
    });
    const canvas = await open(table);
    const before = block(canvas);
    put(canvas, "plum");
    button(canvas, "Remove column").click();
    assert.deepEqual(block(canvas).cols, [{ type: "num", width: 80 }, { width: 200 }]);
    assert.equal(block(canvas).headCol, true);
    assert.deepEqual(block(canvas).rows[1][0], before.rows[1][1], "bold and right-aligned, as it was");
    assert.equal(canvas.querySelectorAll('th[scope="row"]').length, 3);
    assert.deepEqual([...canvas.querySelectorAll("col")].map((col) => col.style.width), ["80px", "200px"]);
    canvas._editor.commands.undo();
    assert.deepEqual(block(canvas), before);
    put(canvas, "pear");
    button(canvas, "Add column").click();
    assert.deepEqual(block(canvas).cols, [{ width: 120 }, {}, { type: "num", width: 80 }, { width: 200 }]);
  }],

  ["the host's table command follows the caret, and can() is false where a button says no", async () => {
    const canvas = await open(fruit());
    put(canvas, "Price");
    assert.equal(canvas.can("table", { action: "removeRow" }), false);
    put(canvas, "plum");
    assert.equal(canvas.run("table", { action: "removeRow" }), true);
    assert.deepEqual(grid(canvas), ["pear|4|north", "fig|9|west"]);
    assert.equal(canvas.run("table", { action: "removeCol" }), true);
    assert.deepEqual(grid(canvas), ["4|north", "9|west"]);
  }],

  ["1. an object selected in a cell counts as the caret there, for the buttons and the host's command", async () => {
    const canvas = await open(withChip());
    const wanted = [
      ["pear|4|north", "fig|9|west", "lime|2|east"],
      ["pear|north", "plum|south", "fig|west", "lime|east"],
      ["pear|4|north", "plum|7|south", "||", "fig|9|west", "lime|2|east"],
      ["pear|4||north", "plum|7||south", "fig|9||west", "lime|2||east"],
    ];
    const carets = ["9", "south", "7", "7"];
    for (const [i, [title, action]] of PRESSES.entries()) {
      for (const [how, act] of [["button", () => button(canvas, title).click()], ["run", () => assert.equal(canvas.run("table", { action }), true)]]) {
        put(canvas, "7", "7", 1);
        press(canvas, "ArrowRight", { keyCode: 39 });
        assert.equal(canvas._editor.state.selection.node?.attrs.node.text, "ripe", "the arrow key selects the object");
        const before = [block(canvas), canvas._editor.state.selection.toJSON()];
        act();
        assert.deepEqual(grid(canvas), wanted[i], `${title}, ${how}`);
        assert.equal(caretCell(canvas), carets[i], `${title}, ${how}: the caret`);
        canvas._editor.commands.undo();
        assert.deepEqual([block(canvas), canvas._editor.state.selection.toJSON()], before, `${title}, ${how}: undone, object and all`);
      }
    }
  }],

  ["1. a selected cell counts as being in it: body, header and merged", async () => {
    const canvas = await open(withChip());
    const before = block(canvas);
    for (const [title, want, caret] of [
      ["Remove row", ["pear|4|north", "fig|9|west", "lime|2|east"], "fig"],
      ["Remove column", ["4|north", "7|south", "9|west", "2|east"], "7"],
      ["Add row", ["pear|4|north", "plum|7|south", "||", "fig|9|west", "lime|2|east"], "plum"],
      ["Add column", ["pear||4|north", "plum||7|south", "fig||9|west", "lime||2|east"], "plum"],
    ]) {
      selectCell(canvas, "plum");
      button(canvas, title).click();
      assert.deepEqual(grid(canvas), want, title);
      assert.equal(caretCell(canvas), caret, `${title}: the caret`);
      canvas._editor.commands.undo();
      assert.deepEqual(block(canvas), before, `${title}: undone`);
    }
    selectCell(canvas, "plum");
    assert.equal(canvas.run("table", { action: "removeRow" }), true);
    assert.deepEqual(grid(canvas), ["pear|4|north", "fig|9|west", "lime|2|east"]);
    selectCell(canvas, "Price");
    assert.equal(canvas.can("table", { action: "removeRow" }), false);
    button(canvas, "Remove row").click();
    assert.match(said(canvas), /header row/);
    button(canvas, "Remove column").click();
    assert.deepEqual(block(canvas).head.map(text), ["Fruit", "Shop"]);

    const tall = await open(fruit({ rows: [row("pear", "4", "north"), [[], words("7"), words("south")], row("fig", "9", "west")], spans: [{ row: 0, col: 0, colspan: 1, rowspan: 2 }] }));
    const was = block(tall);
    selectCell(tall, "pear");
    button(tall, "Remove row").click();
    assert.match(said(tall), /split/);
    assert.deepEqual(block(tall), was);
    button(tall, "Add row").click();
    assert.deepEqual(grid(tall), ["pear|4|north", "|7|south", "||", "fig|9|west"]);
  }],

  ["2. the whole table, or a block beside it, selected: at the end", async () => {
    for (const which of ["table", "divider"]) {
      const canvas = await open(withChip(), { id: "d-1", type: "divider" });
      canvas._editor.view.focus();
      let at = null;
      canvas._editor.state.doc.forEach((node, pos) => { if (node.attrs.bpId === (which === "table" ? "t-1" : "d-1")) at = pos; });
      canvas._editor.commands.setNodeSelection(at);
      assert.ok(canvas._editor.state.selection.node, which);
      assert.equal(canvas.can("table", { action: "removeRow" }), false, `${which}: the host's command has no cell`);
      button(canvas, "Remove row").click();
      assert.deepEqual(grid(canvas), ["pear|4|north", "plum|7|south", "fig|9|west"], which);
    }
  }],

  ["a selected row is that row, and several columns", async () => {
    const canvas = await open(withChip());
    selectCell(canvas, "plum", 1);
    button(canvas, "Remove column").click();
    assert.match(said(canvas), /More than one column/);
    button(canvas, "Remove row").click();
    assert.deepEqual(grid(canvas), ["pear|4|north", "fig|9|west", "lime|2|east"]);
    assert.equal(caretCell(canvas), "fig");
  }],

  ["a selection that leaves the table: only the rows it covers, and no when they are several", async () => {
    const canvas = await open(withChip(), paragraph("p-2", "After"));
    const { doc } = canvas._editor.state;
    const all = grid(canvas);
    const over = (from, to) => { canvas._editor.view.focus(); canvas._editor.commands.setTextSelection({ from, to }); };
    over(inCell(canvas, "plum"), doc.content.size - 2);
    button(canvas, "Remove row").click();
    assert.match(said(canvas), /More than one row/);
    over(2, inCell(canvas, "plum"));
    button(canvas, "Remove row").click();
    assert.match(said(canvas), /More than one row/);
    assert.deepEqual(grid(canvas), all);
    over(inCell(canvas, "2"), doc.content.size - 2);
    button(canvas, "Remove row").click();
    assert.deepEqual(grid(canvas), all.slice(0, 3), "from the last row on: the last row");
  }],

  ["a gap cursor: beside the table at the end, and between its rows or cells a no", async () => {
    const canvas = await open(withChip());
    const all = grid(canvas);
    const { view } = canvas._editor;
    const gap = (pos) => { view.focus(); view.dispatch(view.state.tr.setSelection(new GapCursor(view.state.doc.resolve(pos)))); };
    const $in = view.state.doc.resolve(inCell(canvas, "plum"));
    for (const pos of [$in.before(), $in.before($in.depth - 1)]) {
      assert.equal(GapCursor.valid(view.state.doc.resolve(pos)), false, "the editor itself never puts one there");
      gap(pos);
      button(canvas, "Remove row").click();
      assert.match(said(canvas), /More than one row/);
      button(canvas, "Remove column").click();
      assert.match(said(canvas), /More than one column/);
      assert.deepEqual(grid(canvas), all);
    }
    gap($in.after($in.depth - 2));
    button(canvas, "Remove row").click();
    assert.deepEqual(grid(canvas), all.slice(0, 3));
  }],

  ["a page nobody has put the caret in: the host's command uses the resting caret, the buttons the end", async () => {
    const canvas = await mount({}, [fruit({ head: undefined })]);
    assert.equal(caretCell(canvas), "pear", "the resting caret");
    button(canvas, "Remove row").click();
    assert.deepEqual(grid(canvas), ["pear|4|north", "plum|7|south"]);
    const other = await mount({}, [fruit({ head: undefined })]);
    assert.equal(other.run("table", { action: "removeRow" }), true);
    assert.deepEqual(grid(other), ["plum|7|south", "fig|9|west"]);
  }],
]);
