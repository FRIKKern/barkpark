// __drag_scroll.test.mjs — a block dragged to the top or bottom edge of what the reader
// sees of the canvas scrolls the page, the drop line follows, and the block lands there.
//
// Plain Node: jsdom has no layout, so the page here is a small stand-in that has one
// (boxes, scrolling, what lies on top, frames on a clock the test moves).
// Run: node src/canvas/__drag_scroll.test.mjs
import assert from "node:assert/strict";

// ── the stand-in page ───────────────────────────────────────────────────────
let reads = 0;
let snap = Math.round; // where a browser lets a scroll stand
let frames = new Map(), nextFrame = 1, now = 0;
globalThis.requestAnimationFrame = (fn) => { frames.set(nextFrame, fn); return nextFrame++; };
globalThis.cancelAnimationFrame = (id) => frames.delete(id);
const run = (ms, frame = 10) => {
  for (const until = now + ms; now < until;) {
    now += frame;
    const due = [...frames.values()];
    frames.clear();
    for (const fn of due) fn(now);
  }
};
globalThis.getComputedStyle = (el) => ({ position: el.css.position || "static", overflowY: el.css.overflowY || "visible", lineHeight: "20px" });

class Target {
  constructor() { this.listeners = []; }
  addEventListener(type, fn) { this.listeners.push({ type, fn }); }
  removeEventListener(type, fn) { this.listeners = this.listeners.filter((l) => l.type !== type || l.fn !== fn); }
  fire(type, event = {}) { for (const l of [...this.listeners]) if (l.type === type) l.fn({ button: 0, pointerId: 1, currentTarget: this, preventDefault() {}, ...event }); }
}

// A box: `y` px down its parent's content and `h` high, or stuck at `at` on the screen.
class Box extends Target {
  constructor({ y = 0, h = 0, at = null, css = {} } = {}) {
    super();
    Object.assign(this, { y, h, at, css, style: {}, children: [], parentElement: null, scrolled: 0, parts: new Map() });
    const names = new Set();
    this.classList = { add: (n) => names.add(n), remove: (n) => names.delete(n), contains: (n) => names.has(n) };
  }
  append(...els) { for (const el of els) { el.parentElement = this; this.children.push(el); } return this; }
  appendChild(el) { this.append(el); return el; }
  remove() { if (this.parentElement) this.parentElement.children = this.parentElement.children.filter((c) => c !== this); this.parentElement = null; }
  querySelector(selector) { if (!this.parts.has(selector)) this.parts.set(selector, new Box()); return this.parts.get(selector); }
  contains(el) { for (; el; el = el.parentElement) if (el === this) return true; return false; }
  getRootNode() { return document; }
  get ownerDocument() { return document; }
  get isWindow() { return this === document.documentElement; }
  get clientHeight() { return this.isWindow ? window.innerHeight : Math.round(this.h); } // whole pixels, as in a browser
  get clientWidth() { return 800; }
  get scrollHeight() { return Math.round(Math.max(this.clientHeight, ...this.children.filter((c) => c.at == null).map((c) => c.y + Math.max(c.h, c.css.overflowY ? 0 : c.scrollHeight)))); }
  get scrollTop() { return this.scrolled; }
  set scrollTop(to) { this.scrollTo({ top: to }); }
  scrollTo({ top, behavior }) {
    if (this.css.smooth && behavior !== "instant") return; // on its way: nothing has moved yet
    if (!this.isWindow && !/auto|scroll/.test(this.css.overflowY || "")) return;
    this.scrolled = snap(Math.max(0, Math.min(top, this.scrollHeight - this.clientHeight)));
  }
  get top() { return this.at ?? (this.parentElement ? this.parentElement.top + this.y : 0) - (this.parentElement?.scrolled || 0); }
  getBoundingClientRect() {
    reads += 1;
    if (this.css.display === "none") return { top: 0, bottom: 0, left: 0, right: 0, width: 0, height: 0 };
    return { top: this.top, bottom: this.top + this.h, left: 100, right: 900, width: 800, height: this.h };
  }
}

// The document of the editor: enough of it for block-handle.js to read and move blocks.
const makeDoc = (nodes) => ({
  childCount: nodes.length,
  nodes,
  child: (i) => nodes[i],
  forEach: (fn) => { let at = 0; nodes.forEach((node, i) => { fn(node, at, i); at += node.nodeSize; }); },
  resolve: () => { throw new Error("stand-in"); },
});
const indexAt = (nodes, pos) => { let at = 0, i = 0; while (at < pos) at += nodes[i++].nodeSize; return i; };
const makeTr = (doc) => ({
  doc,
  delete(from) { const nodes = [...this.doc.nodes]; nodes.splice(indexAt(nodes, from), 1); this.doc = makeDoc(nodes); return this; },
  insert(at, node) { const nodes = [...this.doc.nodes]; nodes.splice(indexAt(nodes, at), 0, node); this.doc = makeDoc(nodes); return this; },
});

