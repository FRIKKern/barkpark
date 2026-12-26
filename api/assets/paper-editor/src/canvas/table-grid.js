// table-grid.js — merged cells for the table block (Barkdown plan #24), one model for the canvas
// (table-node.js: transforms + merge/split chrome) and the diff (run-convert.js: block ⇄ node).
//
// STORAGE. The table block stays a rectangular grid — `head` (optional) and `rows`, every row the
// same width — so the strict editable grammar (table_editing.ex) and every positional action keep
// holding. A merge adds an entry to a sibling list on the block:
//
//   "spans": [{ "row": <body row index>, "col": <column>, "colspan": <n>, "rowspan": <m> }]
//
// and the positions a span covers keep a PLACEHOLDER cell (`[]`, an empty inline array) in `rows`.
// The reader skips covered positions and emits colspan/rowspan on the origin; BPML prints every
// cell and spells the span as attributes on the origin's <td>. Spans live in body rows only — the
// header row is never merged (Notion does not merge at all; a header that spans is a layout, not
// a table).
//
// CANVAS. ProseMirror holds only VISIBLE cells (covered positions have no node — that is how a
// browser table lays out), and each cell node carries `colspan` / `rowspan` attributes. This module
// converts between the two: the grid (rectangular rows + spans) and the visible rows.

export const PLACEHOLDER_CELL = [];

function int(v, min) {
  const n = Number(v);
  return Number.isInteger(n) && n >= min ? n : null;
}

// Spans as stored → validated, in-grid, sorted by (row, col); malformed or out-of-grid entries drop.
export function normalizeSpans(spans, nBodyRows, nCols) {
  if (!Array.isArray(spans)) return [];
  const out = [];
  const taken = new Set();
  for (const s of spans) {
    if (!s || typeof s !== "object") continue;
    const row = int(s.row, 0), col = int(s.col, 0);
    const colspan = int(s.colspan, 1) ?? 1, rowspan = int(s.rowspan, 1) ?? 1;
    if (row == null || col == null) continue;
    if (colspan === 1 && rowspan === 1) continue;
    if (row >= nBodyRows || col >= nCols) continue;
    const cs = Math.min(colspan, nCols - col), rs = Math.min(rowspan, nBodyRows - row);
    if (cs === 1 && rs === 1) continue;
    // Overlapping spans are not a grid: first one wins.
    let clash = false;
    for (let r = row; r < row + rs && !clash; r++) for (let c = col; c < col + cs; c++) if (taken.has(r + "," + c)) { clash = true; break; }
    if (clash) continue;
    for (let r = row; r < row + rs; r++) for (let c = col; c < col + cs; c++) taken.add(r + "," + c);
    out.push({ row, col, colspan: cs, rowspan: rs });
  }
  out.sort((a, b) => a.row - b.row || a.col - b.col);
  return out;
}

// Body position → the span that covers it without being its origin (null when the position is
// visible). Keyed "r,c".
export function coverMap(spans) {
  const m = new Map();
  for (const s of spans) {
    for (let r = s.row; r < s.row + s.rowspan; r++) {
      for (let c = s.col; c < s.col + s.colspan; c++) {
        if (r === s.row && c === s.col) continue;
        m.set(r + "," + c, s);
      }
    }
  }
  return m;
}

export function spanAt(spans, row, col) {
  return spans.find((s) => s.row === row && s.col === col) || null;
}

// A GRID: { head: cell[] | null, rows: cell[][], spans } with every row `width` cells; covered
// positions hold whatever the storage holds (a placeholder). `cell` is opaque here (a stored cell
// or a canvas descriptor).
//
// gridToVisible: the rows the canvas mounts — header row first (when head), then body rows with
// covered positions removed and colspan/rowspan on the origins.
export function gridToVisible(grid) {
  const spans = normalizeSpans(grid.spans, grid.rows.length, width(grid));
  const covered = coverMap(spans);
  const out = [];
  if (grid.head) out.push({ header: true, cells: grid.head.map((cell) => ({ cell, colspan: 1, rowspan: 1 })) });
  grid.rows.forEach((row, r) => {
    const cells = [];
    row.forEach((cell, c) => {
      if (covered.has(r + "," + c)) return;
      const s = spanAt(spans, r, c);
      cells.push({ cell, colspan: s ? s.colspan : 1, rowspan: s ? s.rowspan : 1 });
    });
    out.push({ header: false, cells });
  });
  return out;
}

