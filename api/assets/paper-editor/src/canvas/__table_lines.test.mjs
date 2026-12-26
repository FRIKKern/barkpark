// __table_lines.test.mjs — which row or column the table's buttons act on, pure Node: the grid
// only, no canvas. The same presses in a mounted canvas: __table_buttons_here_mounted.test.mjs.
// Run: node src/canvas/__table_lines.test.mjs   (or: npm test)
import assert from "node:assert/strict";
import { areaBetween, changeLine, columnListAfter, coverMap, gridToVisible, visibleToGrid } from "./table-grid.js";

let failures = 0;
let ran = 0;
function check(name, fn) { ran++; try { fn(); console.log(`PASS  ${name}`); } catch (e) { failures++; console.log(`FAIL  ${name}`); console.log(`      ${e.message}`); } }

// Made-up words, one per cell: the column's letter and the row's number. "" is an empty cell.
const plain = (rows, cols, head = true) => ({
  head: head ? Array.from({ length: cols }, (_, c) => "ABCDE"[c]) : null,
  rows: Array.from({ length: rows }, (_, r) => Array.from({ length: cols }, (_, c) => "abcde"[c] + (r + 1))),
  spans: [],
});
const merged = (grid, row, col, rowspan, colspan) => {
  for (let r = row; r < row + rowspan; r++) for (let c = col; c < col + colspan; c++) if (r !== row || c !== col) grid.rows[r][c] = "";
  grid.spans.push({ row, col, colspan, rowspan });
  return grid;
};
const at = (r, c) => ({ r, c });
const press = (grid, name, a, b = a) => changeLine(grid, name, a && areaBetween(grid, a, b), a || null, () => "");
const words = (grid) => [...(grid.head || []), ...grid.rows.flat()].filter(Boolean).sort();
const column = (grid, c) => grid.rows.map((row) => row[c]);

check("1. - row takes the caret's row, and the caret goes to the row that came up", () => {
  const g = plain(10, 2);
  assert.deepEqual(press(g, "removeRow", at(1, 1)), { line: 1, caret: at(1, 1) });
  assert.deepEqual(column(g, 0), ["a1", "a3", "a4", "a5", "a6", "a7", "a8", "a9", "a10"]);
});
check("1. - row in the last row leaves the caret in the new last row", () => {
  const g = plain(3, 2);
  assert.deepEqual(press(g, "removeRow", at(2, 0)).caret, at(1, 0));
  assert.deepEqual(column(g, 0), ["a1", "a2"]);
});
check("1. - col takes the caret's column, header and all", () => {
  const g = plain(2, 3);
  assert.deepEqual(press(g, "removeCol", at(1, 0)), { line: 0, caret: at(1, 0) });
  assert.deepEqual([g.head, ...g.rows], [["B", "C"], ["b1", "c1"], ["b2", "c2"]]);
  assert.deepEqual(press(g, "removeCol", at(0, 1)).caret, at(0, 0));
});
check("1. + row goes right below and + col right to the right; the caret stays", () => {
  const g = plain(3, 3);
  assert.deepEqual(press(g, "addRow", at(0, 1)), { line: 1, caret: at(0, 1) });
  assert.deepEqual(g.rows.map((r) => r.join("")), ["a1b1c1", "", "a2b2c2", "a3b3c3"]);
  assert.deepEqual(press(g, "addCol", at(0, 1)), { line: 2, caret: at(0, 1) });
  assert.deepEqual(g.head, ["A", "B", "", "C"]);
  assert.deepEqual(g.rows[0], ["a1", "b1", "", "c1"]);
});

check("2. no caret in the table: the last row and column, and new ones at the end", () => {
  const g = plain(3, 2);
  assert.deepEqual(press(g, "removeRow", null), { line: 2, caret: null });
  assert.deepEqual(press(g, "removeCol", null), { line: 1, caret: null });
  press(g, "addRow", null); press(g, "addCol", null);
  assert.deepEqual([g.head, ...g.rows], [["A", ""], ["a1", ""], ["a2", ""], ["", ""]]);
});
check("2. a caret nobody has placed: the end, and the caret goes there", () => {
  const g = plain(2, 2);
  assert.deepEqual(changeLine(g, "addRow", null, at(-1, 0), () => ""), { line: 2, caret: at(2, 0) });
  assert.deepEqual(changeLine(g, "removeCol", null, at(-1, 0), () => ""), { line: 1, caret: at(-1, 0) });
});

check("3. in the header row: + row is a new first row, - row says no, columns as elsewhere", () => {
  const g = plain(2, 2);
  assert.deepEqual(press(g, "removeRow", at(-1, 1)), { refused: "headRow" });
  assert.deepEqual(press(g, "addRow", at(-1, 1)), { line: 0, caret: at(-1, 1) });
  assert.deepEqual(column(g, 0), ["", "a1", "a2"]);
  press(g, "removeCol", at(-1, 0));
  assert.deepEqual(g.head, ["B"]);
  press(g, "addCol", at(-1, 0));
  assert.deepEqual(g.head, ["B", ""]);
});

