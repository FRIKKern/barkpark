// __row_moved_focus.test.mjs — task-7fbf731712a3ab96: after B puts a row in
// front of the row A is typing in, A's caret stays in A's row, and A's next
// key edits A's row, not B's.
//
// The page matches elements by id. A row's text input was named by its
// row's index (`f-doc-rows-0-row-note`), so when B put r0 in front of A's
// r1, the patch moved A's focused input, with A's words, into B's new row at
// index 0. Then the push (`bp:form-remote-values`: index 0 was A's words, is
// now B's) set B's words under A's caret, and A's X went into B's row.
//
// The input id now names the row's key (CompositeField `row_leaf_id/2`), so
// the focused input moves with its row. And a row string's push names its
// row (`key`): bp-array-focus.js `takeFocused` sets only the input of that
// row, also when it reads the push before the patch that moves the rows
// (a form LiveView holds while A's post is in flight).
//
// This test patches the form with the morphdom LiveView ships, under
// LiveView's rules: elements are matched by id, the focused input keeps its
// value and takes the other attributes, and the focus is put back after the
// patch (phoenix_live_view.js `DOMPatch`, `DOM.restoreFocus`). The field
// code is the REAL priv/static/assets/bp-array-focus.js. The rows are drawn
// as the Studio draws them (RowMovedFocusTest pins the server's ids).
//
// Run: node ../paper-editor-host-tests/__row_moved_focus.test.mjs
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { JSDOM } from "./jsdom.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ASSETS = path.join(__dirname, "../../priv/static/assets");
const read = (name) => fs.readFileSync(path.join(ASSETS, name), "utf8");
const LIVE_VIEW_SRC = read("phoenix_live_view.js");
const PHOENIX_SRC = read("phoenix.js");
const FOCUS_SRC = read("bp-array-focus.js");

let failures = 0;
function check(name, fn) {
  try {
    fn();
    console.log(`PASS  ${name}`);
  } catch (e) {
    failures++;
    console.log(`FAIL  ${name}`);
    console.log(`      ${e.message}`);
  }
}

// An input id by the row's key (as drawn now) or by its index (before).
const idOf = (ids, key, i) => (ids === "key" ? `f-doc-rows-k${key}-row-note` : `f-doc-rows-${i}-row-note`);

// One row as the Studio draws it: the row names its key, its details is
// keyed (`item_row_id`), its inputs are named by the index.
const row = (ids, [key, note], i) =>
  `<li class="bp-array-row bp-array-row-item" data-row-index="${i}" data-row-key="${key}">` +
  `<details class="bp-array-item" id="bp-item-rowsdoc-rows-k-${key}" open><summary>Row</summary>` +
  `<div class="bp-object-form" data-object-key="${key}">` +
  `<input type="hidden" name="doc[rows][${i}]._type" value="row">` +
  `<input type="hidden" name="doc[rows][${i}]._key" value="${key}">` +
  `<label for="${idOf(ids, key, i)}">Note</label>` +
  `<input type="text" id="${idOf(ids, key, i)}" name="doc[rows][${i}].note" value="${note}">` +
  `</div></details></li>`;

const form = (ids, rows) =>
  `<div id="pane-form-holder"><form id="editor-form"><input type="hidden" name="_bp_seen" value="{}">` +
  `<input type="text" id="f-title" name="doc[title]" value="T0">` +
  `<ol class="bp-array-rows">${rows.map((r, i) => row(ids, r, i)).join("")}</ol></form></div>`;

function page(ids, rows) {
  const dom = new JSDOM(`<!doctype html><html><body>${form(ids, rows)}</body></html>`, {
    runScripts: "outside-only",
    url: "http://localhost/",
    pretendToBeVisual: true,
  });
  const { window } = dom;
  const { document } = window;
  window.eval(PHOENIX_SRC);
  const instrumented = LIVE_VIEW_SRC.replace(",ot=dn;", ",ot=dn;window.__bpShippedMorphdom=ot;");
  assert.notEqual(instrumented, LIVE_VIEW_SRC, "the shipped LiveView bundle exposes its vendored morphdom in this test");
  window.eval(instrumented);
  const morphdom = window.__bpShippedMorphdom;
  window.eval(FOCUS_SRC);

  const patch = (next) => {
    const focused = document.activeElement;
    const to = document.createElement("div");
    to.innerHTML = next;
    morphdom(document.getElementById("pane-form-holder"), to.firstChild, {
      getNodeKey: (node) => node.id,
      onBeforeElUpdated: (fromEl, toEl) => {
        const formInput = /^(INPUT|TEXTAREA|SELECT)$/.test(fromEl.tagName);
        if (focused && fromEl.isSameNode(focused) && formInput && fromEl.type !== "hidden") {
          for (const { name, value } of [...toEl.attributes]) if (name !== "value") fromEl.setAttribute(name, value);
          return false;
        }
        return true;
      },
    });
    // DOM.restoreFocus: a moved input lost the focus; it gets it back.
    if (focused && focused.isConnected && document.activeElement !== focused) focused.focus();
  };
  const push = (values) =>
    window.dispatchEvent(new window.CustomEvent("phx:bp:form-remote-values", { detail: { values } }));
  // A's next key, as the browser types it into the focused input.
  const type = (text) => {
    const el = document.activeElement;
    el.value = el.value + text;
    el.dispatchEvent(new window.Event("input", { bubbles: true }));
  };
  // The post as LiveView reads the form.
  const posted = () => Object.fromEntries(new window.FormData(document.getElementById("editor-form")));
  const input = (key) => document.querySelector(`li[data-row-key="${key}"] input[name$=".note"]`);
  return { window, document, patch, push, type, posted, input };
}

