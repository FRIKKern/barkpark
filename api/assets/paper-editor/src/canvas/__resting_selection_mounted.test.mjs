// Mounted regression for task-a4a6773110a20b23: typing into a freshly hydrated canvas must never
// replace the whole run.
//
// Studio mounts <bp-paper-canvas> empty and assigns `blocks` afterwards. The empty mount starts
// with an AllSelection, and a whole-document setContent maps an AllSelection to itself, so the
// canvas rested with the ENTIRE run selected. Any focus that arrives without a fresh DOM caret
// then typed over the run:
//   - keyboard focus (Tab into the canvas): ProseMirror's focus handler writes the state
//     selection into the DOM, so the whole run is highlighted and the first key replaces it;
//   - a click followed by a key before Chrome delivers the click's selectionchange (about 36 ms
//     headed, measured): ProseMirror's keypress handler sees a non-text selection and inserts
//     over it. A Playwright click + End + type hits this window; the End key itself is inert.
// Either way the batch was remove-block for every block in the run plus one append-block
// holding the typed text.
//
// The gesture below types the way a browser does: keydown, keypress, and, when ProseMirror does
// not take the key, the browser's default insertion at the DOM caret.

import assert from "node:assert/strict";
import { JSDOM } from "jsdom";

const dom = new JSDOM("<!doctype html><html><head></head><body></body></html>", {
  pretendToBeVisual: true,
  url: "http://localhost/",
});
const { window } = dom;
for (const name of [
  "customElements", "CustomEvent", "document", "DOMParser", "Element", "Event",
  "EventTarget", "HTMLElement", "KeyboardEvent", "MutationObserver", "Node",
  "NodeFilter", "Selection", "Text",
]) {
  globalThis[name] = window[name];
}
globalThis.window = window;
Object.defineProperty(globalThis, "navigator", { configurable: true, value: window.navigator });
globalThis.getComputedStyle = window.getComputedStyle.bind(window);
globalThis.requestAnimationFrame = window.requestAnimationFrame.bind(window);
globalThis.cancelAnimationFrame = window.cancelAnimationFrame.bind(window);
globalThis.CSS ||= { escape: (value) => String(value) };
window.BP_PAPER_EDITOR_NO_INJECT = true;
// jsdom has no layout; ProseMirror's scrollToSelection only needs rects to exist.
window.Range.prototype.getClientRects = () => [];
window.Range.prototype.getBoundingClientRect = () => ({ top: 0, left: 0, right: 0, bottom: 0 });

const { AllSelection } = await import("@tiptap/pm/state");
await import("./index.js");
const { DEBOUNCE_MS } = await import("../contract.js");

const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const RUN = [
  { id: "bc-h", type: "heading", level: 1, text: "Canvas end check" },
  { id: "bc-p", type: "paragraph", content: [{ type: "text", value: "Intro paragraph." }] },
];

// Studio's order: mount first, hydrate the run afterwards.
async function mountHydrated() {
  const canvas = document.createElement("bp-paper-canvas");
  canvas.acknowledgedSaves = true;
  const batches = [];
  canvas.addEventListener("bp-canvas-ops", (event) => batches.push(event.detail));
  document.body.appendChild(canvas);
  await wait(20);
  canvas.blocks = RUN.map((block) => structuredClone(block));
  await wait(20);
  return { canvas, batches, view: canvas._editor.view };
}

function textNodeAtCaret() {
  const sel = window.getSelection();
  let node = sel.focusNode;
  let offset = sel.focusOffset;
  if (node && node.nodeType !== 3) {
    const child = node.childNodes[offset] || node.childNodes[offset - 1];
    if (child && child.nodeType === 3) {
      offset = child === node.childNodes[offset] ? 0 : child.data.length;
      node = child;
    }
  }
  assert.ok(node && node.nodeType === 3, `the DOM caret sits in a text node (focus ${sel.focusNode && sel.focusNode.nodeName}:${sel.focusOffset}, ${sel.focusNode && sel.focusNode.outerHTML || sel.focusNode && sel.focusNode.data})`);
  return { node, offset };
}