globalThis.window = new Target();
Object.assign(window, { innerHeight: 600, innerWidth: 1000 });
globalThis.document = new Target();
document.createElement = () => new Box();
document.defaultView = window;
const { BlockHandle } = await import("./block-handle.js");

// A page: window > body > panel > canvas > words > blocks. `heights` are the blocks'.
function page({ heights = Array(60).fill(40), gap = 10, panel = {}, canvas = {}, html = {}, body = {}, above = 0, below = 0, bars = [] } = {}) {
  frames.clear();
  const total = heights.reduce((sum, h) => sum + h + gap, 0);
  const root = new Box({ css: html });
  document.documentElement = document.scrollingElement = root;
  document.body = new Box({ css: body });
  const host = new Box({ y: above, h: canvas.h ?? total, css: canvas.css });
  const frame = new Box({ y: panel.y ?? 0, h: panel.h ?? above + host.h + below, css: panel.css });
  document.body.h = Math.max(frame.y + frame.h, panel.pageHeight ?? 0);
  const words = new Box({ h: total });
  let y = 0;
  const nodes = heights.map((h, i) => {
    const el = new Box({ y, h, css: h === 0 ? { display: "none" } : {} });
    y += h === 0 ? 0 : h + gap;
    words.append(el);
    return { name: `b${i}`, nodeSize: 3, el };
  });
  root.append(document.body.append(frame.append(host.append(words))));
  document.elementFromPoint = (_x, at) => bars.find((bar) => at >= bar.top && at < bar.top + bar.h) || (at >= host.top && at < host.top + host.h ? words : frame);
  const editor = { isDestroyed: false, view: { dom: words }, commands: { focus() {} } };
  editor.state = { doc: makeDoc(nodes), get tr() { return makeTr(this.doc); } };
  editor.view.nodeDOM = (pos) => { const list = editor.state.doc.nodes; return list[indexAt(list, pos)]?.el; };
  let changes = 0;
  editor.view.dispatch = (tr) => { changes += 1; editor.state = { doc: tr.doc, get tr() { return makeTr(this.doc); } }; };
  const handle = new BlockHandle({ host, editor });
  let menus = 0;
  handle._openMenu = () => { menus += 1; };
  const grip = handle._el.querySelector(".bp-block-handle__grip");
  return {
    root, frame, host, words, handle, grip, editor, nodes,
    get order() { return editor.state.doc.nodes.map((n) => n.name); },
    get changes() { return changes; },
    get menus() { return menus; },
    get line() { return handle._drop.style.display === "block" ? parseFloat(handle._drop.style.top) + 1 + host.top - host.scrollTop : null; },
    grab(index, at = nodes[index].el.top + 10) { handle._index = index; grip.fire("pointerdown", { clientY: at }); return at; },
    to(at) { grip.fire("pointermove", { clientY: at }); },
    drop() { grip.fire("pointerup"); },
    cancel() { grip.fire("pointercancel"); },
  };
}
const inPanel = { panel: { y: 50, h: 400, css: { overflowY: "auto" } } }; // on the screen from 50 to 450

// The boundary under the line, read off the page itself.
const boundaryAt = (p, y) => {
  const list = p.editor.state.doc.nodes.filter((n) => n.el.h);
  const i = list.findIndex((n) => n.el.top === y || n.el.top + n.el.h === y);
  assert.notEqual(i, -1, `the line at ${y} is at the edge of a block`);
  return list[i].el.top === y ? { before: list[i].name } : { after: list[i].name };
};
const landsAtLine = (p, name) => {
  const want = boundaryAt(p, p.line);
  p.drop();
  const at = p.order.indexOf(name);
  if (want.before) assert.equal(p.order[at + 1], want.before, `${name} stands before ${want.before}`);
  else assert.equal(p.order[at - 1], want.after, `${name} stands after ${want.after}`);
  assert.deepEqual([...p.order].sort(), p.nodes.map((n) => n.name).sort(), "every block is there once");
  assert.equal(p.changes, 1, "one change, so one undo");
};

let failures = 0, ran = 0;
function check(name, fn) {
  ran += 1;
  try { fn(); console.log(`PASS  ${name}`); } catch (e) { failures += 1; console.log(`FAIL  ${name}\n      ${e.message.split("\n")[0]}`); }
}

