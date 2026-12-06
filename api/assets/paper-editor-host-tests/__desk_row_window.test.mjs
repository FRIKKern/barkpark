// __desk_row_window.test.mjs: a long desk list's window in the browser
// (bp-desk-row-window.js, `Desk.RowWindow`, task-28da93746e6618e8).
//
//   - The rows in view are worked out from the spacers and the drawn rows'
//     pitch, and the pane is told (`rows-window`) only once the view is within
//     30 rows of an edge of the window, or outside it.
//   - The same rows asked for again from the same window are not asked twice;
//     other rows are asked at once, an answer or not (a fast scroll draws the
//     rows it passes); an answer looks at the view again.
//   - A window from the first row has no spacer before it: the rows start at
//     the first row's top.
//   - A row the patch moved (and so took the focus from) gets it back once
//     the patch is in; a focus the editor took away is not taken back.
//   - bp-desk.js's `bpPush` sends to the list's own pane (`pushEventTo`) with
//     the reply, and loads the script from `data-desk-row-window`.
//   - Home and End go to the list's own first and last row, and an arrow
//     past the rows drawn is owed: the row is asked for and takes the focus
//     once drawn; a click away meanwhile keeps the focus where it went.
//
// Runs the TRACKED static assets api/priv/static/assets/bp-desk-row-window.js
// and bp-desk.js under jsdom, which lays nothing out: each box is stubbed.
//
// Run: node ../paper-editor-host-tests/__desk_row_window.test.mjs
import assert from "node:assert/strict";
import { JSDOM } from "./jsdom.mjs";

const dom = new JSDOM("<!doctype html><html><head></head><body></body></html>", {
  url: "http://localhost/w/a/p/b/d/production/studio/_desk/post",
  pretendToBeVisual: true,
});
const { window } = dom;
globalThis.window = window;
globalThis.document = window.document;
const doc = window.document;

// A pane whose list (300 rows) draws rows `start` to `end` at a pitch of 50
// px; the view is 500 px high and scrolled `scrolled` rows down.
function list(start, end, scrolled) {
  doc.body.innerHTML =
    `<div id="desk-panes"><section data-pane-index="1"><div class="pane-body list-rows" id="pane">` +
    `<div id="rows" class="dk-rows" role="list" data-row-window="300" data-rw-first="${start}" data-rw-stop="${end}">` +
    (start > 0 ? `<div id="before" data-rw-before role="none"></div>` : "") +
    Array.from({ length: end - start }, (_, i) => `<div role="listitem" id="r-${start + i}" aria-posinset="${start + i + 1}"><a href="#${start + i}" data-desk-row>Row</a></div>`).join("") +
    `<div id="after" data-rw-after role="none"></div></div></div></section></div>`;
  const pane = doc.getElementById("pane");
  const rowsTop = 100 + (start - scrolled) * 50;
  pane.getBoundingClientRect = () => ({ top: 100, bottom: 600 });
  Object.defineProperty(pane, "clientHeight", { get: () => 500 });
  // No spacer before a window from the first row: the first row's top is the rows' top.
  (doc.getElementById("before") || doc.getElementById(`r-${start}`)).getBoundingClientRect = () => ({ top: rowsTop, bottom: rowsTop });
  const afterTop = rowsTop + (end - start) * 50;
  doc.getElementById("after").getBoundingClientRect = () => ({ top: afterTop, bottom: afterTop });
  const pushes = [];
  doc.getElementById("desk-panes").bpPush = (event, payload, reply, to) => pushes.push({ event, payload, reply, to });
  return { rows: doc.getElementById("rows"), pushes };
}

await import("../../priv/static/assets/bp-desk-row-window.js");
const W = window.BarkparkDeskRowWindow;
assert.ok(W, "the script registers itself");

// At the top, rows 1 to 10 in view of 1..60 drawn: nothing to ask.
{
  const { rows, pushes } = list(0, 60, 0);
  const at = W.inView(rows);
  assert.deepEqual([at.first, at.last, at.pitch], [0, 9, 50]);
  assert.equal(W.near(at), false);
  W.place(rows);
  assert.equal(pushes.length, 0);
}

// 31 rows down in a window of 120: rows 31..40 in view, 79 rows left below. Not near.
{
  const { rows, pushes } = list(0, 120, 31);
  W.place(rows);
  assert.equal(pushes.length, 0);
}

// 45 rows down: rows 45..54 in view, 5 left below the view: the pane is told,
// on the list itself, with the measured pitch.
{
  const { rows, pushes } = list(0, 60, 45);
  W.place(rows);
  assert.equal(pushes.length, 1);
  assert.equal(pushes[0].event, "rows-window");
  assert.deepEqual(pushes[0].payload, { first: 45, last: 54, pitch: 50 });
  assert.equal(pushes[0].to, rows);

  // The same view again, before the answer or after one that drew the same
  // window: not asked twice.
  W.place(rows);
  assert.equal(pushes.length, 1);
  assert.equal(typeof pushes[0].reply, "function");
  W.place(rows);
  assert.equal(pushes.length, 1);
}

