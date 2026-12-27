// __right_block_mounted.test.mjs — the block menu, the grip, "+" and a drag act on the block the person chose, also when
// somebody else's blocks come in between.
//
// They kept a row number. Opening the menu takes the focus out of the editor, and that lets in the blocks that waited
// while the person was writing, so Delete took the block above.
// Run: node src/canvas/__right_block_mounted.test.mjs
import assert from "node:assert/strict";
import { mount, paragraph, run, select, tick, window } from "./__mounted_canvas.mjs";

// jsdom has no layout. Here every block is 40 px high, one each 50 px.
const EACH = 50, HIGH = 40, REPAINT = 40;
window.innerHeight = 1000;
window.HTMLElement.prototype.getBoundingClientRect = function () {
  const box = (top, height) => ({ x: 100, y: top, left: 100, right: 700, width: 600, top, bottom: top + height, height });
  const words = document.querySelector("bp-paper-canvas .ProseMirror");
  if (words && (this === words || this.contains(words))) return box(0, words.children.length * EACH);
  if (words && this.parentElement === words) return box([...words.children].indexOf(this) * EACH, HIGH);
  return { ...box(0, 0), left: 0, right: 0, width: 0 };
};

const [A, B, C, D, N] = [["a", "Apple"], ["b", "Bread"], ["c", "Cheese"], ["d", "Date"], ["n", "New"]].map(([id, text]) => paragraph(id, text));
const FOUR = [A, B, C, D];
const doc = (canvas) => canvas._editor.state.doc;
const each = (canvas, read) => { const out = []; doc(canvas).forEach((node) => out.push(read(node))); return out; };
const ids = (canvas) => each(canvas, (node) => node.attrs.bpId);
const texts = (canvas) => each(canvas, (node) => node.textContent);
const theirs = (canvas, blocks) => canvas.applyServerBlocks(structuredClone(blocks));
const mouse = (on, type, clientY = 0) => on.dispatchEvent(new window.MouseEvent(type, { bubbles: true, cancelable: true, button: 0, clientY }));
const grip = (canvas) => canvas.querySelector(".bp-block-handle__grip");
const hover = (canvas, row) => mouse(canvas, "mousemove", row * EACH + 20);
const menu = () => document.querySelector(".bp-block-menu");
const choose = (action) => menu().querySelector(`[data-action="${action}"]`).click();
const line = (canvas) => { const { style } = canvas.querySelector(".bp-block-drop"); return style.display === "block" ? parseFloat(style.top) + 1 : null; };
function open(canvas, row) {
  hover(canvas, row);
  mouse(grip(canvas), "pointerdown");
  mouse(grip(canvas), "pointerup");
  assert.ok(menu(), "the menu is open");
}
/** The person is writing in the last block, so somebody else's version has to wait. */
async function writing(next) {
  const canvas = await mount({}, FOUR);
  canvas._editor.view.focus();
  select(canvas, doc(canvas).content.size - 1);
  theirs(canvas, next);
  assert.deepEqual(ids(canvas), ["a", "b", "c", "d"], "it waits");
  return canvas;
}

const cases = [];
const test = (name, check) => cases.push([name, check]);

const AFTER = {
  delete: ["New", "Apple", "Cheese", "Date"], duplicate: ["New", "Apple", "Bread", "Bread", "Cheese", "Date"],
  up: ["New", "Bread", "Apple", "Cheese", "Date"], down: ["New", "Apple", "Cheese", "Bread", "Date"], "turn:h2": ["New", "Apple", "Bread", "Cheese", "Date"],
};
for (const [action, want] of Object.entries(AFTER)) test(`${action} on Bread, when opening the menu lets a block in above: it is Bread, and one undo brings back just that`, async () => {
  const canvas = await writing([N, ...FOUR]);
  open(canvas, 1);
  await tick(20);
  assert.deepEqual(ids(canvas), ["n", "a", "b", "c", "d"], "it is let in");
  const before = doc(canvas).toJSON();
  choose(action);
  assert.deepEqual(texts(canvas), want);
  assert.equal(doc(canvas).child(2).type.name, action === "turn:h2" ? "heading" : "paragraph");
  await tick(60);
  assert.equal(menu(), null);
  assert.equal(canvas._editor.view.hasFocus(), true, "the page has the focus");
  canvas.undo();
  assert.deepEqual(doc(canvas).toJSON(), before);
  assert.equal(canvas.can("undo"), false, "the other person's block is no step of mine");
});
for (const waits of [true, false]) test(`somebody else removed the block, ${waits ? "and that waited" : "while the menu is open"}: the menu closes, nothing changes, the page has the focus`, async () => {
  const canvas = waits ? await writing([A, C, D]) : await mount({}, FOUR);
  open(canvas, 1);
  await tick(20);
  if (!waits) theirs(canvas, [A, C, D]);
  await tick(20);
  assert.equal(menu(), null);
  assert.deepEqual(ids(canvas), ["a", "c", "d"]);
  assert.equal(canvas._editor.view.hasFocus(), true);
  assert.equal(canvas.querySelector(".bp-block-handle").style.display, "none");
  assert.equal(canvas.can("undo"), false);
});
test("a new line gets its id while the menu is open, and is still the one deleted; of two halves with one id, the chosen one", async () => {
  for (const row of [0, 1]) {
    const canvas = await mount({}, [B, C]);
    canvas._editor.view.focus();
    select(canvas, 3);
    canvas._editor.commands.splitBlock();
    assert.deepEqual(ids(canvas), ["b", "b", "c"]);
    open(canvas, row);
    canvas.flushPendingChanges();
    assert.equal(new Set(ids(canvas)).size, 3, "each has its own id now");
    assert.ok(menu());
    choose("delete");
    assert.deepEqual(texts(canvas), [row ? "Br" : "ead", "Cheese"]);
    canvas.remove();
    await tick();
  }
});

