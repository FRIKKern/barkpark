// __menu_drag_finish_mounted.test.mjs — the block menu and a drag finish what they start.
//
// Text on a list with several items did nothing, also from the palette and with Mod-Alt-0 when several were selected.
// A drag could not be called off. "Move up", "Move down" and "Duplicate" took the caret along to another block and
// scrolled the page, and after "Save as master", or when nothing could move, the page was left without the focus.
// Run: node src/canvas/__menu_drag_finish_mounted.test.mjs
import assert from "node:assert/strict";
import { buildCommandRegistry } from "./command-palette.js";
import { mount, paragraph, press, run, select, tick, type, window, words } from "./__mounted_canvas.mjs";
import { applyOps } from "./patch-fold.js";

// jsdom has no layout. Here every block is 40 px high, one each 50 px.
const EACH = 50, HIGH = 40;
window.innerHeight = 1000;
window.HTMLElement.prototype.getBoundingClientRect = function () {
  const box = (top, height) => ({ x: 100, y: top, left: 100, right: 700, width: 600, top, bottom: top + height, height });
  const page = document.querySelector("bp-paper-canvas .ProseMirror");
  if (page && (this === page || this.contains(page))) return box(0, page.children.length * EACH);
  if (page && this.parentElement === page) return box([...page.children].indexOf(this) * EACH, HIGH);
  return { ...box(0, 0), left: 0, right: 0, width: 0 };
};

const cases = [];
const test = (name, check) => cases.push([name, check]);
const doc = (canvas) => canvas._editor.state.doc;
const caret = (canvas) => canvas._editor.state.selection;
const each = (canvas, read) => { const out = []; doc(canvas).forEach((node) => out.push(read(node))); return out; };
const ids = (canvas) => each(canvas, (node) => node.attrs.bpId);
const kinds = (canvas) => each(canvas, (node) => node.type.name);
const texts = (canvas) => each(canvas, (node) => node.textContent);
/** Every line's words with their marks and objects. */
const lines = (canvas) => { const out = []; doc(canvas).descendants((node) => { if (node.isTextblock) out.push(node.content.toJSON()); }); return out; };
/** The place `letter` letters into the first line that begins with `text`. */
function at(canvas, text, letter = 0) {
  let found = null;
  doc(canvas).descendants((node, pos) => { if (found == null && node.isTextblock && node.textContent.startsWith(text)) found = pos + 1 + letter; });
  assert.notEqual(found, null, `"${text}" is on the page`);
  return found;
}
/** A canvas whose saves are folded into `stored`. */
async function saved(blocks) {
  const canvas = await mount({}, blocks);
  let stored = structuredClone(blocks);
  canvas.addEventListener("bp-canvas-ops", (event) => { stored = applyOps(stored, structuredClone(event.detail.ops)); });
  return { canvas, save: async () => { canvas.flushPendingChanges(); await tick(5); return stored; } };
}
const mouse = (on, name, clientY = 0) => on.dispatchEvent(new window.MouseEvent(name, { bubbles: true, cancelable: true, button: 0, clientY }));
const grip = (canvas) => canvas.querySelector(".bp-block-handle__grip");
const menu = () => document.querySelector(".bp-block-menu");
function grab(canvas, row, to = null) {
  mouse(canvas, "mousemove", row * EACH + 20);
  mouse(grip(canvas), "pointerdown", row * EACH + 20);
  if (to != null) mouse(grip(canvas), "pointermove", to);
}
function open(canvas, row) {
  grab(canvas, row);
  mouse(grip(canvas), "pointerup", row * EACH + 20);
  assert.ok(menu(), "the menu is open");
}
const choose = (action) => menu().querySelector(`[data-action="${action}"]`).click();