// The view moved on before the answer: the new rows are asked at once.
{
  const { rows, pushes } = list(0, 60, 45);
  W.place(rows);
  doc.getElementById("r-0").getBoundingClientRect = () => ({ top: 100 - 52 * 50, bottom: 100 - 52 * 50 });
  doc.getElementById("after").getBoundingClientRect = () => ({ top: 100 + 8 * 50, bottom: 100 + 8 * 50 });
  W.place(rows);
  assert.deepEqual(pushes.map((p) => p.payload), [{ first: 45, last: 54, pitch: 50 }, { first: 52, last: 61, pitch: 50 }]);
}

// Near the top edge of a window drawn lower: asked.
{
  const { rows, pushes } = list(100, 200, 105);
  W.place(rows);
  assert.deepEqual(pushes.map((p) => p.payload), [{ first: 105, last: 114, pitch: 50 }]);
}

// A jump far past the window (End, a scrollbar drag): the rows in view are
// worked out from the pitch, and asked.
{
  const { rows, pushes } = list(0, 60, 290);
  W.place(rows);
  assert.deepEqual(pushes.map((p) => p.payload), [{ first: 290, last: 299, pitch: 50 }]);
}

// At the list's end, nothing below to draw: not near.
{
  const { rows, pushes } = list(240, 300, 290);
  W.place(rows);
  assert.equal(pushes.length, 0);
}

// The focus on a row the patch moved goes back to it; one the editor took away
// stays away.
{
  const { rows } = list(100, 200, 120);
  const link = () => doc.querySelector("#r-150 a");
  link().focus();
  assert.equal(doc.activeElement, link());
  // morphdom moves the row: out of the page and back, which drops the focus.
  rows.insertBefore(doc.getElementById("r-150"), doc.getElementById("r-100"));
  assert.notEqual(doc.activeElement, link());
  doc.dispatchEvent(new window.Event("phx:update"));
  assert.equal(doc.activeElement, link(), "the moved row has the focus back");

  // A tick keeps it too.
  doc.getElementById("r-150").insertAdjacentHTML("afterbegin", `<label class="bulk-check"><input type="checkbox"></label>`);
  const tick = () => doc.querySelector("#r-150 .bulk-check input");
  tick().focus();
  rows.appendChild(doc.getElementById("r-150"));
  doc.dispatchEvent(new window.Event("phx:update"));
  assert.equal(doc.activeElement, tick());

  // The editor clicked away (the row stays put): a patch leaves the focus be.
  doc.body.dispatchEvent(new window.Event("pointerdown", { bubbles: true }));
  tick().blur();
  assert.equal(doc.activeElement, doc.body);
  doc.dispatchEvent(new window.Event("phx:update"));
  assert.equal(doc.activeElement, doc.body);

  // Focus on something that is not a row: forgotten.
  link().focus();
  doc.body.insertAdjacentHTML("beforeend", `<input id="elsewhere">`);
  doc.getElementById("elsewhere").focus();
  doc.getElementById("elsewhere").remove();
  doc.dispatchEvent(new window.Event("phx:update"));
  assert.equal(doc.activeElement, doc.body);
}

// bp-desk.js: `bpPush` with a target goes to that element's pane with the
// reply; without one it goes to the page, as before. The script's address is
// read from `data-desk-row-window`.
{
  doc.body.innerHTML = `<div id="desk-panes" data-desk-row-window="/assets/bp-desk-row-window.js"><div id="t"></div></div>`;
  await import("../../priv/static/assets/bp-desk.js");
  const el = doc.getElementById("desk-panes");
  const sent = [];
  const hook = Object.assign(Object.create(window.BarkparkDesk), {
    el,
    pushEvent: (...args) => sent.push(["page", ...args]),
    pushEventTo: (...args) => sent.push(["to", ...args]),
    handleEvent() {},
  });
  hook.mounted();
  const reply = () => {};
  const t = doc.getElementById("t");
  el.bpPush("rows-window", { first: 1 }, reply, t);
  el.bpPush("desk-undo", { redo: false });
  assert.deepEqual(sent, [
    ["to", t, "rows-window", { first: 1 }, reply],
    ["page", "desk-undo", { redo: false }, undefined],
  ]);
  // Already on the page (loaded above): not loaded twice.
  assert.equal(doc.querySelectorAll("script[data-desk-row-window]").length, 0);
  hook.destroyed();
}