check("4. a merged cell that reaches into the removed row or column gets one smaller and keeps its words", () => {
  const g = merged(plain(3, 3), 0, 0, 3, 1);
  press(g, "removeRow", at(1, 1));
  assert.deepEqual(g.spans, [{ row: 0, col: 0, colspan: 1, rowspan: 2 }]);
  assert.deepEqual(g.rows, [["a1", "b1", "c1"], ["", "b3", "c3"]]);
  const h = merged(plain(2, 3), 0, 0, 1, 3);
  press(h, "removeCol", at(1, 1));
  assert.deepEqual(h.spans, [{ row: 0, col: 0, colspan: 2, rowspan: 1 }]);
  assert.deepEqual(h.rows, [["a1", ""], ["a2", "c2"]]);
});
check("4. a merged cell that starts in the removed row or column: its words move to what is left", () => {
  const g = merged(plain(3, 3), 0, 0, 2, 2);
  press(g, "removeRow", at(0, 2));
  assert.deepEqual(g.rows, [["a1", "", "c2"], ["a3", "b3", "c3"]]);
  assert.deepEqual(g.spans, [{ row: 0, col: 0, colspan: 2, rowspan: 1 }]);
  const h = merged(plain(3, 3), 0, 0, 2, 2);
  press(h, "removeCol", at(2, 0));
  assert.deepEqual(h.rows, [["a1", "c1"], ["", "c2"], ["b3", "c3"]]);
  assert.deepEqual(h.spans, [{ row: 0, col: 0, colspan: 1, rowspan: 2 }]);
});
check("4. a merged cell wholly in the removed row goes with it, and the ones below move up", () => {
  const g = merged(merged(plain(3, 3), 0, 0, 1, 2), 1, 1, 2, 1);
  press(g, "removeRow", at(0, 2));
  assert.deepEqual(g.rows, [["a2", "b2", "c2"], ["a3", "", "c3"]]);
  assert.deepEqual(g.spans, [{ row: 0, col: 1, colspan: 1, rowspan: 2 }]);
});
check("4. a new row or column inside a merged cell makes it one bigger", () => {
  const g = merged(plain(2, 2), 0, 0, 2, 1);
  press(g, "addRow", at(0, 1));
  assert.deepEqual(g.spans, [{ row: 0, col: 0, colspan: 1, rowspan: 3 }]);
  assert.deepEqual(g.rows, [["a1", "b1"], ["", ""], ["", "b2"]]);
  const h = merged(plain(2, 2), 0, 0, 1, 2);
  press(h, "addCol", at(1, 0));
  assert.deepEqual(h.spans, [{ row: 0, col: 0, colspan: 3, rowspan: 1 }]);
  assert.deepEqual(h.rows, [["a1", "", ""], ["a2", "", "b2"]]);
});
check("4. the caret in a merged cell: taking out says no, adding goes after it", () => {
  const g = () => merged(plain(3, 3), 0, 0, 2, 2);
  assert.deepEqual(press(g(), "removeRow", at(0, 0)), { refused: "mergedRows" });
  assert.deepEqual(press(g(), "removeCol", at(0, 0)), { refused: "mergedCols" });
  const below = g(); press(below, "addRow", at(0, 0));
  assert.deepEqual(column(below, 2), ["c1", "c2", "", "c3"]);
  assert.deepEqual(below.spans, [{ row: 0, col: 0, colspan: 2, rowspan: 2 }]);
  const right = g(); press(right, "addCol", at(0, 0));
  assert.deepEqual(right.head, ["A", "B", "", "C"]);
  assert.deepEqual(right.spans, [{ row: 0, col: 0, colspan: 2, rowspan: 2 }]);
  const wide = merged(plain(2, 3), 0, 0, 1, 2);
  assert.equal(press(wide, "removeRow", at(0, 0)).line, 0, "a cell merged across columns has one row");
});
check("4. a column whose removal leaves a row with no cell of its own says no", () => {
  const g = merged(plain(2, 2), 0, 0, 2, 1);
  const before = structuredClone(g);
  assert.deepEqual(press(g, "removeCol", at(0, 1)), { refused: "onlyMerged" });
  assert.deepEqual(g, before);
});