// ── text ─────────────────────────────────────────────────────────────────────
const LIST = { id: "k", type: "list", ordered: false, items: [
  { content: [{ type: "text", value: "One " }, { type: "strong", children: words("bold") }, { type: "link", href: "/table", children: words(" a table") }],
    children: [{ type: "list", ordered: true, items: [words("Kid"), { content: words("Beta"), children: [{ type: "list", ordered: false, items: [words("Deep")] }] }] }] },
  words("Last"),
] };
const TASKS = { id: "k", type: "list", ordered: false, task: true, items: ["One", "Beta", "Last"].map((name) => ({ content: words(name), checked: name === "Beta" })) };
const between = (block) => [paragraph("a", "Above"), block, paragraph("z", "Below")];
const altZero = (canvas) => press(canvas, "0", { code: "Digit0", keyCode: 48, ctrlKey: true, altKey: true });
const paletteRow = (canvas) => buildCommandRegistry(canvas._editor).find((row) => row.id === "turn-paragraph").run(canvas._editor);
const whole = (canvas) => select(canvas, at(canvas, "One"), at(canvas, "Last", 2));
const inBeta = (canvas) => select(canvas, at(canvas, "Beta", 2));
const TEXT = {
  "Text in the block menu": [inBeta, (canvas) => { open(canvas, 1); choose("turn:paragraph"); }, [LIST]],
  "Mod-Shift-0": [inBeta, (canvas) => press(canvas, "0", { code: "Digit0", keyCode: 48, ctrlKey: true, shiftKey: true })],
  "Mod-Alt-0 with every item selected": [whole, altZero],
  "the palette's Paragraph with every item selected": [whole, paletteRow],
};
for (const [way, [place, turn, blocks = [LIST, TASKS]]] of Object.entries(TEXT)) for (const block of blocks) test(`${way}, ${block.task ? "a checklist" : "a list with lists in it"}: each item is text, in order, with all its words; undo brings it back, also in what is stored`, async () => {
  const { canvas, save } = await saved(between(block));
  canvas._editor.view.focus();
  place(canvas);
  const was = doc(canvas).toJSON();
  const before = lines(canvas);
  const ends = [caret(canvas).anchor, caret(canvas).head].map((pos) => { const $pos = doc(canvas).resolve(pos); return [$pos.parent.textContent, $pos.parentOffset]; });
  turn(canvas);
  assert.deepEqual(kinds(canvas), before.map(() => "paragraph"));
  assert.deepEqual(lines(canvas), before);
  assert.deepEqual(ids(canvas), ["a", "k", ...before.slice(3).map(() => null), "z"]);
  assert.deepEqual([caret(canvas).anchor, caret(canvas).head], ends.map(([text, letter]) => at(canvas, text, letter)), "the caret, or what was selected");
  const stored = await save();
  assert.deepEqual(stored.map(({ id }) => id), ids(canvas));
  assert.ok(stored.every((each) => each.type === "paragraph"));
  canvas.undo();
  assert.deepEqual(doc(canvas).toJSON(), was, "one undo");
  assert.equal(canvas.can("undo"), false);
  assert.deepEqual(await save(), between(block));
  await tick(60);
  assert.equal(canvas._editor.view.hasFocus(), true);
});
for (const [way, turn] of [["Mod-Alt-0", altZero], ["the palette's Paragraph", paletteRow]]) test(`${way} with one item: just that one, and the others stay a list`, async () => {
  const canvas = await mount({}, between(TASKS));
  canvas._editor.view.focus();
  inBeta(canvas);
  turn(canvas);
  assert.deepEqual(kinds(canvas), ["paragraph", "taskList", "paragraph", "taskList", "paragraph"]);
  type(canvas, "X");
  assert.equal(texts(canvas)[2], "BeXta");
});
test("an item that stores a picture under its words is not turned, and nor are the others", async () => {
  const picture = { type: "image", src: "/lamp.png", alt: "A lamp" };
  const { canvas, save } = await saved(between({ ...LIST, items: [words("One"), { content: words("Beta"), children: [picture] }, words("Last")] }));
  canvas._editor.view.focus();
  const was = doc(canvas).toJSON();
  for (const [place, turn] of Object.values(TEXT)) {
    place(canvas);
    turn(canvas);
    assert.deepEqual(doc(canvas).toJSON(), was);
    await tick(60);
  }
  assert.deepEqual((await save())[1].items[1].children, [picture]);
});
test("a field that has lists and no plain text keeps the list whole", async () => {
  const canvas = await mount({ "data-vocabulary": JSON.stringify({ styles: ["h2"], lists: ["bullet"], marks: [] }) }, [{ ...LIST, items: [words("One"), words("Beta")] }]);
  inBeta(canvas);
  TEXT["Mod-Shift-0"][1](canvas);
  assert.deepEqual(kinds(canvas), ["bulletList"]);
});