async function typeLikeBrowser(view, text) {
  for (const ch of text) {
    const init = { key: ch, keyCode: ch.charCodeAt(0), charCode: ch.charCodeAt(0), bubbles: true, cancelable: true };
    const down = new window.KeyboardEvent("keydown", { ...init, charCode: 0 });
    view.dom.dispatchEvent(down);
    if (down.defaultPrevented) continue;
    const press = new window.KeyboardEvent("keypress", init);
    view.dom.dispatchEvent(press);
    if (press.defaultPrevented) continue;
    const { node, offset } = textNodeAtCaret();
    node.insertData(offset, ch);
    window.getSelection().collapse(node, offset + 1);
    await wait(0);
  }
}

function describe(batches) {
  return JSON.stringify(batches.map((batch) => batch.ops));
}

function assertNothingRemoved(batches, label) {
  const ops = batches.flatMap((batch) => batch.ops);
  assert.ok(ops.length > 0, `${label}: the typing emitted a batch`);
  assert.deepEqual(ops.filter((op) => op.op === "remove-block"), [], `${label}: no block is removed; batches ${describe(batches)}`);
  assert.deepEqual(ops.filter((op) => op.op === "append-block" || op.op === "insert-after"), [], `${label}: no block is added; batches ${describe(batches)}`);
}

let failed = 0;
async function check(name, fn) {
  try { await fn(); console.log(`PASS ${name}`); }
  catch (error) { failed += 1; console.log(`FAIL ${name}\n  ${error.message}`); }
}

await check("a hydrated canvas does not rest with the whole run selected", async () => {
  const { canvas } = await mountHydrated();
  try {
    const selection = canvas._editor.state.selection;
    assert.equal(selection instanceof AllSelection, false, `resting selection is ${JSON.stringify(selection.toJSON())}`);
    assert.equal(selection.empty, true, "the resting selection is a collapsed caret");
  } finally { canvas.remove(); }
});

await check("click at the end of a paragraph, then type before selectionchange: the text lands at the click", async () => {
  const { canvas, batches, view } = await mountHydrated();
  try {
    // The click: Chrome moves the DOM caret and focuses the editor; its selectionchange has not
    // been delivered yet when the first key arrives (the race a fast synthetic driver wins).
    const intro = [...view.dom.querySelectorAll("p")].find((p) => p.textContent === "Intro paragraph.");
    const text = intro.firstChild;
    view.dom.focus();
    window.getSelection().collapse(text, text.data.length);
    await typeLikeBrowser(view, " X");
    await wait(DEBOUNCE_MS + 100);
    assertNothingRemoved(batches, "click-then-type");
    const patches = batches.flatMap((batch) => batch.ops).filter((op) => op.op === "patch-block");
    assert.deepEqual(patches.map((op) => op.id), ["bc-p"], `only the clicked paragraph changes; batches ${describe(batches)}`);
    assert.equal(patches[0].patch.content.map((node) => node.value).join(""), "Intro paragraph. X");
  } finally { canvas.remove(); }
});

await check("Tab into the canvas, then type: nothing is removed and the text lands at the caret", async () => {
  const { canvas, batches, view } = await mountHydrated();
  try {
    window.getSelection().removeAllRanges();
    view.dom.focus();
    // ProseMirror's focus handler writes the state selection into the DOM 20 ms after focus.
    await wait(60);
    assert.equal(window.getSelection().isCollapsed, true, `focus does not highlight the run: "${window.getSelection()}"`);
    await typeLikeBrowser(view, " X");
    await wait(DEBOUNCE_MS + 100);
    assertNothingRemoved(batches, "tab-then-type");
    const blocks = canvas._editor.getJSON().content.map((node) => (node.content || []).map((t) => t.text).join(""));
    assert.deepEqual(blocks, [" XCanvas end check", "Intro paragraph."], "the text lands at the resting caret, the run's start");
  } finally { canvas.remove(); }
});