check("5. more than one row or column selected: taking out says no, adding goes after the last", () => {
  const g = plain(4, 3);
  assert.deepEqual(press(g, "removeRow", at(0, 1), at(2, 1)), { refused: "severalRows" });
  assert.deepEqual(press(g, "removeRow", at(-1, 0), at(0, 0)), { refused: "severalRows" });
  assert.deepEqual(press(g, "removeCol", at(1, 2), at(1, 0)), { refused: "severalCols" });
  assert.deepEqual(g, plain(4, 3), "nothing changed");
  assert.equal(press(g, "addRow", at(2, 1), at(0, 1)).line, 3);
  assert.equal(press(g, "addCol", at(1, 1), at(1, 0)).line, 2);
  const one = plain(3, 3);
  assert.equal(press(one, "removeRow", at(1, 0), at(1, 2)).line, 1, "several cells of one row");
  assert.equal(press(one, "removeCol", at(0, 1), at(1, 1)).line, 1, "several cells of one column");
});

check("6. the only body row and the only column stay", () => {
  const g = plain(1, 1);
  for (const where of [null, at(0, 0), at(-1, 0)]) for (const name of ["removeRow", "removeCol"]) {
    assert.deepEqual(press(g, name, where), { refused: "last" });
  }
  assert.deepEqual(g, plain(1, 1));
});

check("a list kept per column follows its column; a short one is left alone past its end", () => {
  assert.deepEqual(columnListAfter([220, null, 90], "removeCol", 0), [null, 90]);
  assert.deepEqual(columnListAfter([220, 90], "addCol", 1, null), [220, null, 90]);
  assert.deepEqual(columnListAfter([220], "addCol", 2, null), [220]);
  assert.deepEqual(columnListAfter([220], "removeCol", 1), [220]);
  assert.equal(columnListAfter(null, "removeCol", 0), null);
});

// Every way to merge up to two rectangles in a 3 x 3 body, every caret, every button.
check("every merge, caret and button: only the removed row's or column's own words go, and every row keeps a cell", () => {
  const boxes = [];
  for (let r = 0; r < 3; r++) for (let c = 0; c < 3; c++) for (let h = 1; r + h <= 3; h++) for (let w = 1; c + w <= 3; w++) if (h * w > 1) boxes.push([r, c, h, w]);
  const apart = ([r, c, h, w], [r2, c2, h2, w2]) => r + h <= r2 || r2 + h2 <= r || c + w <= c2 || c2 + w2 <= c;
  const sets = [[], ...boxes.map((b) => [b])];
  boxes.forEach((a, i) => boxes.slice(i + 1).forEach((b) => { if (apart(a, b)) sets.push([a, b]); }));
  let presses = 0;
  for (const head of [true, false]) for (const set of sets) {
    const start = () => set.reduce((g, box) => merged(g, ...box), plain(3, 3, head));
    const covered = coverMap(start().spans);
    // A table with a row that is merged away whole is not one the buttons made; its spare cell is the canvas's.
    if (start().rows.some((row, r) => row.every((_, c) => covered.has(r + "," + c)))) continue;
    for (let r = head ? -1 : 0; r < 3; r++) for (let c = 0; c < 3; c++) {
      if (covered.has(r + "," + c)) continue;
      for (const name of ["addRow", "removeRow", "addCol", "removeCol"]) {
        const g = start();
        const was = words(g);
        const out = press(g, name, at(r, c));
        const where = `${JSON.stringify({ head, set, r, c, name })}`;
        presses++;
        if (out.refused) { assert.deepEqual(g, start(), where); continue; }
        let gone = [];
        if (name === "removeRow") gone = start().rows[r].filter((_, k) => !(start().spans.find((s) => s.row === r && s.col === k)?.rowspan > 1));
        if (name === "removeCol") gone = [...(head ? [start().head[c]] : []), ...start().rows.map((row) => row[c]).filter((_, k) => !(start().spans.find((s) => s.row === k && s.col === c)?.colspan > 1))];
        assert.deepEqual(words(g), was.filter((word) => !gone.includes(word)), where);
        assert.deepEqual([g.rows.length, g.rows[0].length], [3 + (name === "addRow") - (name === "removeRow"), 3 + (name === "addCol") - (name === "removeCol")], where);
        const now = coverMap(g.spans);
        for (const key of now.keys()) assert.equal(g.rows[key.split(",")[0]][key.split(",")[1]], "", `words under a merged cell: ${where}`);
        assert.ok(gridToVisible(g).every((row) => row.cells.length > 0), where);
        assert.ok(!now.has(out.caret.r + "," + out.caret.c), `the caret is in a cell that shows: ${where}`);
        assert.deepEqual(visibleToGrid(gridToVisible(g), () => ""), g, `the canvas and the stored grid agree: ${where}`);
      }
    }
  }
  assert.ok(presses > 3000, `${presses} presses`);
  console.log(`      ${presses} presses`);
});

if (failures || !ran) { console.log(`\n${failures} of ${ran} failing`); process.exit(1); }
console.log(`\nOK, ${ran} checks`);
