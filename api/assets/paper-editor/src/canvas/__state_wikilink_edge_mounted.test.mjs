// __state_wikilink_edge_mounted.test.mjs — contract 1.24.0: state().wikilinkAtCaret.
//
// A link painted with its live title is stepped over as one unit, so the caret only stands
// at its edges, where state().wikilink is null. wikilinkAtCaret names the link a collapsed
// caret touches there (the text right before the caret first, then right after it), and is
// wikilink itself when the selection is in a link, so a host's Mod+Enter needs no DOM read.
// Run: node src/canvas/__state_wikilink_edge_mounted.test.mjs   (or: npm test)
import assert from "node:assert/strict";
import { JSDOM } from "jsdom";

const dom = new JSDOM("<!doctype html><html><head></head><body></body></html>", {
  pretendToBeVisual: true,
  url: "http://localhost/",
});
const { window } = dom;
for (const name of [
  "customElements", "CustomEvent", "document", "DOMParser", "Element", "Event",
  "EventTarget", "HTMLElement", "HTMLInputElement", "HTMLTextAreaElement", "HTMLSelectElement",
  "KeyboardEvent", "MouseEvent", "MutationObserver", "Node", "NodeFilter", "Option", "Selection", "Text",
]) {
  globalThis[name] = window[name];
}
globalThis.window = window;
Object.defineProperty(globalThis, "navigator", { configurable: true, value: window.navigator });
globalThis.getComputedStyle = window.getComputedStyle.bind(window);
globalThis.requestAnimationFrame = window.requestAnimationFrame.bind(window);
globalThis.cancelAnimationFrame = window.cancelAnimationFrame.bind(window);
globalThis.CSS ||= { escape: (value) => String(value) };
window.HTMLElement.prototype.scrollIntoView ||= function scrollIntoView() {};
window.BP_PAPER_EDITOR_NO_INJECT = true;
window.Range.prototype.getClientRects ||= () => [];
window.Range.prototype.getBoundingClientRect ||= () => ({ top: 0, left: 0, right: 0, bottom: 0, width: 0, height: 0 });

await import("./index.js");
const { TextSelection } = await import("@tiptap/pm/state");
const tick = (ms = 0) => new Promise((resolve) => setTimeout(resolve, ms));

const link = (target, docId, words = target) => ({ type: "wikilink", target, docId, children: [{ type: "text", value: words }] });
const text = (value) => ({ type: "text", value });
const BLOCKS = [
  { id: "p1", type: "paragraph", content: [text("See "), link("Plan", "n-plan"), text(" and more.")] },
  { id: "p2", type: "paragraph", content: [link("Alpha", "n-alpha"), link("Beta", "n-beta"), text(" tail.")] },
];
const TITLES = { "n-plan": "Roadmap", "n-alpha": "First", "n-beta": "Second" };

let failures = 0;
async function check(name, fn) {
  try {
    await fn();
    console.log(`PASS  ${name}`);
  } catch (e) {
    failures += 1;
    console.log(`FAIL  ${name}\n      ${e.message.split("\n").slice(0, 6).join(" | ")}`);
  }
}

const posOf = (editor, word) => {
  let at = null;
  editor.state.doc.descendants((n, p) => { if (at == null && n.isText && n.text.includes(word)) at = p + n.text.indexOf(word); return at == null; });
  return at;
};
const select = (editor, from, to = from) => editor.view.dispatch(editor.state.tr.setSelection(TextSelection.create(editor.state.doc, from, to)));
const key = (editor, k) => editor.view.dom.dispatchEvent(new window.KeyboardEvent("keydown", { key: k, bubbles: true, cancelable: true }));
const plan = { target: "Plan", docId: "n-plan" };

const canvas = document.createElement("bp-paper-canvas");
canvas.blocks = JSON.parse(JSON.stringify(BLOCKS));
canvas.wikilinkResolve = (id) => (TITLES[id] ? { title: TITLES[id] } : null);
document.body.appendChild(canvas);
await tick(350);
await tick(20);
const editor = canvas._editor;
editor.commands.focus();

try {
  await check("state() reports the painted link beside the caret", () => {
    assert.ok(canvas.querySelector('span[data-wikilink][docid="n-plan"] .bp-wikilink-label'), "the link is painted with its live title");
    const from = posOf(editor, "Plan");
    const to = from + "Plan".length;
    select(editor, to);
    assert.equal(canvas.state().wikilink, null, "at its end the caret is not in the link");
    assert.deepEqual(canvas.state().wikilinkAtCaret, plan, "the link right before the caret");
    key(editor, "ArrowLeft");
    assert.equal(editor.state.selection.head, from, "an arrow steps over the painted link");
    assert.equal(canvas.state().wikilink, null, "at its start the caret is not in the link");
    assert.deepEqual(canvas.state().wikilinkAtCaret, plan, "the link right after the caret");
  });

  await check("between two links the one before the caret wins", () => {
    select(editor, posOf(editor, "Beta"));
    assert.deepEqual(canvas.state().wikilinkAtCaret, { target: "Alpha", docId: "n-alpha" });
  });

  await check("inside a link it is wikilink; away from any link it is null", () => {
    const from = posOf(editor, "Plan");
    select(editor, from + 2);
    assert.deepEqual(canvas.state().wikilink, plan);
    assert.deepEqual(canvas.state().wikilinkAtCaret, plan);
    select(editor, posOf(editor, "more"));
    assert.equal(canvas.state().wikilinkAtCaret, null);
  });

  await check("a selection that ends beside a link names no link", () => {
    const from = posOf(editor, "See");
    select(editor, from, posOf(editor, "Plan"));
    assert.equal(canvas.state().wikilink, null);
    assert.equal(canvas.state().wikilinkAtCaret, null);
  });
} finally {
  canvas.remove();
}

if (failures > 0) {
  console.log(`\n${failures} failing check(s)`);
  process.exit(1);
}
console.log("\nstate wikilink edge mounted: all checks passed");
process.exit(0);
