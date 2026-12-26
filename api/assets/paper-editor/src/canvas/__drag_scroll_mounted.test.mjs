// __drag_scroll_mounted.test.mjs — dragging a block past the edge of the screen, in the real editor: one undo
// brings it back, a cancelled drag changes nothing, and an editor removed in the middle of a drag leaves nothing.
// What scrolls, how far and how fast is in __drag_scroll.test.mjs.
// Run: node src/canvas/__drag_scroll_mounted.test.mjs
import assert from "node:assert/strict";
import { mount, paragraph, run, tick, window } from "./__mounted_canvas.mjs";
import { applyOps } from "./patch-fold.js";

// jsdom has no layout. Here every block is 40 px high, one each 50 px, and the window shows 400 px and scrolls.
const EACH = 50, HIGH = 40, SCREEN = 400;
window.innerHeight = SCREEN;
const page = document.documentElement;
window.HTMLElement.prototype.getBoundingClientRect = function () {
  const box = (top, height) => ({ x: 100, y: top, left: 100, right: 700, width: 600, top, bottom: top + height, height });
  const words = document.querySelector("bp-paper-canvas .ProseMirror");
  if (words && (this === words || this.contains(words))) return box(-page.scrollTop, words.children.length * EACH);
  if (words && this.parentElement === words) return box([...words.children].indexOf(this) * EACH - page.scrollTop, HIGH);
  return { ...box(0, 0), left: 0, right: 0, width: 0 };
};

// The frames asked for and neither run nor cancelled.
const waiting = new Set();
const { requestAnimationFrame: ask, cancelAnimationFrame: cancel } = globalThis;
globalThis.requestAnimationFrame = (fn) => {
  const id = ask((now) => { waiting.delete(id); fn(now); });
  waiting.add(id);
  return id;
};
globalThis.cancelAnimationFrame = (id) => { waiting.delete(id); cancel(id); };

const text = (value) => ({ type: "text", value });
const BLOCKS = Array.from({ length: 40 }, (_, i) => paragraph(`p${i}`, `Lamp ${i} stands by the door`));
BLOCKS[1].content = [
  text("A "), { type: "strong", children: [text("green")] }, text(" kettle, "),
  { type: "em", children: [text("two cups")] }, text(" and "), { type: "link", href: "/table", children: [text("a table")] },
];
const ids = (canvas) => { const out = []; canvas._editor.state.doc.forEach((node) => out.push(node.attrs.bpId)); return out; };

// The paper with its second block in hand, dragged to the bottom edge and held there until the page has scrolled.
async function dragged() {
  page.scrollTop = 0;
  let stored = structuredClone(BLOCKS);
  const canvas = await mount({}, stored);
  const ops = [];
  canvas.addEventListener("bp-canvas-ops", (event) => {
    ops.push(...event.detail.ops);
    stored = applyOps(stored, structuredClone(event.detail.ops));
  });
  assert.equal(canvas.can("undo"), false, "nothing to undo yet");
  const before = canvas._editor.getJSON();
  assert.match(JSON.stringify(before), /"bold"[^]*"italic"[^]*"link"/, "the block has its marks");
  const grip = canvas.querySelector(".bp-block-handle__grip");
  const mouse = (type, clientY, on = grip) => on.dispatchEvent(new window.MouseEvent(type, { bubbles: true, cancelable: true, button: 0, clientY }));
  const grab = () => {
    mouse("mousemove", EACH + 10 - page.scrollTop, canvas);
    mouse("pointerdown", EACH + 10 - page.scrollTop);
  };
  const others = new Set(waiting);
  grab();
  mouse("pointermove", 200);
  mouse("pointermove", SCREEN - 5);
  for (const end = Date.now() + 5000; page.scrollTop < 300 && Date.now() < end;) await tick(20);
  assert.ok(page.scrollTop >= 300, `the page scrolled: ${page.scrollTop}`);
  return {
    canvas, before, ops, grab, mouse,
    stored: () => stored,
    frames: () => [...waiting].filter((id) => !others.has(id)).length,
    line: () => canvas.querySelector(".bp-block-drop"),
    save: async () => { canvas.flushPendingChanges(); await tick(5); },
  };
}

await run([
  ["a drag to a place that was off the screen, then one undo: every word and mark is where it was", async () => {
    const { canvas, before, stored, mouse, line, save } = await dragged();
    assert.equal(line().style.display, "block");
    const y = parseFloat(line().style.top) + 1; // from the top of the canvas
    const at = y % EACH ? (y - HIGH) / EACH + 1 : y / EACH;
    assert.ok(Number.isInteger(at) && at > SCREEN / EACH, `the line is between two blocks, off the first screen: ${at}`);
    mouse("pointerup", SCREEN - 5);
    const moved = BLOCKS.map((block) => block.id).filter((id) => id !== "p1");
    moved.splice(at - 1, 0, "p1");
    assert.deepEqual(ids(canvas), moved, "it landed at the line");
    await save();
    assert.deepEqual(stored().map((block) => block.id), moved, "and is saved there");
    assert.equal(canvas.undo(), true);
    assert.deepEqual(canvas._editor.getJSON(), before, "the page after one undo");
    assert.equal(canvas.can("undo"), false, "the drag was one step");
    await save();
    assert.deepEqual(stored(), BLOCKS, "what is stored after one undo");
  }],
  ["a cancelled drag changes nothing, leaves nothing to undo and opens no menu", async () => {
    const { canvas, before, ops, grab, mouse, frames, line, save } = await dragged();
    const menus = () => document.querySelectorAll(".bp-block-menu").length;
    mouse("pointercancel", SCREEN - 5);
    assert.equal(frames(), 0);
    assert.equal(line().style.display, "none");
    page.scrollTop = 0;
    grab();
    mouse("pointercancel", EACH + 10); // before it had moved
    await save();
    assert.deepEqual(canvas._editor.getJSON(), before);
    assert.deepEqual(ops, []);
    assert.equal(canvas.can("undo"), false);
    assert.equal(menus(), 0);
    grab();
    mouse("pointerup", EACH + 10);
    assert.equal(menus(), 1, "a click still opens it");
  }],
  ["the editor removed in the middle of a drag: no error, and no frame left", async () => {
    const { canvas, ops, mouse, frames } = await dragged();
    const errors = [];
    const hear = (event) => errors.push(event.message);
    window.addEventListener("error", hear);
    try {
      assert.equal(frames() > 0, true, "the page is scrolling");
      canvas.remove();
      await null; // the canvas goes when the change to the page is done
      assert.equal(canvas._editor, null, "the editor is gone");
      assert.equal(frames(), 0);
      const at = page.scrollTop;
      mouse("pointermove", SCREEN - 1);
      mouse("pointerup", SCREEN - 1);
      await tick(100);
      assert.equal(page.scrollTop, at, "the page stands still");
      assert.equal(frames(), 0);
      assert.deepEqual([errors, ops], [[], []]);
    } finally {
      window.removeEventListener("error", hear);
    }
  }],
]);