// visibleToGrid: from the rows the canvas holds (header flag + visible cells with spans) back to the
// rectangular grid. `placeholder()` makes the stored cell for a covered position; `width` is the
// first row's span sum (a table always has at least one row).
export function visibleToGrid(visible, placeholder = () => PLACEHOLDER_CELL) {
  const headRow = visible.length && visible[0].header ? visible[0] : null;
  const bodyRows = visible.filter((r, i) => !(i === 0 && r.header));
  const spanSum = (row) => row.cells.reduce((n, c) => n + Math.max(1, c.colspan || 1), 0);
  let w = headRow ? spanSum(headRow) : bodyRows.length ? spanSum(bodyRows[0]) : 1;
  // A body row that is wider than the head (or the first row) widens the grid; ragged rows pad.
  for (const row of bodyRows) w = Math.max(w, spanSum(row));
  const spans = [];
  const covered = new Map(); // "r,c" → true, from rowspans above
  const rows = bodyRows.map((row, r) => {
    const cells = new Array(w).fill(null);
    let c = 0;
    for (const vc of row.cells) {
      while (c < w && covered.has(r + "," + c)) { cells[c] = placeholder(); c++; }
      if (c >= w) break; // more visible cells than the grid holds: drop the overflow
      const cs = Math.max(1, Math.min(vc.colspan || 1, w - c));
      const rs = Math.max(1, Math.min(vc.rowspan || 1, bodyRows.length - r));
      cells[c] = vc.cell;
      for (let k = 1; k < cs; k++) cells[c + k] = placeholder();
      if (cs > 1 || rs > 1) spans.push({ row: r, col: c, colspan: cs, rowspan: rs });
      for (let rr = r + 1; rr < r + rs; rr++) for (let cc = c; cc < c + cs; cc++) covered.set(rr + "," + cc, true);
      c += cs;
    }
    for (; c < w; c++) cells[c] = placeholder();
    return cells;
  });
  const head = headRow ? headRow.cells.map((vc) => vc.cell).concat(Array.from({ length: Math.max(0, w - headRow.cells.length) }, placeholder)) : null;
  return { head, rows, spans: normalizeSpans(spans, rows.length, w) };
}

export function width(grid) {
  if (grid.head && grid.head.length) return grid.head.length;
  return grid.rows.length ? grid.rows[0].length : 0;
}

// ── structural transforms on a grid (rectangular rows + spans) ─────────────────────────────────

// The spans after a row or column (`start`/`size`: "row"/"rowspan" or "col"/"colspan") is put in at
// `at`: one that starts there or later moves on, one it lands inside grows.
function spansOpened(spans, start, size, at) {
  return (spans || []).map((s) => {
    if (s[start] >= at) return { ...s, [start]: s[start] + 1 };
    return s[start] + s[size] > at ? { ...s, [size]: s[size] + 1 } : s;
  });
}
// ... and after the one at `at` is taken out: a later one moves back, one that held it shrinks.
function spansClosed(spans, start, size, at) {
  return (spans || []).map((s) => {
    if (s[start] > at) return { ...s, [start]: s[start] - 1 };
    return s[start] + s[size] > at ? { ...s, [size]: s[size] - 1 } : s;
  }).filter((s) => s[size] > 0);
}