// Home and End on a long list (bp-desk.js's row keys): the list's own first
// and last row, not the window's. Row 1 not drawn is asked for alone, and
// takes the focus once the answer has drawn it; row 300 the same. A list
// whose first row is drawn takes the walk's own step, with no ask.
{
  const keyOn = (el, key) => el.dispatchEvent(new window.KeyboardEvent("keydown", { key, bubbles: true, cancelable: true }));
  // The answer: rows `start` to `end` drawn in the same list element.
  const redraw = (rows, start, end) => {
    rows.setAttribute("data-rw-first", start);
    rows.setAttribute("data-rw-stop", end);
    rows.innerHTML =
      (start > 0 ? `<div data-rw-before role="none"></div>` : "") +
      Array.from({ length: end - start }, (_, i) => `<div role="listitem" id="r-${start + i}" aria-posinset="${start + i + 1}"><a href="#${start + i}" data-desk-row>Row</a></div>`).join("") +
      `<div data-rw-after role="none"></div>`;
  };
  const mount = () => {
    const el = doc.getElementById("desk-panes");
    const hook = Object.assign(Object.create(window.BarkparkDesk), { el, pushEvent() {}, pushEventTo() {}, handleEvent() {} });
    hook.mounted();
    const pushes = [];
    el.bpPush = (event, payload, reply, to) => pushes.push({ event, payload, reply, to });
    return { hook, pushes };
  };

  // Rows 201..280 of 300 drawn, the focus on row 241.
  let { rows } = list(200, 280, 230);
  let { hook, pushes } = mount();
  doc.querySelector("#r-240 a").focus();
  keyOn(doc.activeElement, "Home");
  assert.equal(pushes.length, 1, "Home on a row past the window asks for row 1");
  assert.deepEqual([pushes[0].event, pushes[0].payload, pushes[0].to], ["rows-window", { first: 0, last: 0 }, rows]);
  redraw(rows, 0, 61);
  doc.dispatchEvent(new window.Event("phx:update"));
  pushes[0].reply();
  assert.equal(doc.activeElement, doc.querySelector("#r-0 a"), "Home lands on row 1, not the window's first row");

  keyOn(doc.activeElement, "End");
  assert.deepEqual(pushes[1].payload, { first: 299, last: 299 });
  redraw(rows, 180, 300);
  doc.dispatchEvent(new window.Event("phx:update"));
  pushes[1].reply();
  assert.equal(doc.activeElement, doc.querySelector("#r-299 a"), "End lands on row 300");
  hook.destroyed();

  // Row 1 drawn: Home is the walk's own step, nothing asked.
  ({ rows } = list(0, 120, 50));
  ({ hook, pushes } = mount());
  doc.querySelector("#r-50 a").focus();
  keyOn(doc.activeElement, "Home");
  assert.equal(pushes.length, 0);
  assert.equal(doc.activeElement, doc.querySelector("#r-0 a"));
  hook.destroyed();

  // ArrowDown past the last row drawn (row 280 of 300; 201..280 drawn): the
  // steps are owed, not lost. Three presses ask for rows 281, 282 and 283;
  // the answer that draws them puts the focus on row 283. An older answer
  // landing after it changes nothing.
  ({ rows } = list(200, 280, 270));
  ({ hook, pushes } = mount());
  doc.querySelector("#r-279 a").focus();
  for (let i = 0; i < 3; i++) keyOn(doc.activeElement, "ArrowDown");
  assert.deepEqual(pushes.map((p) => p.payload), [{ first: 280, last: 280 }, { first: 281, last: 281 }, { first: 282, last: 282 }]);
  assert.equal(doc.activeElement, doc.querySelector("#r-279 a"), "no row to go to yet");
  redraw(rows, 220, 300);
  doc.dispatchEvent(new window.Event("phx:update"));
  pushes[0].reply();
  assert.equal(doc.activeElement, doc.querySelector("#r-282 a"), "three owed steps: row 283");
  pushes[2].reply();
  assert.equal(doc.activeElement, doc.querySelector("#r-282 a"));

  // ArrowUp past the first row drawn (row 221): owed the same way.
  pushes.length = 0;
  doc.querySelector("#r-220 a").focus();
  keyOn(doc.activeElement, "ArrowUp");
  assert.deepEqual(pushes.map((p) => p.payload), [{ first: 219, last: 219 }]);
  redraw(rows, 160, 280);
  doc.dispatchEvent(new window.Event("phx:update"));
  pushes[0].reply();
  assert.equal(doc.activeElement, doc.querySelector("#r-219 a"));

  // A click away while a step is owed: the answer does not take the focus.
  pushes.length = 0;
  doc.querySelector("#r-160 a").focus();
  keyOn(doc.activeElement, "ArrowUp");
  assert.equal(pushes.length, 1);
  doc.body.dispatchEvent(new window.Event("pointerdown", { bubbles: true }));
  redraw(rows, 100, 220);
  pushes[0].reply();
  assert.notEqual(doc.activeElement, doc.querySelector("#r-159 a"));
  hook.destroyed();

  // A held key owes at most 50 steps, as bp-desk.js's own: 80 presses past
  // row 180 ask for rows 181 to 230, once each, and no further.
  ({ rows } = list(100, 180, 170));
  ({ hook, pushes } = mount());
  doc.querySelector("#r-179 a").focus();
  for (let i = 0; i < 80; i++) keyOn(doc.activeElement, "ArrowDown");
  assert.deepEqual([pushes.length, pushes[0].payload.first, pushes.at(-1).payload.first], [50, 180, 229]);
  hook.destroyed();
}

console.log("desk row window: ok");
