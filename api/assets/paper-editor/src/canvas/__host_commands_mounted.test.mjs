// __host_commands_mounted.test.mjs — the toolbar commands a host runs on
// <bp-paper-canvas> (EMBED-CONTRACT "Toolbar commands"): toggleMark, setBlockStyle,
// toggleList, insertBlock and run, with can(), state() and bp-selection-change.
//
// Mounts the real canvas in jsdom (the __remote_selections_mounted pattern). For
// each command: it applies to the selection, the doc and the emitted ops show it,
// one undo puts it back, state() reports it, and can() refuses what the field's
// vocabulary forbids (the veto would drop it silently).
//
// Run: node src/canvas/__host_commands_mounted.test.mjs   (or: npm test)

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
const rect = { top: 0, left: 0, right: 0, bottom: 0, width: 0, height: 0 };
window.Range.prototype.getClientRects = () => [];
window.Range.prototype.getBoundingClientRect = () => rect;
window.Element.prototype.getClientRects = () => [];
window.HTMLElement.prototype.scrollIntoView ||= function scrollIntoView() {};
window.BP_PAPER_EDITOR_NO_INJECT = true;

await import("../index.js");
const { TextSelection } = await import("@tiptap/pm/state");

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const frame = () => new Promise((resolve) => requestAnimationFrame(() => resolve()));
const twoFrames = async () => { await frame(); await frame(); };
const text = (value) => [{ type: "text", value }];
const BLOCKS = [
  { id: "p-1", type: "paragraph", content: text("Hello world") },
  { id: "p-2", type: "paragraph", content: text("Second line") },
  { id: "l-1", type: "list", items: [{ id: "li-0", text: "one" }, { id: "li-1", text: "two" }] },
];

async function mount({ vocabulary, editable, blocks = BLOCKS } = {}) {
  const canvas = document.createElement("bp-paper-canvas");
  if (vocabulary) canvas.setAttribute("data-vocabulary", JSON.stringify(vocabulary));
  if (editable === false) canvas.setAttribute("editable", "false");
  canvas.blocks = JSON.parse(JSON.stringify(blocks));
  const batches = [];
  const states = [];
  canvas.addEventListener("bp-canvas-ops", (event) => batches.push(event.detail.ops));
  canvas.addEventListener("bp-selection-change", (event) => states.push(event.detail));
  document.body.appendChild(canvas);
  await sleep(350);
  assert.ok(canvas._editor?.view?.dom?.isConnected, "the real editor is mounted");
  return { canvas, editor: canvas._editor, batches, states };
}
function posOfText(editor, needle) {
  let at = null;
  editor.state.doc.descendants((node, pos) => {
    if (at != null) return false;
    if (node.isText && node.text.includes(needle)) at = pos + node.text.indexOf(needle);
    return true;
  });
  assert.notEqual(at, null, `text ${needle} is in the doc`);
  return at;
}
const select = (editor, from, to = from) =>
  editor.view.dispatch(editor.state.tr.setSelection(TextSelection.create(editor.state.doc, from, to)));
const selectText = (editor, needle) => {
  const at = posOfText(editor, needle);
  select(editor, at, at + needle.length);
};
const topTypes = (editor) => { const t = []; editor.state.doc.forEach((n) => t.push(n.type.name)); return t; };
// The ops a command emitted: wait out the canvas's debounce (and history's 500 ms
// grouping, so the next command is its own undo step), then read them.
async function opsAfter(batches, run) {
  const before = batches.length;
  const result = run();
  await sleep(600);
  return { result, ops: batches.slice(before).flat() };
}
// The doc's content: node types, attrs and text, without the ids the canvas mints
// for new nodes outside history (an undone list item may keep its minted id).
const content = (json) => JSON.parse(JSON.stringify(json, (k, v) => (k === "bpId" || k === "bpType" ? undefined : v)));
// One undo step puts the doc back.
async function undoesInOneStep(editor, doc) {
  assert.equal(editor.commands.undo(), true, "undo applies");
  assert.deepEqual(content(editor.getJSON()), content(doc), "one undo puts the doc back");
  await sleep(450);
}