export const gridTransforms = {
  // `at` is where the new row or column goes, or which one is taken out: the end when left out.
  addRow(grid, placeholder, at = grid.rows.length) {
    const w = width(grid) || 1;
    grid.rows.splice(at, 0, Array.from({ length: w }, placeholder));
    grid.spans = spansOpened(grid.spans, "row", "rowspan", at);
  },
  // Removes a body row; a span reaching it shrinks, and one that starts there and goes on keeps
  // its cell, one row down.
  removeRow(grid, at = grid.rows.length - 1) {
    if (grid.rows.length <= 1) return;
    for (const s of grid.spans || []) if (s.row === at && s.rowspan > 1) grid.rows[at + 1][s.col] = grid.rows[at][s.col];
    grid.rows.splice(at, 1);
    grid.spans = normalizeSpans(spansClosed(grid.spans, "row", "rowspan", at), grid.rows.length, width(grid));
  },
  addCol(grid, placeholder, at = width(grid)) {
    if (grid.head) grid.head.splice(at, 0, placeholder());
    grid.rows.forEach((row) => row.splice(at, 0, placeholder()));
    grid.spans = spansOpened(grid.spans, "col", "colspan", at);
  },
  // Removes a column; spans as in removeRow, one column to the right.
  removeCol(grid, at = width(grid) - 1) {
    const w = width(grid);
    if (w <= 1) return;
    for (const s of grid.spans || []) if (s.col === at && s.colspan > 1) grid.rows[s.row][at + 1] = grid.rows[s.row][at];
    if (grid.head) grid.head.splice(at, 1);
    grid.rows.forEach((row) => row.splice(at, 1));
    grid.spans = normalizeSpans(spansClosed(grid.spans, "col", "colspan", at), grid.rows.length, w - 1);
  },
  // Header on: the first body row becomes the head (its spans are split first — a head never spans).
  // Header off: the head becomes the first body row (span rows shift down by one).
  toggleHeader(grid, placeholder) {
    if (grid.head) {
      grid.rows.unshift(grid.head);
      grid.head = null;
      grid.spans = normalizeSpans((grid.spans || []).map((s) => ({ ...s, row: s.row + 1 })), grid.rows.length, width(grid));
    } else if (grid.rows.length > 1) {
      gridTransforms.splitRow(grid, 0, placeholder);
      grid.head = grid.rows.shift();
      grid.spans = normalizeSpans((grid.spans || []).map((s) => ({ ...s, row: s.row - 1 })), grid.rows.length, width(grid));
    }
  },
  // Merge the rectangle (r0,c0)–(r1,c1) of body rows into one cell: the origin keeps its content,
  // the others become placeholders (their text is appended to the origin by the caller if wanted).
  merge(grid, r0, c0, r1, c1) {
    const w = width(grid);
    const top = Math.min(r0, r1), left = Math.min(c0, c1), bottom = Math.max(r0, r1), right = Math.max(c0, c1);
    if (top < 0 || left < 0 || bottom >= grid.rows.length || right >= w) return false;
    // Widen the rectangle to swallow any span it touches, so the result is a grid.
    let changed = true;
    let T = top, L = left, B = bottom, R = right;
    while (changed) {
      changed = false;
      for (const s of grid.spans || []) {
        const sB = s.row + s.rowspan - 1, sR = s.col + s.colspan - 1;
        const touches = !(sB < T || s.row > B || sR < L || s.col > R);
        if (touches) {
          const nT = Math.min(T, s.row), nL = Math.min(L, s.col), nB = Math.max(B, sB), nR = Math.max(R, sR);
          if (nT !== T || nL !== L || nB !== B || nR !== R) { T = nT; L = nL; B = nB; R = nR; changed = true; }
        }
      }
    }
    if (T === B && L === R) return false;
    const rest = (grid.spans || []).filter((s) => s.row + s.rowspan - 1 < T || s.row > B || s.col + s.colspan - 1 < L || s.col > R);
    rest.push({ row: T, col: L, colspan: R - L + 1, rowspan: B - T + 1 });
    grid.spans = normalizeSpans(rest, grid.rows.length, w);
    return { row: T, col: L, colspan: R - L + 1, rowspan: B - T + 1 };
  },
  // Split the span whose origin or cover is at (r, c): covered positions become plain cells again
  // (they already hold placeholders).
  split(grid, r, c) {
    const spans = grid.spans || [];
    const covered = coverMap(spans);
    const s = spanAt(spans, r, c) || covered.get(r + "," + c) || null;
    if (!s) return false;
    grid.spans = spans.filter((x) => x !== s);
    return true;
  },
  splitRow(grid, r, _placeholder) {
    const spans = grid.spans || [];
    grid.spans = spans.filter((s) => !(s.row <= r && r <= s.row + s.rowspan - 1));
  },
};