// ── a drag ───────────────────────────────────────────────────────────────────
const FOUR = [["a", "Apple"], ["b", "Bread"], ["c", "Cheese"], ["d", "Date"]].map(([id, text]) => paragraph(id, text));
const line = (canvas) => canvas.querySelector(".bp-block-drop").style.display;
const CALLED_OFF = {
  "Escape in the page": (canvas) => canvas._editor.view.dom.dispatchEvent(new window.KeyboardEvent("keydown", { key: "Escape", bubbles: true, cancelable: true })),
  "Escape outside it": () => document.body.dispatchEvent(new window.KeyboardEvent("keydown", { key: "Escape", bubbles: true, cancelable: true })),
  "the window without focus": () => window.dispatchEvent(new window.Event("blur")),
  "a right-click": (canvas) => mouse(canvas, "contextmenu"),
  "the pointer taken away": (canvas) => mouse(grip(canvas), "lostpointercapture"),
};
for (const [how, call] of Object.entries(CALLED_OFF)) for (const moved of [true, false]) test(`${how} calls off a drag that has ${moved ? "" : "not yet "}moved: the release does nothing`, async () => {
  const canvas = await mount({}, FOUR);
  canvas._editor.view.focus();
  select(canvas, at(canvas, "Date", 1));
  const heard = [];
  const hear = (event) => { if (event.key === "Escape") heard.push(event); };
  document.addEventListener("keydown", hear, true);
  try {
    grab(canvas, 1, moved ? 3 * EACH : null);
    assert.equal(line(canvas), moved ? "block" : "none");
    call(canvas);
    assert.equal(line(canvas), "none");
    mouse(grip(canvas), "pointermove", 10);
    mouse(grip(canvas), "pointerup", 10);
    assert.equal(line(canvas), "none");
    assert.deepEqual(ids(canvas), ["a", "b", "c", "d"]);
    assert.equal(menu(), null);
    assert.equal(canvas.can("undo"), false);
    assert.equal(caret(canvas).head, at(canvas, "Date", 1));
    assert.equal(heard.length, 0, "nobody else gets the Escape");
    assert.deepEqual(press(canvas, "Escape"), { prevented: false, reached: true }, "the next one goes to everybody");
    grab(canvas, 1, 3 * EACH - 1);
    mouse(grip(canvas), "pointerup", 3 * EACH - 1);
    assert.deepEqual(ids(canvas), ["a", "c", "b", "d"], "the next drag works");
  } finally {
    document.removeEventListener("keydown", hear, true);
  }
});
/** A press, move or release by the pointer with this number. */
const pointer = (canvas, name, clientY, pointerId) => grip(canvas).dispatchEvent(Object.assign(new window.MouseEvent(name, { bubbles: true, cancelable: true, button: 0, clientY }), { pointerId }));
/** What a drag has taken: the pointers the grip holds (jsdom has no such thing), and how many listeners there are on it and the window. */
function taken(canvas) {
  const held = new Set();
  const heard = [];
  const own = [window, grip(canvas)].map((on) => {
    const { addEventListener, removeEventListener } = on;
    on.addEventListener = (type, hear, how) => { heard.push([on, type, hear]); addEventListener.call(on, type, hear, how); };
    on.removeEventListener = (type, hear, how) => {
      const row = heard.findIndex((each) => each[0] === on && each[1] === type && each[2] === hear);
      if (row >= 0) heard.splice(row, 1);
      removeEventListener.call(on, type, hear, how);
    };
    return () => Object.assign(on, { addEventListener, removeEventListener });
  });
  Object.assign(grip(canvas), { setPointerCapture: (id) => held.add(id), hasPointerCapture: (id) => held.has(id), releasePointerCapture: (id) => held.delete(id) });
  return { pointers: () => [...held], listeners: () => heard.length, stop: () => own.forEach((back) => back()) };
}
const dragging = (canvas) => canvas.querySelector(".bp-block-handle").classList.contains("bp-block-handle--dragging");
test("the browser cancels a drag, moved or not: nothing moves, nothing is left hanging, and the next drag works", async () => {
  const { canvas, save } = await saved(FOUR);
  const has = taken(canvas);
  try {
    for (const moved of [true, false]) {
      mouse(canvas, "mousemove", EACH + 20);
      pointer(canvas, "pointerdown", EACH + 20, 1);
      if (moved) pointer(canvas, "pointermove", 3 * EACH, 1);
      assert.deepEqual([line(canvas), dragging(canvas), has.pointers()], [moved ? "block" : "none", moved, [1]]);
      assert.ok(has.listeners() > 0);
      pointer(canvas, "pointercancel", 0, 1);
      assert.deepEqual([line(canvas), dragging(canvas), has.pointers(), has.listeners()], ["none", false, [], 0]);
      pointer(canvas, "lostpointercapture", 0, 1);
      pointer(canvas, "pointermove", 10, 1);
      pointer(canvas, "pointerup", 10, 1);
      assert.equal(line(canvas), "none");
      assert.equal(menu(), null);
      assert.deepEqual(ids(canvas), ["a", "b", "c", "d"]);
      assert.equal(canvas.can("undo"), false);
    }
    assert.deepEqual(await save(), FOUR);
    mouse(canvas, "mousemove", EACH + 20);
    pointer(canvas, "pointerdown", EACH + 20, 2);
    pointer(canvas, "pointermove", 3 * EACH - 1, 2);
    pointer(canvas, "pointerup", 3 * EACH - 1, 2);
    assert.deepEqual(ids(canvas), ["a", "c", "b", "d"], "the next drag works");
    assert.deepEqual([line(canvas), dragging(canvas), has.pointers(), has.listeners()], ["none", false, [], 0]);
  } finally {
    has.stop();
  }
});
test("a new press while a drag is running ends the first one, and only the second one counts", async () => {
  const { canvas, save } = await saved(FOUR);
  const has = taken(canvas);
  try {
    const twice = () => {
      mouse(canvas, "mousemove", EACH + 20);
      pointer(canvas, "pointerdown", EACH + 20, 1);
      const one = has.listeners();
      pointer(canvas, "pointermove", 4 * EACH - 10, 1);
      assert.deepEqual([line(canvas), dragging(canvas), has.pointers()], ["block", true, [1]]);
      pointer(canvas, "pointerdown", EACH + 20, 2);
      assert.deepEqual([line(canvas), dragging(canvas), has.pointers(), has.listeners()], ["none", false, [2], one], "the first one is over");
      pointer(canvas, "lostpointercapture", 0, 1); // the browser tells it a little later
      assert.deepEqual([has.pointers(), has.listeners()], [[2], one], "and that does not end the second one");
      assert.deepEqual(ids(canvas), ["a", "b", "c", "d"]);
    };
    twice();
    pointer(canvas, "pointermove", 1, 2);
    assert.equal(line(canvas), "block");
    pointer(canvas, "pointerup", 1, 2);
    assert.deepEqual(ids(canvas), ["b", "a", "c", "d"], "where the second one let go");
    assert.deepEqual([line(canvas), dragging(canvas), has.pointers(), has.listeners(), menu()], ["none", false, [], 0, null]);
    assert.deepEqual((await save()).map(({ id }) => id), ["b", "a", "c", "d"]);
    canvas.undo();
    assert.deepEqual(ids(canvas), ["a", "b", "c", "d"], "one undo");
    assert.equal(canvas.can("undo"), false);
    twice();
    pointer(canvas, "pointerup", EACH + 20, 2);
    assert.ok(menu(), "a second one that does not move is a click");
    assert.deepEqual(ids(canvas), ["a", "b", "c", "d"], "and the first one's place is forgotten");
  } finally {
    has.stop();
  }
});
/** Two fingers on Bread's grip. The second press has ended the first one's drag, and the first finger is still down. */
async function twoFingers() {
  const { canvas, save } = await saved(FOUR);
  mouse(canvas, "mousemove", EACH + 20);
  pointer(canvas, "pointerdown", EACH + 20, 1);
  pointer(canvas, "pointerdown", EACH + 20, 2);
  pointer(canvas, "lostpointercapture", 0, 1);
  const place = () => [line(canvas), canvas.querySelector(".bp-block-drop").style.top, dragging(canvas)];
  const untouched = () => { assert.equal(menu(), null, "no menu"); assert.deepEqual(ids(canvas), ["a", "b", "c", "d"]); assert.equal(canvas.can("undo"), false); };
  const lands = async () => {
    pointer(canvas, "pointerup", 1, 2);
    assert.deepEqual(ids(canvas), ["b", "a", "c", "d"], "where the second finger let go");
    assert.deepEqual([line(canvas), dragging(canvas), menu()], ["none", false, null]);
    assert.deepEqual((await save()).map(({ id }) => id), ["b", "a", "c", "d"]);
  };
  return { canvas, place, untouched, lands };
}
test("the first finger moves before the second one does: no drag begins, and the second one's release is a click", async () => {
  const { canvas, untouched } = await twoFingers();
  pointer(canvas, "pointermove", 4 * EACH - 10, 1);
  assert.deepEqual([line(canvas), dragging(canvas)], ["none", false]);
  untouched();
  pointer(canvas, "pointerup", EACH + 20, 2);
  assert.ok(menu(), "the menu is open");
  assert.deepEqual(ids(canvas), ["a", "b", "c", "d"]);
});
test("the first finger moves while the second one drags: the line and the landing are the second one's", async () => {
  const { canvas, place, untouched, lands } = await twoFingers();
  pointer(canvas, "pointermove", 1, 2);
  const was = place();
  assert.deepEqual([was[0], was[2]], ["block", true]);
  pointer(canvas, "pointermove", 4 * EACH - 10, 1);
  assert.deepEqual(place(), was);
  untouched();
  await lands();
});
test("the first finger lifts before the second one moves: no menu, and the second one can still drag", async () => {
  const { canvas, place, untouched, lands } = await twoFingers();
  pointer(canvas, "pointerup", EACH + 20, 1);
  untouched();
  pointer(canvas, "pointermove", 1, 2);
  assert.equal(place()[0], "block");
  await lands();
});
test("the first finger lifts while the second one drags: nothing lands until the second one lets go", async () => {
  const { canvas, place, untouched, lands } = await twoFingers();
  pointer(canvas, "pointermove", 1, 2);
  const was = place();
  pointer(canvas, "pointerup", 4 * EACH - 10, 1);
  assert.deepEqual(place(), was);
  untouched();
  await lands();
});
test("the editor is removed in a drag: Escape is free again", async () => {
  const canvas = await mount({}, FOUR);
  grab(canvas, 1, 3 * EACH);
  canvas.remove();
  await tick();
  const event = new window.KeyboardEvent("keydown", { key: "Escape", bubbles: true, cancelable: true });
  document.body.dispatchEvent(event);
  assert.equal(event.defaultPrevented, false);
});