const picture = (id, src, more) => ({ ...(id && { id }), type: "image", src, alt: "Boat", ...more });
for (const [what, next, stays] of [
  ["another picture without an id", picture(null, "/other.png"), false],
  ["another picture with an id", picture("n", "/other.png"), false],
  ["another picture and nothing else new", picture(null, "/other.png", { alt: undefined }), false],
  ["its first id", picture("n", "/boat.png"), true],
  ["a new alt text", picture(null, "/boat.png", { alt: "A red boat" }), true],
  ["a width and its first id", picture("n", "/boat.png", { width: 300 }), true],
]) test(`the menu is open on a picture without an id, and somebody else puts there ${what}: ${stays ? "it is the same picture" : "the menu closes and nothing goes"}`, async () => {
  const canvas = await mount({}, [picture(null, "/boat.png", what.endsWith("new") ? { alt: undefined } : {})]);
  open(canvas, 0);
  theirs(canvas, [next]);
  await tick(20);
  assert.equal(doc(canvas).child(0).attrs.src, next.src, "it is let in");
  assert.equal(!!menu(), stays);
  if (!stays) return;
  choose("delete");
  assert.deepEqual(texts(canvas), [""]);
  assert.equal(doc(canvas).child(0).type.name, "paragraph");
});
test("a divider without an id gets one while the menu is open, and is still the one deleted", async () => {
  const canvas = await mount({}, [{ type: "divider" }]);
  open(canvas, 0);
  theirs(canvas, [{ id: "n", type: "divider" }]);
  await tick(20);
  assert.ok(menu());
  choose("delete");
  assert.equal(doc(canvas).child(0).type.name, "paragraph");
});

for (const [what, next, want] of [
  ["a block comes above", [N, ...FOUR], ["n", "a", "c", "b", "d"]],
  ["its own words change", [A, paragraph("b", "Bread, sliced"), C, D], ["a", "c", "b", "d"]],
  ["it is moved to the top", [B, A, C, D], ["a", "c", "b", "d"]],
]) for (const waits of [false, true]) test(`a drag of Bread to below Cheese, ${what}, let go ${waits ? "after" : "before"} the next repaint: it lands there with its newest words`, async () => {
  const canvas = await mount({}, FOUR);
  hover(canvas, 1);
  mouse(grip(canvas), "pointerdown", EACH + 20);
  mouse(grip(canvas), "pointermove", 2 * EACH + HIGH - 2);
  assert.equal(line(canvas), 2 * EACH + HIGH);
  theirs(canvas, next);
  if (waits) {
    await tick(REPAINT);
    assert.equal(line(canvas), next.findIndex(({ id }) => id === "c") * EACH + HIGH, "the line is still below Cheese");
  }
  const before = doc(canvas).toJSON();
  mouse(grip(canvas), "pointerup", 2 * EACH + HIGH - 2);
  assert.deepEqual(ids(canvas), want);
  assert.equal(texts(canvas)[want.indexOf("b")], next.find(({ id }) => id === "b").content[0].value);
  canvas.undo();
  assert.deepEqual(doc(canvas).toJSON(), before);
});
test("the dragged block is removed by somebody else: the drag ends and nothing changes", async () => {
  const canvas = await mount({}, FOUR);
  hover(canvas, 1);
  mouse(grip(canvas), "pointerdown", EACH + 20);
  mouse(grip(canvas), "pointermove", 3 * EACH);
  theirs(canvas, [A, C, D]);
  assert.equal(line(canvas), null);
  mouse(grip(canvas), "pointermove", 20);
  mouse(grip(canvas), "pointerup", 20);
  assert.deepEqual(ids(canvas), ["a", "c", "d"]);
  assert.equal(line(canvas), null);
  assert.equal(menu(), null);
  assert.equal(canvas.can("undo"), false);
});

for (const waits of [false, true]) test(`"+" under a still pointer, a block comes above, pressed ${waits ? "after" : "before"} the next repaint: the new line is below Bread`, async () => {
  const canvas = await mount({}, FOUR);
  hover(canvas, 1);
  theirs(canvas, [N, ...FOUR]);
  if (waits) {
    await tick(REPAINT);
    assert.equal(canvas.querySelector(".bp-block-handle").style.top, `${2 * EACH + 1}px`, "the handle went along with Bread");
  }
  canvas.querySelector(".bp-block-handle__add").click();
  assert.deepEqual(texts(canvas).slice(0, 5), ["New", "Apple", "Bread", texts(canvas)[3], "Cheese"]);
  assert.equal(ids(canvas)[3], null, "a new line");
});

test("the paper becomes read-only while the menu is open: its items change nothing", async () => {
  const canvas = await mount({}, FOUR);
  open(canvas, 1);
  canvas.setAttribute("editable", "false");
  choose("delete");
  assert.deepEqual(ids(canvas), ["a", "b", "c", "d"]);
  assert.equal(menu(), null);
});
test("the editor is removed while the menu is open and a change has just come: no menu is left, and no error", async () => {
  const errors = [];
  const hear = (event) => errors.push(event.message);
  window.addEventListener("error", hear);
  const canvas = await mount({}, FOUR);
  open(canvas, 1);
  theirs(canvas, [N, ...FOUR]);
  canvas.remove();
  await tick(REPAINT);
  window.removeEventListener("error", hear);
  assert.equal(menu(), null);
  assert.deepEqual(errors, []);
});

await run(cases);