// An author's select-all is kept through what follows it; loading a page is not.
const all = (canvas) => canvas._editor.state.selection instanceof AllSelection;
const text = (canvas) => canvas._editor.getJSON().content.map((node) => (node.content || []).map((t) => t.text).join(""));
const marks = (canvas) => canvas._editor.getJSON().content.map((node) => (node.content || []).map((t) => (t.marks || []).map((m) => m.type).sort().join("+")).join());
for (const [name, run] of [
  ["bold", (e) => e.commands.toggleBold()], ["italic", (e) => e.commands.toggleItalic()], ["alignment", (e) => e.commands.setTextAlign("center")],
  ["a heading", (e) => e.commands.setHeading({ level: 2 })], ["a list", (e) => e.commands.toggleBulletList()],
]) await check(`select all, then ${name}: all is still selected`, async () => {
  const { canvas } = await mountHydrated();
  try {
    canvas._editor.commands.selectAll();
    assert.equal(run(canvas._editor), true);
    assert.equal(all(canvas), true);
  } finally { canvas.remove(); }
});
await check("select all, bold, italic: both, on every word, and undo takes them back", async () => {
  const { canvas } = await mountHydrated();
  try {
    canvas._editor.commands.selectAll();
    canvas._editor.commands.toggleBold();
    canvas._editor.commands.toggleItalic();
    assert.deepEqual(marks(canvas), ["bold+italic", "bold+italic"]);
    canvas.undo();
    canvas.undo();
    assert.deepEqual([marks(canvas), all(canvas)], [["", ""], true]);
  } finally { canvas.remove(); }
});
// Another person's edit: everything falls to a caret, so the next key deletes nothing. The expected pages and
// carets are what 18ee0615, the version before an author's select-all was kept, gives for the same input.
const said = (id, value) => ({ id, type: "paragraph", content: [{ type: "text", value }] });
const [ONE, TWO, THREE, THEIRS, EXTRA] = [said("b-0", "One first"), said("b-1", "Two mid"), said("b-2", "Three last"), said("theirs", "Theirs"), said("extra", "Extra")];
const RULE = { id: "d-0", type: "divider" };
const PICTURE = { id: "i-0", type: "image", src: "/x.png", alt: "x" };
const ARRIVALS = [
  ["a page of one divider gets a paragraph first", [RULE], [[THEIRS, RULE]]],
  ["a page of one divider gets a paragraph last", [RULE], [[RULE, THEIRS]]],
  ["a page of one image gets a paragraph first", [PICTURE], [[THEIRS, PICTURE]]],
  ["a page of one image gets a paragraph last", [PICTURE], [[PICTURE, THEIRS]]],
  ["a page of one image becomes a paragraph", [PICTURE], [[THEIRS]]],
  ["the last block is swapped for two", [ONE, TWO, THREE], [[ONE, TWO, THEIRS, EXTRA]]],
  ["the first block is swapped", [ONE, TWO, THREE], [[THEIRS, TWO, THREE]]],
  ["two edits in a row, the second before the first word", [ONE, TWO], [[ONE, TWO, THEIRS], [said("b-0", "Beta One first"), TWO, THEIRS]]],
];
const BEFORE = {
  "idle": {
    "a page of one divider gets a paragraph first": [["Theirs", "divider"], {"type": "text", "anchor": 1, "head": 1}, ["kTheirs", "divider"]],
    "a page of one divider gets a paragraph last": [["divider", "Theirs"], {"type": "text", "anchor": 2, "head": 2}, ["divider", "kTheirs"]],
    "a page of one image gets a paragraph first": [["Theirs", "bpImage"], {"type": "text", "anchor": 1, "head": 1}, ["kTheirs", "bpImage"]],
    "a page of one image gets a paragraph last": [["bpImage", "Theirs"], {"type": "text", "anchor": 2, "head": 2}, ["bpImage", "kTheirs"]],
    "a page of one image becomes a paragraph": [["Theirs"], {"type": "text", "anchor": 1, "head": 1}, ["kTheirs"]],
    "the last block is swapped for two": [["One first", "Two mid", "Theirs", "Extra"], {"type": "text", "anchor": 1, "head": 1}, ["kOne first", "Two mid", "Theirs", "Extra"]],
    "the first block is swapped": [["Theirs", "Two mid", "Three last"], {"type": "text", "anchor": 1, "head": 1}, ["kTheirs", "Two mid", "Three last"]],
    "two edits in a row, the second before the first word": [["Beta One first", "Two mid", "Theirs"], {"type": "text", "anchor": 6, "head": 6}, ["Beta kOne first", "Two mid", "Theirs"]],
  },
  "live, focused": {
    "a page of one divider gets a paragraph first": [["Theirs", "divider"], {"type": "text", "anchor": 1, "head": 1}, ["kTheirs", "divider"]],
    "a page of one divider gets a paragraph last": [["divider", "Theirs"], {"type": "text", "anchor": 2, "head": 2}, ["divider", "kTheirs"]],
    "a page of one image gets a paragraph first": [["Theirs", "bpImage"], {"type": "text", "anchor": 1, "head": 1}, ["kTheirs", "bpImage"]],
    "a page of one image gets a paragraph last": [["bpImage", "Theirs"], {"type": "text", "anchor": 2, "head": 2}, ["bpImage", "kTheirs"]],
    "a page of one image becomes a paragraph": [["bpImage", "Theirs"], {"type": "text", "anchor": 2, "head": 2}, ["bpImage", "kTheirs"]],
    "the last block is swapped for two": [["One first", "Two mid", "Three last", "Theirs", "Extra"], {"type": "text", "anchor": 1, "head": 1}, ["kOne first", "Two mid", "Three last", "Theirs", "Extra"]],
    "the first block is swapped": [["One first", "Theirs", "Two mid", "Three last"], {"type": "text", "anchor": 1, "head": 1}, ["kOne first", "Theirs", "Two mid", "Three last"]],
    "two edits in a row, the second before the first word": [["Beta One first", "Two mid", "Theirs"], {"type": "text", "anchor": 1, "head": 1}, ["kBeta One first", "Two mid", "Theirs"]],
  },
  "live, not focused": {
    "a page of one divider gets a paragraph first": [["Theirs", "divider"], {"type": "text", "anchor": 1, "head": 1}, ["kTheirs", "divider"]],
    "a page of one divider gets a paragraph last": [["divider", "Theirs"], {"type": "text", "anchor": 2, "head": 2}, ["divider", "kTheirs"]],
    "a page of one image gets a paragraph first": [["Theirs", "bpImage"], {"type": "text", "anchor": 1, "head": 1}, ["kTheirs", "bpImage"]],
    "a page of one image gets a paragraph last": [["bpImage", "Theirs"], {"type": "text", "anchor": 2, "head": 2}, ["bpImage", "kTheirs"]],
    "a page of one image becomes a paragraph": [["Theirs"], {"type": "text", "anchor": 1, "head": 1}, ["kTheirs"]],
    "the last block is swapped for two": [["One first", "Two mid", "Theirs", "Extra"], {"type": "text", "anchor": 1, "head": 1}, ["kOne first", "Two mid", "Theirs", "Extra"]],
    "the first block is swapped": [["Theirs", "Two mid", "Three last"], {"type": "text", "anchor": 1, "head": 1}, ["kTheirs", "Two mid", "Three last"]],
    "two edits in a row, the second before the first word": [["Beta One first", "Two mid", "Theirs"], {"type": "text", "anchor": 1, "head": 1}, ["kBeta One first", "Two mid", "Theirs"]],
  },
};
const page = (canvas) => canvas._editor.getJSON().content.map((node) => (node.content || []).map((t) => t.text).join("") || node.type);
for (const mode of ["idle", "live, focused", "live, not focused"]) for (const [name, blocks, steps] of ARRIVALS) {
  await check(`select all, then ${name} (${mode}): the next key deletes nothing`, async () => {
    const { canvas } = await mountHydrated();
    try {
      canvas.blocks = structuredClone(blocks);
      canvas.liveRemote = mode !== "idle";
      if (mode === "live, focused") { canvas._editor.view.focus(); await wait(30); }
      canvas._editor.commands.selectAll();
      for (const step of steps) {
        if (mode === "idle") assert.equal(canvas.applyServerBlocksIfIdle(structuredClone(step)), true);
        else canvas.applyServerBlocks(structuredClone(step));
      }
      const { selection } = canvas._editor.state;
      const arrived = page(canvas);
      canvas._editor.view.dispatch(canvas._editor.state.tr.insertText("k"));
      const typed = page(canvas);
      canvas.undo();
      assert.deepEqual([arrived, selection.toJSON(), typed, page(canvas)], [...BEFORE[mode][name], arrived]);
    } finally { canvas.remove(); }
  });
}
// The same when the edit does not show yet: the author's bold is not saved, so the canvas may hold the edit back.
// What the page is after the author's next step is what 18ee0615 gives.
const press = (view, key, keyCode) => view.dom.dispatchEvent(new window.KeyboardEvent("keydown", { key, code: key, keyCode, bubbles: true, cancelable: true }));
const STEPS = {
  "a key": (view) => view.dispatch(view.state.tr.insertText("k")),
  Backspace: (view) => press(view, "Backspace", 8),
  Enter: (view) => press(view, "Enter", 13),
  paste: (view) => {
    const event = new window.Event("paste", { bubbles: true, cancelable: true });
    Object.defineProperty(event, "clipboardData", { value: { types: ["text/plain"], files: [], getData: (kind) => (kind === "text/plain" ? "PASTED" : "") } });
    view.dom.dispatchEvent(event);
  },
};
const UNSAVED = {
  "changes a word": [ONE, said("b-1", "Two Theirs mid"), THREE],
  "adds a paragraph": [ONE, TWO, THREE, THEIRS],
  "removes a paragraph": [ONE, THREE],
};
const AFTER = {
  "live, focused | not sent | changes a word | a key": ["kOne first", "Two mid", "Three last"],
  "live, focused | not sent | changes a word | Backspace": ["One first", "Two mid", "Three last"],
  "live, focused | not sent | changes a word | Enter": ["paragraph", "One first", "Two mid", "Three last"],
  "live, focused | not sent | changes a word | paste": ["PASTEDOne first", "Two mid", "Three last"],
  "live, focused | not sent | adds a paragraph | a key": ["kOne first", "Two mid", "Three last", "Theirs"],
  "live, focused | not sent | adds a paragraph | Backspace": ["One first", "Two mid", "Three last", "Theirs"],
  "live, focused | not sent | adds a paragraph | Enter": ["paragraph", "One first", "Two mid", "Three last", "Theirs"],
  "live, focused | not sent | adds a paragraph | paste": ["PASTEDOne first", "Two mid", "Three last", "Theirs"],
  "live, focused | not sent | removes a paragraph | a key": ["kOne first", "Two mid", "Three last"],
  "live, focused | not sent | removes a paragraph | Backspace": ["One first", "Two mid", "Three last"],
  "live, focused | not sent | removes a paragraph | Enter": ["paragraph", "One first", "Two mid", "Three last"],
  "live, focused | not sent | removes a paragraph | paste": ["PASTEDOne first", "Two mid", "Three last"],
  "live, focused | sent, not answered | changes a word | a key": ["kOne first", "Two mid", "Three last"],
  "live, focused | sent, not answered | changes a word | Backspace": ["One first", "Two mid", "Three last"],
  "live, focused | sent, not answered | changes a word | Enter": ["paragraph", "One first", "Two mid", "Three last"],
  "live, focused | sent, not answered | changes a word | paste": ["PASTEDOne first", "Two mid", "Three last"],
  "live, focused | sent, not answered | adds a paragraph | a key": ["kOne first", "Two mid", "Three last"],
  "live, focused | sent, not answered | adds a paragraph | Backspace": ["One first", "Two mid", "Three last"],
  "live, focused | sent, not answered | adds a paragraph | Enter": ["paragraph", "One first", "Two mid", "Three last"],
  "live, focused | sent, not answered | adds a paragraph | paste": ["PASTEDOne first", "Two mid", "Three last"],
  "live, focused | sent, not answered | removes a paragraph | a key": ["kOne first", "Two mid", "Three last"],
  "live, focused | sent, not answered | removes a paragraph | Backspace": ["One first", "Two mid", "Three last"],
  "live, focused | sent, not answered | removes a paragraph | Enter": ["paragraph", "One first", "Two mid", "Three last"],
  "live, focused | sent, not answered | removes a paragraph | paste": ["PASTEDOne first", "Two mid", "Three last"],
  "live, not focused | not sent | changes a word | a key": ["kOne first", "Two mid", "Three last"],
  "live, not focused | not sent | changes a word | Backspace": ["One first", "Two mid", "Three last"],
  "live, not focused | not sent | changes a word | Enter": ["paragraph", "One first", "Two mid", "Three last"],
  "live, not focused | not sent | changes a word | paste": ["PASTEDOne first", "Two mid", "Three last"],
  "live, not focused | not sent | adds a paragraph | a key": ["kOne first", "Two mid", "Three last", "Theirs"],
  "live, not focused | not sent | adds a paragraph | Backspace": ["One first", "Two mid", "Three last", "Theirs"],
  "live, not focused | not sent | adds a paragraph | Enter": ["paragraph", "One first", "Two mid", "Three last", "Theirs"],
  "live, not focused | not sent | adds a paragraph | paste": ["PASTEDOne first", "Two mid", "Three last", "Theirs"],
  "live, not focused | not sent | removes a paragraph | a key": ["kOne first", "Two mid", "Three last"],
  "live, not focused | not sent | removes a paragraph | Backspace": ["One first", "Two mid", "Three last"],
  "live, not focused | not sent | removes a paragraph | Enter": ["paragraph", "One first", "Two mid", "Three last"],
  "live, not focused | not sent | removes a paragraph | paste": ["PASTEDOne first", "Two mid", "Three last"],
  "live, not focused | sent, not answered | changes a word | a key": ["kOne first", "Two mid", "Three last"],
  "live, not focused | sent, not answered | changes a word | Backspace": ["One first", "Two mid", "Three last"],
  "live, not focused | sent, not answered | changes a word | Enter": ["paragraph", "One first", "Two mid", "Three last"],
  "live, not focused | sent, not answered | changes a word | paste": ["PASTEDOne first", "Two mid", "Three last"],
  "live, not focused | sent, not answered | adds a paragraph | a key": ["kOne first", "Two mid", "Three last"],
  "live, not focused | sent, not answered | adds a paragraph | Backspace": ["One first", "Two mid", "Three last"],
  "live, not focused | sent, not answered | adds a paragraph | Enter": ["paragraph", "One first", "Two mid", "Three last"],
  "live, not focused | sent, not answered | adds a paragraph | paste": ["PASTEDOne first", "Two mid", "Three last"],
  "live, not focused | sent, not answered | removes a paragraph | a key": ["kOne first", "Two mid", "Three last"],
  "live, not focused | sent, not answered | removes a paragraph | Backspace": ["One first", "Two mid", "Three last"],
  "live, not focused | sent, not answered | removes a paragraph | Enter": ["paragraph", "One first", "Two mid", "Three last"],
  "live, not focused | sent, not answered | removes a paragraph | paste": ["PASTEDOne first", "Two mid", "Three last"],
};
for (const mode of ["live, focused", "live, not focused"]) for (const sent of [false, true]) for (const [edit, theirs] of Object.entries(UNSAVED)) for (const [step, take] of Object.entries(STEPS)) {
  const when = sent ? "sent, not answered" : "not sent";
  await check(`select all, bold (${when}), another person ${edit}, then ${step} (${mode}): as before`, async () => {
    const { canvas } = await mountHydrated();
    try {
      canvas.blocks = structuredClone([ONE, TWO, THREE]);
      canvas.liveRemote = true;
      const { view } = canvas._editor;
      if (mode === "live, focused") { view.focus(); await wait(30); }
      canvas._editor.commands.selectAll();
      canvas._editor.commands.toggleBold();
      if (sent) canvas.flushPendingChanges();
      canvas.applyServerBlocks(structuredClone(theirs));
      assert.equal(canvas._editor.state.selection.empty, true, "a caret");
      take(view);
      assert.deepEqual(page(canvas), AFTER[`${mode} | ${when} | ${edit} | ${step}`]);
    } finally { canvas.remove(); }
  });
}
await check("another person's edit is on hold, then select all and bold: a caret", async () => {
  const { canvas } = await mountHydrated();
  try {
    canvas.blocks = structuredClone([ONE, TWO]);
    canvas.liveRemote = true;
    canvas._editor.commands.setTextSelection(3);
    canvas._editor.commands.insertContent("x");
    canvas.flushPendingChanges();
    canvas.applyServerBlocks(structuredClone([ONE, said("b-1", "Two Theirs mid")]));
    assert.equal(text(canvas).join().includes("Theirs"), false, "it does not show");
    canvas._editor.commands.selectAll();
    canvas._editor.commands.toggleBold();
    assert.equal(canvas._editor.state.selection.empty, true);
  } finally { canvas.remove(); }
});
for (const [name, before] of [
  ["select all", (canvas) => canvas._editor.commands.selectAll()],
  ["focus", (canvas) => canvas._editor.view.focus()],
  ["a first letter", (canvas) => canvas._editor.commands.insertContent("x")],
  ["a first letter and select all", (canvas) => { canvas._editor.commands.insertContent("x"); canvas._editor.commands.selectAll(); }],
]) await check(`slow loading: ${name}, and then the page comes: it rests on a caret`, async () => {
  const canvas = document.createElement("bp-paper-canvas");
  canvas.acknowledgedSaves = true;
  document.body.appendChild(canvas);
  await wait(20);
  try {
    before(canvas);
    canvas.blocks = RUN.map((block) => structuredClone(block));
    await wait(20);
    assert.deepEqual(text(canvas), ["Canvas end check", "Intro paragraph."]);
    assert.equal(canvas._editor.state.selection.empty, true, JSON.stringify(canvas._editor.state.selection));
  } finally { canvas.remove(); }
});
await check("select all, and then another page is loaded into the canvas: it rests on a caret", async () => {
  const { canvas } = await mountHydrated();
  try {
    canvas._editor.commands.selectAll();
    canvas.blocks = [{ id: "other", type: "paragraph", content: [{ type: "text", value: "Another page." }] }];
    await wait(20);
    assert.deepEqual([text(canvas), canvas._editor.state.selection.empty], [["Another page."], true]);
  } finally { canvas.remove(); }
});

if (failed) {
  console.log(`${failed} resting-selection check(s) failed`);
  process.exit(1);
}
console.log("PASS resting selection: typing into a hydrated canvas never replaces the run");
process.exit(0);