// ── the row and column buttons: which row or column they act on ─────────────────────────────────

// The visible cell at or over body position (r, c). The head row is r = -1 and never merges.
export function originOf(grid, r, c) {
  const s = coverMap(normalizeSpans(grid.spans, grid.rows.length, width(grid))).get(r + "," + c);
  return s ? { r: s.row, c: s.col } : { r, c };
}

// From one cell to another: the rectangle between them, merged cells whole.
export function areaBetween(grid, a, b) {
  const spans = normalizeSpans(grid.spans, grid.rows.length, width(grid));
  const end = ({ r, c }) => { const s = spanAt(spans, r, c); return { r: r + (s ? s.rowspan : 1) - 1, c: c + (s ? s.colspan : 1) - 1 }; };
  const [x, y] = [end(a), end(b)];
  return {
    top: Math.min(a.r, b.r), left: Math.min(a.c, b.c), bottom: Math.max(x.r, y.r), right: Math.max(x.c, y.c),
    oneCell: a.r === b.r && a.c === b.c,
  };
}

// Why a button can't act on `area`, or null.
function refusal(grid, name, area) {
  if (name === "removeRow") {
    if (area.bottom > area.top) return area.oneCell ? "mergedRows" : "severalRows";
    if (area.top < 0) return "headRow";
  }
  if (name === "removeCol") {
    if (area.right > area.left) return area.oneCell ? "mergedCols" : "severalCols";
    // A row whose only cell of its own is in this column would be left with none.
    const spans = normalizeSpans(grid.spans, grid.rows.length, width(grid));
    const covered = coverMap(spans);
    const emptied = grid.rows.some((row, r) => {
      const own = row.map((_, c) => c).filter((c) => !covered.has(r + "," + c));
      return own.length === 1 && own[0] === area.left && !(spanAt(spans, r, area.left)?.colspan > 1);
    });
    if (emptied) return "onlyMerged";
  }
  return null;
}

// One press of addRow / removeRow / addCol / removeCol. `area` is what the caret or selection covers
// (areaBetween), null when it is not in the table: then the end. `caret` is the caret's own cell or null.
// Returns { refused } with the grid untouched ("last": the only row or column), or
// { line, caret }: the row or column put in or taken out, and the cell the caret belongs in now.
export function changeLine(grid, name, area, caret, placeholder) {
  const row = name === "addRow" || name === "removeRow";
  const adds = name === "addRow" || name === "addCol";
  const count = row ? grid.rows.length : width(grid);
  if (!adds && count <= 1) return { refused: "last" };
  const refused = area ? refusal(grid, name, area) : null;
  if (refused) return { refused };
  let line = adds ? count : count - 1;
  if (area && adds) line = (row ? area.bottom : area.right) + 1;
  else if (area) line = row ? area.top : area.left;
  if (adds) gridTransforms[name](grid, placeholder, line);
  else gridTransforms[name](grid, line);
  if (!caret) return { line, caret: null };
  // With the caret in the table a new row or column leaves it where it is.
  const near = adds && area ? (row ? caret.r : caret.c) : Math.min(line, count - (adds ? 0 : 2));
  return { line, caret: row ? originOf(grid, near, caret.c) : originOf(grid, caret.r, near) };
}

// A list with one entry per column (widths, column types), kept beside its columns.
export function columnListAfter(list, name, line, empty) {
  if (!Array.isArray(list) || line >= list.length) return list;
  const out = list.slice();
  if (name === "addCol") out.splice(line, 0, empty);
  else out.splice(line, 1);
  return out;
}