// ── the focus after the menu ─────────────────────────────────────────────────
const AFTER = { up: ["Bread", "Apple", "Cheese", "Date"], down: ["Apple", "Cheese", "Bread", "Date"], duplicate: ["Apple", "Bread", "Bread", "Cheese", "Date"], "save-master": ["Apple", "Bread", "Cheese", "Date"] };
/** `scrolls` counts what asks the page to scroll. */
async function ready() {
  const canvas = await mount({}, FOUR);
  canvas._handle._canSaveMaster = () => true;
  canvas._editor.view.focus();
  const it = { canvas, scrolls: 0 };
  canvas._editor.on("transaction", ({ transaction }) => { if (transaction.scrolledIntoView) it.scrolls += 1; });
  return it;
}
for (const [action, want] of Object.entries(AFTER)) for (const text of ["Bread", "Date"]) test(`${action} on Bread with the caret in ${text}: the page has the focus and typing goes on there`, async () => {
  const it = await ready();
  const { canvas } = it;
  select(canvas, at(canvas, text, 3));
  open(canvas, 1);
  assert.equal(canvas._editor.view.hasFocus(), false, "the open menu has the focus");
  choose(action);
  await tick(60);
  assert.equal(menu(), null);
  assert.equal(canvas._editor.view.hasFocus(), true);
  assert.deepEqual(texts(canvas), want);
  assert.equal(it.scrolls, 0, "the page is not scrolled");
  assert.deepEqual([caret(canvas).empty, caret(canvas).head], [true, at(canvas, text, 3)]);
  type(canvas, "X");
  const typed = [...want];
  typed[want.indexOf(text)] = `${text.slice(0, 3)}X${text.slice(3)}`;
  assert.deepEqual(texts(canvas), typed);
});
test("the first block up and the last one down: nothing moves, and the page has the focus", async () => {
  for (const [row, action] of [[0, "up"], [3, "down"]]) {
    const { canvas } = await ready();
    select(canvas, at(canvas, "Cheese", 2));
    open(canvas, row);
    choose(action);
    await tick(60);
    assert.equal(canvas._editor.view.hasFocus(), true);
    assert.deepEqual(ids(canvas), ["a", "b", "c", "d"]);
    assert.equal(caret(canvas).head, at(canvas, "Cheese", 2));
    canvas.remove();
    await tick();
  }
});
test("words were selected before the menu: a letter after it erases none of them", async () => {
  for (const [action, want] of Object.entries(AFTER)) {
    const { canvas } = await ready();
    select(canvas, at(canvas, "Apple", 1), at(canvas, "Date", 2));
    open(canvas, 1);
    choose(action);
    await tick(60);
    type(canvas, "X");
    assert.deepEqual(texts(canvas), want.map((text) => (text === "Date" ? "DaXte" : text)));
    canvas.remove();
    await tick();
  }
});
test("Save as master opens something that takes the focus: it keeps it", async () => {
  const { canvas } = await ready();
  const field = document.body.appendChild(document.createElement("input"));
  canvas._handle._saveMaster = () => field.focus();
  open(canvas, 1);
  choose("save-master");
  await tick(60);
  assert.equal(document.activeElement, field);
  field.remove();
});

await run(cases);