let failed = false;
const mounts = [];
try {
  // ── a paper canvas (no vocabulary) ──────────────────────────────────────────
  const m = await mount();
  mounts.push(m.canvas);
  const { canvas, editor, batches, states } = m;
  for (const name of ["run", "toggleMark", "setBlockStyle", "toggleList", "insertBlock", "can", "state", "undo", "redo"])
    assert.equal(typeof canvas[name], "function", `${name} is public`);
  editor.view.dom.focus();

  // toggleMark: strong, em, code, underline, strike, highlight.
  for (const [mark, tiptap, pd] of [["strong", "bold", "strong"], ["em", "italic", "em"], ["code", "code", "code"], ["underline", "underline", "underline"], ["strike", "strike", "strikethrough"], ["highlight", "highlight", "highlight"]]) {
    selectText(editor, "Hello");
    const doc = editor.getJSON();
    assert.equal(canvas.can("toggleMark", { mark }), true, `can toggleMark ${mark}`);
    const { result, ops } = await opsAfter(batches, () => canvas.toggleMark(mark));
    assert.equal(result, true, `toggleMark ${mark} applied`);
    assert.ok(editor.isActive(tiptap), `${mark} is on the selection`);
    assert.ok(canvas.state().marks.includes(mark), `state().marks has ${mark}`);
    assert.ok(JSON.stringify(ops).includes(`"${pd}"`), `the ${mark} mark is on the wire (${pd})`);
    await undoesInOneStep(editor, doc);
  }

  // toggleMark('link'): set with an href, read back, clear without one.
  selectText(editor, "world");
  assert.equal(canvas.can("toggleMark", { mark: "link" }), false, "no link to clear and no href: cannot");
  const beforeLink = editor.getJSON();
  const linked = await opsAfter(batches, () => canvas.toggleMark("link", { href: "https://example.com/a" }));
  assert.equal(linked.result, true, "link set");
  assert.deepEqual(canvas.state().link, { href: "https://example.com/a" }, "state().link has the href");
  assert.ok(canvas.state().marks.includes("link"), "state().marks has link");
  assert.ok(JSON.stringify(linked.ops).includes("https://example.com/a"), "the link is on the wire");
  selectText(editor, "world");
  assert.equal((await opsAfter(batches, () => canvas.toggleMark("link"))).result, true, "link cleared without an href");
  assert.equal(canvas.state().link, null, "state().link is null again");
  editor.commands.undo();
  await undoesInOneStep(editor, beforeLink);

  // Only the reader's allowlist links: a script or data address leaves no link mark,
  // can() refuses it, and the selection's text is unchanged. Allowed addresses still link.
  for (const bad of ["javascript:alert(1)", " JAVASCRIPT:alert(1)", "data:text/html,<script>alert(1)</script>", "java\tscript:alert(1)", "//evil.example/x"]) {
    selectText(editor, "world");
    const before = editor.getJSON();
    assert.equal(canvas.can("toggleMark", { mark: "link", href: bad }), false, `can() refuses ${JSON.stringify(bad)}`);
    assert.equal(canvas.toggleMark("link", { href: bad }), false, `toggleMark refuses ${JSON.stringify(bad)}`);
    assert.equal(editor.isActive("link"), false, `no link mark for ${JSON.stringify(bad)}`);
    assert.deepEqual(editor.getJSON(), before, `the doc is unchanged for ${JSON.stringify(bad)}`);
  }
  // The format bubble's link row sets links through the same applyLink.
  selectText(editor, "world");
  const beforeBubble = editor.getJSON();
  assert.ok(canvas._bubble, "the canvas has its format bubble");
  canvas._bubble._applyLink(" JAVASCRIPT:alert(1)");
  assert.equal(editor.isActive("link"), false, "the bubble's link row refuses a script address too");
  assert.deepEqual(editor.getJSON(), beforeBubble);
  for (const good of ["https://example.com/b", "mailto:a@example.com", "tel:+4712345678", "/papers/x", "#top"]) {
    selectText(editor, "world");
    const before = editor.getJSON();
    assert.equal(canvas.can("toggleMark", { mark: "link", href: good }), true, `can() allows ${good}`);
    assert.equal((await opsAfter(batches, () => canvas.toggleMark("link", { href: good }))).result, true, `toggleMark links ${good}`);
    assert.deepEqual(canvas.state().link, { href: good }, `the link is ${good}`);
    await undoesInOneStep(editor, before);
  }

  // setBlockStyle: h2, back to normal, blockquote (same block id, text kept).
  select(editor, posOfText(editor, "Second") + 2);
  let doc = editor.getJSON();
  let step = await opsAfter(batches, () => canvas.setBlockStyle("h2"));
  assert.equal(step.result, true, "setBlockStyle h2 applied");
  assert.equal(editor.state.selection.$from.parent.type.name, "heading");
  assert.equal(canvas.state().blockStyle, "h2", "state().blockStyle is h2");
  assert.ok(step.ops.some((op) => op.block && op.block.type === "heading" && op.block.level === 2), "a level-2 heading is on the wire");
  await undoesInOneStep(editor, doc);
  select(editor, posOfText(editor, "Second") + 2);
  doc = editor.getJSON();
  step = await opsAfter(batches, () => canvas.setBlockStyle("blockquote"));
  assert.equal(step.result, true, "setBlockStyle blockquote applied");
  assert.equal(editor.state.doc.child(1).type.name, "blockquote", "the block is a quote");
  assert.equal(editor.state.doc.child(1).attrs.bpId, "p-2", "the quote keeps the block's id");
  assert.equal(editor.state.doc.child(1).textContent, "Second line", "and its text");
  assert.equal(canvas.state().blockStyle, "blockquote");
  assert.equal((await opsAfter(batches, () => canvas.setBlockStyle("normal"))).result, true, "back to a paragraph");
  assert.equal(editor.state.doc.child(1).type.name, "paragraph");
  assert.equal(editor.state.doc.child(1).attrs.bpId, "p-2", "still the same block");
  editor.commands.undo();
  await undoesInOneStep(editor, doc);
  assert.equal(canvas.can("setBlockStyle", { style: "h7" }), false, "an unknown style cannot");

  // toggleList: bullet on a paragraph, number keeps the list's id, number again lifts it out.
  select(editor, posOfText(editor, "Second") + 2);
  doc = editor.getJSON();
  step = await opsAfter(batches, () => canvas.toggleList("bullet"));
  assert.equal(step.result, true, "toggleList bullet applied");
  assert.equal(canvas.state().list, "bullet", "state().list is bullet");
  assert.ok(step.ops.some((op) => op.block && op.block.type === "list"), "a list is on the wire");
  await undoesInOneStep(editor, doc);
  select(editor, posOfText(editor, "two") + 1);
  doc = editor.getJSON();
  assert.equal((await opsAfter(batches, () => canvas.toggleList("number"))).result, true, "the list becomes numbered");
  assert.equal(editor.state.doc.child(2).type.name, "orderedList");
  assert.equal(editor.state.doc.child(2).attrs.bpId, "l-1", "the numbered list keeps the list's id");
  assert.equal(canvas.state().list, "number");
  select(editor, posOfText(editor, "two") + 1);
  assert.equal((await opsAfter(batches, () => canvas.toggleList("number"))).result, true, "the same kind again lifts the item out");
  assert.equal(canvas.state().list, null, "no longer in a list");
  editor.commands.undo();
  await undoesInOneStep(editor, doc);

  // insertBlock: a callout after the caret's block, one undo step.
  select(editor, posOfText(editor, "Hello") + 1);
  doc = editor.getJSON();
  assert.equal(canvas.can("insertBlock", { type: "callout" }), true, "can insert a callout");
  assert.equal(canvas.can("insertBlock", { type: "no-such-type" }), false, "an unknown type cannot");
  step = await opsAfter(batches, () => canvas.insertBlock("callout"));
  assert.equal(step.result, true, "insertBlock callout applied");
  assert.equal(topTypes(editor)[1], "callout", "the callout lands after the caret's block");
  assert.equal(editor.state.doc.child(0).textContent, "Hello world", "the caret's block keeps its text");
  assert.ok(step.ops.some((op) => op.block && op.block.type === "callout"), "a callout is on the wire");
  await undoesInOneStep(editor, doc);
  select(editor, posOfText(editor, "Hello") + 1);
  doc = editor.getJSON();
  assert.equal(canvas.insertBlock("heading", { level: 3 }), true, "insertBlock heading with a level");
  assert.equal(editor.state.doc.child(1).type.name, "heading");
  assert.equal(editor.state.doc.child(1).attrs.level, 3, "at the level asked for");
  await undoesInOneStep(editor, doc);

  // run(command, args) is the same dispatch.
  selectText(editor, "Hello");
  doc = editor.getJSON();
  assert.equal(canvas.run("toggleMark", { mark: "strong" }), true, "run toggleMark");
  assert.ok(editor.isActive("bold"));
  await undoesInOneStep(editor, doc);
  assert.equal(canvas.run("nope", {}), false, "an unknown command is false");

  // state() and bp-selection-change: one event per frame, detail = state().
  await twoFrames();
  states.length = 0;
  select(editor, posOfText(editor, "Hello") + 1);
  select(editor, posOfText(editor, "Second") + 1);
  select(editor, posOfText(editor, "one") + 1);
  assert.equal(states.length, 0, "nothing before the frame");
  await twoFrames();
  assert.equal(states.length, 1, "one event for three synchronous moves");
  assert.deepEqual(states[0], canvas.state(), "detail equals state()");
  assert.deepEqual(states[0], { marks: [], blockStyle: "normal", list: "bullet", link: null, wikilink: null, selection: { empty: true, inBlockType: "list" } });
  select(editor, posOfText(editor, "one") + 1);
  await twoFrames();
  assert.equal(states.length, 1, "an unchanged state is not re-emitted");
  editor.commands.toggleBold(); // a stored mark: no selection change, still a state change
  await twoFrames();
  assert.equal(states.length, 2, "a stored mark is a state change");
  assert.deepEqual(states[1].marks, ["strong"]);
  assert.ok(states[1].selection && states[1].selection.empty === true);

  // ── a field canvas: can() answers the vocabulary ────────────────────────────
  const f = await mount({ vocabulary: { styles: ["normal", "h2", "blockquote"], lists: ["bullet"], marks: ["strong"] } });
  mounts.push(f.canvas);
  selectText(f.editor, "Hello");
  assert.equal(f.canvas.can("toggleMark", { mark: "strong" }), true, "a declared mark can");
  assert.equal(f.canvas.can("toggleMark", { mark: "em" }), false, "an undeclared mark cannot");
  doc = f.editor.getJSON();
  assert.equal(f.canvas.toggleMark("em"), false, "and does not apply");
  assert.deepEqual(f.editor.getJSON(), doc, "the doc is unchanged");
  assert.equal(f.canvas.can("setBlockStyle", { style: "h2" }), true);
  assert.equal(f.canvas.can("setBlockStyle", { style: "h1" }), false, "an undeclared heading level cannot");
  assert.equal(f.canvas.can("toggleList", { kind: "bullet" }), true);
  assert.equal(f.canvas.can("toggleList", { kind: "number" }), false, "an undeclared list kind cannot");
  assert.equal(f.canvas.can("insertBlock", { type: "callout" }), false, "a block the field does not declare cannot be inserted");
  // A field's blockquote style is the pullquote (quoteTypeFor), as `> ` makes.
  select(f.editor, posOfText(f.editor, "Second") + 2);
  assert.equal(f.canvas.setBlockStyle("blockquote"), true);
  assert.equal(f.editor.state.doc.child(1).type.name, "pullquote", "the field's quote is its pullquote");
  assert.equal(f.editor.state.doc.child(1).attrs.bpId, "p-2", "same block");
  assert.equal(f.canvas.state().blockStyle, "blockquote");

  // ── 1.10.0: undo / redo and bp-canvas-history ───────────────────────────────
  const h = await mount();
  mounts.push(h.canvas);
  const hist = [];
  h.canvas.addEventListener("bp-canvas-history", (event) => hist.push(event.detail));
  assert.equal(h.canvas.can("undo"), false, "a fresh canvas has nothing to undo");
  select(h.editor, posOfText(h.editor, "world") + 5);
  h.editor.commands.insertContent("!");
  assert.deepEqual(hist.at(-1), { kind: "step", count: 1, undo: 1, redo: 0 }, "a new step is reported at once");
  await sleep(600);
  h.editor.commands.insertContent("?");
  assert.deepEqual(hist.at(-1), { kind: "step", count: 1, undo: 2, redo: 0 }, "500 ms later, a second step");
  assert.equal(h.canvas.can("undo"), true);
  assert.equal(h.canvas.undo(), true, "undo() applies one step");
  assert.deepEqual(hist.at(-1), { kind: "undo", count: 1, undo: 1, redo: 1 }, "an undo");
  assert.equal(h.editor.state.doc.child(0).textContent, "Hello world!");
  assert.equal(h.canvas.can("redo"), true);
  assert.equal(h.canvas.run("redo"), true, "run('redo') applies one step");
  assert.deepEqual(hist.at(-1), { kind: "redo", count: 1, undo: 2, redo: 0 }, "a redo");
  assert.equal(h.editor.state.doc.child(0).textContent, "Hello world!?");
  assert.equal(h.canvas.redo(), false, "nothing left to redo");
  // A step typed right after an undo: the same depths as a redo (undo +1, redo to 0), said apart.
  assert.equal(h.canvas.undo(), true);
  await sleep(600);
  h.editor.commands.insertContent("#");
  assert.deepEqual(hist.at(-1), { kind: "step", count: 1, undo: 2, redo: 0 }, "a step after an undo is a step, not a redo");

  const locked = await mount({ blocks: [BLOCKS[0], { ...BLOCKS[1], locked: true }, BLOCKS[2]] });
  mounts.push(locked.canvas);
  assert.equal(locked.canvas.can("moveBlock", { from: 0, to: 2 }), false, "a move cannot displace a lock");
  assert.equal(locked.canvas.run("moveBlock", { from: 1, to: 2 }), false, "a locked block cannot move");

  const menu = await mount();
  mounts.push(menu.canvas);
  const { canvas: host, editor: prose } = menu;
  const offers = [];
  document.body.addEventListener("bp-canvas-slash-menu", (event) => {
    if (event.target !== host) return;
    event.preventDefault();
    offers.push(event);
  });
  host.setAttribute("slash-menu", "host");
  prose.chain().focus().setTextSelection(12).splitBlock().insertContent("/head").run();
  assert.equal(offers.length, 1, "the host gets the typed slash query");
  assert.equal(document.querySelector(".bp-slash-menu"), null);
  assert.equal(offers[0].composed, true);
  const first = offers[0].detail;
  assert.equal(first.query, "head");
  assert.equal(first.items[0].label, "Heading 1");
  prose.commands.insertContent("ing 2");
  assert.ok(first.signal.aborted);
  first.items[0].choose();
  assert.equal(prose.state.doc.child(1).textContent, "/heading 2", "a stale pick does nothing");
  offers.at(-1).detail.items[0].choose();
  assert.equal(prose.state.doc.child(1).attrs.level, 2);
  assert.ok(offers.at(-1).detail.signal.aborted);
  assert.equal(host.can("moveBlock", { from: 0, to: -1 }), false);
  assert.equal(host.run("moveBlock", { from: 1, to: 0 }), true);
  assert.equal(prose.state.doc.firstChild.attrs.level, 2);
  assert.equal(host.can("table", { action: "addRow" }), false);
  assert.equal(host.insertBlock("table"), true);
  const table = () => {
    let result;
    prose.state.doc.forEach((node, pos) => {
      if (node.type.name === "bpTable") result = { node, pos };
    });
    return result;
  };
  select(prose, table().pos + 3);
  assert.equal(host.can("table", { action: "removeRow" }), false);
  assert.equal(host.run("table", { action: "addRow" }), true);
  assert.equal(table().node.childCount, 3);
  assert.equal(host.run("table", { action: "addCol" }), true);
  assert.equal(table().node.firstChild.childCount, 3);
  assert.equal(host.run("table", { action: "removeCol" }), true);
  // 1.28.0: they act where the caret is, and the header row is not one of the rows to remove.
  assert.equal(host.can("table", { action: "removeRow" }), false);
  select(prose, table().pos + table().node.firstChild.nodeSize + 3);
  assert.equal(host.run("table", { action: "removeRow" }), true);
  assert.equal(table().node.childCount, 2);
  assert.equal(table().node.firstChild.childCount, 2);
  assert.equal(host.run("table", { action: "unknown" }), false);

  // ── read-only and unmounted: false ──────────────────────────────────────────
  const r = await mount({ editable: false });
  mounts.push(r.canvas);
  selectText(r.editor, "Hello");
  assert.equal(r.canvas.can("toggleMark", { mark: "strong" }), false, "read-only: cannot");
  assert.equal(r.canvas.toggleMark("strong"), false, "read-only: does nothing");
  assert.equal(r.canvas.run("moveBlock", { from: 0, to: 1 }), false);
  assert.equal(r.canvas.can("undo"), false, "read-only: no undo");
  assert.equal(r.canvas.undo(), false, "read-only: undo does nothing");
  const loose = document.createElement("bp-paper-canvas");
  assert.equal(loose.toggleMark("strong"), false, "unmounted: false");
  assert.deepEqual(loose.state(), { marks: [], blockStyle: null, list: null, link: null, wikilink: null, selection: { empty: true, inBlockType: null } }, "unmounted: the empty state");

  console.log("PASS host_commands: toggleMark, setBlockStyle, toggleList, insertBlock, moveBlock, table, host slash choices, run; can() honours the vocabulary; state() and bp-selection-change; undo/redo and bp-canvas-history");
} catch (error) {
  failed = true;
  throw error;
} finally {
  for (const c of mounts) c.remove();
  dom.window.close();
  if (failed) process.exitCode = 1;
}