// B's insert, as the server pushes it: the place A's row sat at was A's
// words and is now B's.
const inserted = (withKey) => ({
  "doc[rows][0].note": withKey ? { value: "n0", was: "n1", key: "r0" } : { value: "n0", was: "n1" },
});

check("the harness shows the defect with ids by index: A's input goes into B's row", () => {
  const p = page("index", [["r1", "n1"]]);
  p.input("r1").focus();
  p.patch(form("index", [["r0", "n0"], ["r1", "n1"]]));
  assert.equal(p.document.activeElement, p.input("r0"), "the focused input, by its index id, went into B's row");
});

check("ids by key: the focused input moves with A's row, and A's key edits A's row", () => {
  const p = page("key", [["r1", "n1"]]);
  const a = p.input("r1");
  a.focus();
  a.setSelectionRange(2, 2);
  p.patch(form("key", [["r0", "n0"], ["r1", "n1"]]));
  p.push(inserted(true));
  assert.equal(p.document.activeElement, a, "the caret stays in A's row");
  assert.equal(a.name, "doc[rows][1].note");
  p.type("X");
  const post = p.posted();
  assert.equal(post["doc[rows][1].note"], "n1X", "A's key lands in A's row");
  assert.equal(post["doc[rows][1]._key"], "r1");
  assert.equal(post["doc[rows][0].note"], "n0", "B's row is unchanged");
  assert.equal(post["doc[rows][0]._key"], "r0");
});

check("the push read before the patch (a form held while A's post is out): A's input keeps A's words", () => {
  const p = page("key", [["r1", "n1"]]);
  const a = p.input("r1");
  a.focus();
  p.push(inserted(true));
  assert.equal(a.value, "n1", "B's row's words were set in A's row's input");
  p.patch(form("key", [["r0", "n0"], ["r1", "n1"]]));
  p.type("X");
  const post = p.posted();
  assert.equal(post["doc[rows][1].note"], "n1X");
  assert.equal(post["doc[rows][0].note"], "n0");
});

check("a push for the focused row's own key is taken, as before", () => {
  const p = page("key", [["r1", "n1"]]);
  const a = p.input("r1");
  a.focus();
  p.push({ "doc[rows][0].note": { value: "n1 B", was: "n1", key: "r1" } });
  assert.equal(a.value, "n1 B");
});

check("a push that names no row (a top-level field, a string row) is taken by name, as before", () => {
  const p = page("key", [["r1", "n1"]]);
  const a = p.input("r1");
  a.focus();
  p.push(inserted(false));
  assert.equal(a.value, "n0");
  const title = p.document.querySelector('[name="doc[title]"]');
  title.focus();
  p.push({ "doc[title]": { value: "T1", was: "T0" } });
  assert.equal(title.value, "T1");
});

// A row inside a row (task-7248f171e93b95db, #31279 review): the push names
// the innermost row, and `rowKey` reads the closest one, so a push for B's
// item never lands in A's item of the same section.
const nested = (items) =>
  `<div id="pane-form-holder"><form id="editor-form"><input type="hidden" name="_bp_seen" value="{}">` +
  `<ol class="bp-array-rows"><li class="bp-array-row" data-row-index="0" data-row-key="s1">` +
  `<input type="hidden" name="doc[sections][0]._key" value="s1"><ol class="bp-array-rows">` +
  items
    .map(
      ([key, label], i) =>
        `<li class="bp-array-row" data-row-index="${i}" data-row-key="${key}">` +
        `<input type="hidden" name="doc[sections][0].items[${i}]._key" value="${key}">` +
        `<input type="text" id="f-label-k${key}" name="doc[sections][0].items[${i}].label" value="${label}"></li>`,
    )
    .join("") +
  `</ol></li></ol></form></div>`;

check("a row inside a row: a push naming another item is not set in A's focused item", () => {
  const p = page("key", [["r1", "n1"]]);
  p.patch(nested([["i1", "l1"]]));
  const a = p.document.getElementById("f-label-ki1");
  a.focus();
  p.push({ "doc[sections][0].items[0].label": { value: "l0", was: "l1", key: "i0" } });
  assert.equal(a.value, "l1", "B's item's words were set in A's item's input");
  p.push({ "doc[sections][0].items[0].label": { value: "l1 B", was: "l1", key: "i1" } });
  assert.equal(a.value, "l1 B", "a push for A's own item is taken");
});

if (failures) {
  console.log(`\n${failures} failure(s)`);
  process.exit(1);
}
console.log("\nall passed");