// ── the page scrolls ────────────────────────────────────────────────────────
check("near the bottom of a panel it scrolls on while the pointer is still, and the block lands at the line, off screen before", () => {
  const p = page(inPanel);
  p.grab(1); p.to(300); p.to(430);
  run(500);
  const after = p.frame.scrollTop;
  assert.ok(after > 50, `scrolled ${after}`);
  run(500);
  assert.ok(p.frame.scrollTop > after + 50, "it keeps going");
  assert.ok(p.line >= 50 && p.line <= 450, `the line is in sight: ${p.line}`);
  landsAtLine(p, "b1");
  assert.ok(p.order.indexOf("b1") > 9, `off screen when the drag began: ${p.order.indexOf("b1")}`);
});
check("the window scrolls when nothing nearer does", () => {
  const p = page();
  p.grab(1); p.to(300); p.to(580);
  run(1000);
  assert.ok(p.root.scrollTop > 200, `scrolled ${p.root.scrollTop}`);
  landsAtLine(p, "b1");
});
check("up as well as down, and with the pointer outside the edge", () => {
  const p = page(inPanel);
  p.frame.scrollTop = 1500;
  p.grab(35); p.to(250); p.to(20);
  run(500);
  assert.ok(p.frame.scrollTop < 1300, `scrolled to ${p.frame.scrollTop}`);
  assert.ok(p.line >= 50 && p.line <= 450, `the line is in sight: ${p.line}`);
  landsAtLine(p, "b35");
});
check("faster closer to the edge", () => {
  const far = [400, 420, 440, 470].map((y) => { const p = page(inPanel); p.grab(1); p.to(300); p.to(y); run(600); return p.frame.scrollTop; });
  assert.ok(far[0] > 0 && far[0] < far[1] && far[1] < far[2] && far[2] < far[3], far.join(" < "));
});
check("as fast on a 120 Hz screen as on a 60 Hz one", () => {
  const [a, b] = [1000 / 60, 1000 / 120].map((frame) => { const p = page(inPanel); p.grab(1); p.to(300); p.to(440); run(1500, frame); return p.frame.scrollTop; });
  assert.ok(a > 300 && Math.abs(a - b) < a * 0.05, `${a} and ${b}`);
});
check("a page that scrolls smoothly does not lag", () => {
  const go = (html) => { const p = page({ html }); p.grab(1); p.to(300); p.to(590); run(1000); return p.root.scrollTop; };
  assert.ok(go({}) > 200);
  assert.equal(go({ smooth: true }), go({}));
});

check("on a page zoomed out or in it scrolls both ways, slowly too, to the last place", () => {
  try {
    for (const ratio of [0.25, 1 / 3, 0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 2, 3]) for (const round of [Math.floor, Math.round, Math.ceil]) {
      window.devicePixelRatio = ratio;
      snap = (top) => round(Math.fround(top * ratio)) / ratio; // whole pixels of the screen
      const how = `${round.name} at ${ratio}`;
      for (const [from, to, way] of [[0, 385, 1], [1500, 115, -1]]) {
        const p = page(inPanel);
        p.frame.scrollTop = from;
        const start = p.frame.scrollTop;
        p.grab(way > 0 ? 1 : 35); p.to(250); p.to(to);
        run(2000);
        assert.ok((p.frame.scrollTop - start) * way > 60, `${how}: from ${start} to ${p.frame.scrollTop}`);
      }
      const p = page({ heights: Array(20).fill(40.02), gap: 0, canvas: { h: 400, css: { overflowY: "auto" } } });
      p.grab(1); p.to(250); p.to(440);
      run(8000);
      assert.equal(frames.size, 0, `${how}: it rests at the end`);
      p.drop();
      assert.equal(p.order.at(-1), "b1", `${how}: the last place`);
    }
  } finally {
    delete window.devicePixelRatio;
    snap = Math.round;
  }
});

// ── what scrolls, and how far ───────────────────────────────────────────────
check("the canvas first, then the panel around it, then the window", () => {
  // The canvas shows 500 of its 3000; the panel 450 of the canvas; the window cuts the panel.
  const p = page({ canvas: { h: 500, css: { overflowY: "auto" } }, panel: { y: 300, h: 450, css: { overflowY: "auto" } } });
  p.grab(1); p.to(400); p.to(620);
  const seen = [];
  for (let i = 0; i < 800; i++) { run(10); seen.push([p.host.scrollTop, p.frame.scrollTop, p.root.scrollTop]); }
  assert.deepEqual(seen.at(-1), [2500, 50, 150]);
  assert.ok(seen.every(([canvas, panel]) => canvas === 2500 || panel === 0), "the panel waits for the canvas");
  assert.ok(seen.every(([, panel, win]) => panel === 50 || win === 0), "the window waits for the panel");
  assert.equal(frames.size, 0, "and then it rests");
  landsAtLine(p, "b1");
  assert.equal(p.order.at(-1), "b1");
});
check("it stops at the canvas's own end, not at the page's", () => {
  for (const panel of [{}, { h: 600, css: { overflowY: "auto" } }]) {
    const p = page({ below: 4000, above: 200, panel });
    p.grab(1, 260); p.to(300); p.to(610);
    run(8000);
    const bottom = p.host.top + p.host.h;
    assert.ok(bottom <= 600 && bottom >= 580, `the canvas ends at ${bottom}`);
    assert.equal(frames.size, 0);
    p.to(300); p.to(-10);
    run(8000);
    assert.ok(p.host.top >= 0 && p.host.top <= 20, `the canvas starts at ${p.host.top}`);
    assert.equal(frames.size, 0);
  }
});
check("under a bar that stays at the top, the edge is the bar's, and the line is never behind it", () => {
  const p = page({ bars: [new Box({ at: 0, h: 90 })] });
  p.root.scrollTop = 1500;
  p.grab(36); p.to(300); p.to(100);
  for (let i = 0; i < 60; i++) { run(10); assert.ok(p.line >= 90, `the line at ${p.line}`); }
  assert.ok(p.root.scrollTop < 1450, `scrolled to ${p.root.scrollTop}`);
  p.to(-5);
  run(8000);
  assert.ok(p.host.top >= 0, "to the top");
});
check("a canvas held to a height its words run past scrolls to the last word", () => {
  const p = page({ canvas: { h: 300 }, panel: { y: 0, h: 300, css: { overflowY: "auto" } } });
  p.grab(1); p.to(150); p.to(310);
  run(8000);
  assert.equal(p.frame.scrollTop, 60 * 50 - 300);
});
check("blocks that end at parts of a pixel: the last place can still be reached", () => {
  const scrolls = page({ heights: Array(20).fill(40.02), gap: 0, canvas: { h: 400, css: { overflowY: "auto" } } });
  scrolls.grab(1); scrolls.to(250); scrolls.to(440);
  run(8000);
  scrolls.drop();
  assert.equal(scrolls.order.at(-1), "b1", "in a canvas that scrolls itself");
  const cut = page({ heights: Array(6).fill(40.05), gap: 0, panel: { css: { overflowY: "hidden" } } });
  cut.grab(1); cut.to(150); cut.to(250);
  cut.drop();
  assert.equal(cut.order.at(-1), "b1", "in a box that ends where the words do");
});
check("a page that is locked, and one behind a fixed box, stay still", () => {
  for (const options of [{ body: { overflowY: "hidden" } }, { html: { overflowY: "hidden" } }, { panel: { css: { position: "fixed" } } }]) {
    const p = page(options);
    p.grab(1); p.to(300); p.to(620);
    run(1000);
    assert.equal(p.root.scrollTop, 0, JSON.stringify(options));
  }
});

// ── and when it does not ────────────────────────────────────────────────────
check("it stops when the pointer leaves the edge", () => {
  const p = page(inPanel);
  p.grab(1); p.to(300); p.to(440); run(500);
  p.to(250);
  const at = p.frame.scrollTop;
  assert.ok(at > 0);
  assert.equal(frames.size, 0);
  run(500);
  assert.equal(p.frame.scrollTop, at);
});
check("a handle at the edge when the drag begins does not move the page on the first 4 px, either way", () => {
  for (const [start, by] of [[440, -4], [440, 4], [420, 4], [446, 4], [446, -4]]) {
    const p = page(inPanel);
    p.grab(7, start); p.to(start + by);
    run(20);
    assert.ok(p.frame.scrollTop <= 1, `from ${start} by ${by}: ${p.frame.scrollTop}`);
  }
  const p = page(inPanel);
  p.grab(7, 420); p.to(424); run(500);
  assert.equal(p.frame.scrollTop, 0);
  p.to(440); run(500);
  assert.ok(p.frame.scrollTop > 20, "further towards the edge it does");
});
check("released: nothing goes on, and no listener is left on the handle", () => {
  const p = page(inPanel);
  const before = p.grip.listeners.length;
  p.grab(1); p.to(300); p.to(440); run(500);
  assert.ok(p.frame.scrollTop > 0);
  p.drop();
  const at = p.frame.scrollTop;
  assert.equal(frames.size, 0);
  assert.equal(p.grip.listeners.length, before);
  run(500);
  assert.equal(p.frame.scrollTop, at);
});
check("a cancelled drag moves no block, opens no menu and leaves nothing behind", () => {
  const p = page(inPanel);
  const before = p.grip.listeners.length;
  p.grab(1); p.to(300); p.to(440); run(500);
  p.cancel();
  assert.equal(p.changes, 0, "no block moved");
  assert.equal(p.menus, 0);
  assert.equal(p.line, null, "the line is gone");
  assert.equal(frames.size, 0);
  assert.equal(p.grip.listeners.length, before);
  p.grab(1); p.cancel();
  assert.deepEqual([p.changes, p.menus], [0, 0], "nor before it had moved");
});
check("a drag that loses its pointer, the window or the reader's wish ends there: the release does nothing", () => {
  const key = { key: "Escape", stopImmediatePropagation() {} };
  for (const [type, event] of [["lostpointercapture", {}], ["blur", {}], ["contextmenu", {}], ["keydown", key]]) {
    window.listeners = []; // the checks above leave drags open, and those would end here too
    const p = page(inPanel);
    const before = [p.grip.listeners.length, window.listeners.length];
    p.grab(1); p.to(300); p.to(440); run(500);
    const at = p.frame.scrollTop;
    assert.ok(at > 0);
    window.fire("lostpointercapture", { pointerId: 2 });
    window.fire("keydown", { key: "a" });
    assert.equal(frames.size, 1, "another pointer and another key change nothing");
    window.fire(type, event);
    assert.equal(frames.size, 0, `${type}: frames`);
    assert.equal(p.line, null, `${type}: the line`);
    assert.deepEqual([p.grip.listeners.length, window.listeners.length], before, `${type}: listeners`);
    p.drop(); run(500);
    assert.deepEqual([p.frame.scrollTop, p.changes, p.menus], [at, 0, 0], type);
  }
});
check("the editor removed in the middle of a drag: no frame, timer or listener is left", () => {
  const timers = new Set();
  const { setTimeout: set, clearTimeout: clear } = globalThis;
  globalThis.setTimeout = () => { const id = {}; timers.add(id); return id; };
  globalThis.clearTimeout = (id) => timers.delete(id);
  try {
    const listeners = () => window.listeners.length + document.listeners.length;
    const outside = listeners();
    const p = page(inPanel);
    const before = p.grip.listeners.length;
    p.grab(1); p.to(300); p.to(440); run(500);
    p.host.fire("mouseleave");
    p.handle.destroy();
    p.editor.isDestroyed = true;
    assert.equal(frames.size, 0, "frames");
    assert.equal(timers.size, 0, "timers");
    assert.equal(p.grip.listeners.length, before, "on the handle");
    assert.equal(listeners(), outside, "on the page");
    p.drop();
    assert.equal(p.changes, 0);
  } finally {
    Object.assign(globalThis, { setTimeout: set, clearTimeout: clear });
  }
});

// ── as before ───────────────────────────────────────────────────────────────
check("away from the edges nothing scrolls, and the block goes to the nearest place", () => {
  const heights = [40, 0, 0, 120, 1, 30, 200, 0, 60, 45, 0];
  const p = page({ heights, gap: 7 });
  p.grab(3);
  for (let y = 80; y < 520; y += 3) {
    p.to(y);
    let best = { distance: Infinity };
    for (const n of p.nodes.filter((node) => node.el.h)) for (const at of [n.el.top, n.el.top + n.el.h]) if (Math.abs(y - at) < best.distance) best = { at, distance: Math.abs(y - at) };
    assert.equal(p.line, best.at, `pointer at ${y}`);
  }
  assert.equal(p.root.scrollTop, 0);
  assert.equal(frames.size, 0);
  landsAtLine(p, "b3");
});
check("a click opens the menu, and so does a press that moved less than 4 px", () => {
  const p = page(inPanel);
  p.grab(1); p.drop();
  assert.equal(p.menus, 1);
  const at = p.grab(1); p.to(at + 3); p.drop();
  assert.equal(p.menus, 2);
  assert.equal(p.changes, 0);
});
check("500 blocks: a pointer move and a frame measure a handful of them", () => {
  const p = page({ ...inPanel, heights: Array(500).fill(40) });
  p.grab(1); p.to(300);
  reads = 0; p.to(310);
  const move = reads;
  p.to(440); run(500);
  reads = 0; run(10);
  console.log(`      boxes measured with 500 blocks: ${move} on a pointer move, ${reads} on a frame`);
  assert.ok(move <= 30 && reads <= 30, `${move} and ${reads}`);
});

console.log(`drag scroll: ${ran - failures}/${ran} passed`);
if (failures) process.exit(1);
