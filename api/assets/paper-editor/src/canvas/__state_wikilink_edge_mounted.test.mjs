// __state_wikilink_edge_mounted.test.mjs — contract 1.24.0: state().wikilinkAtCaret names the
// document link beside a collapsed caret.
//
// A painted link (un-aliased, its live title differs from its words) is stepped over as one unit,
// so the caret only ever sits at its edges, where state().wikilink is null. wikilinkAtCaret is
// that link: the left neighbour first, then the right; inside a link it equals wikilink.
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

const link = (target, docId) => ({ type: "wikilink", target, docId, children: [{ type: "text", value: target }] });
const BLOCKS = [
  { id: "p1", type: "paragraph", content: [{ type: "text", value: "See " }, link("Plan", "n-plan"), link("Notes", "n-notes"), { type: "text", value: " end." }] },
];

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

const canvas = document.createElement("bp-paper-canvas");
canvas.blocks = JSON.parse(JSON.stringify(BLOCKS));
canvas.wikilinkResolve = (id) => ({ title: { "n-plan": "Roadmap", "n-notes": "Field notes" }[id] });
document.body.appendChild(canvas);
await tick(350);
const editor = canvas._editor;
editor.view.dom.focus();

const posOf = (word) => {
  let at = null;
  editor.state.doc.descendants((n, p) => { if (at == null && n.isText && n.text.includes(word)) at = p + n.text.indexOf(word); return at == null; });
  return at;
};
const select = (from, to = from) => editor.view.dispatch(editor.state.tr.setSelection(TextSelection.create(editor.state.doc, from, to)));
const PLAN = { target: "Plan", docId: "n-plan" };
const NOTES = { target: "Notes", docId: "n-notes" };

try {
  await check("the links are painted with their live titles", () => {
    const labels = [...canvas.querySelectorAll(".bp-wikilink-label")].map((el) => el.textContent);
    assert.deepEqual(labels, ["Roadmap", "Field notes"]);
  });

  await check("state() reports the painted link beside the caret", () => {
    select(posOf("Plan"));
    assert.equal(canvas.state().wikilink, null, "at the left edge the caret is not inside the link");
    assert.deepEqual(canvas.state().wikilinkAtCaret, PLAN, "the right neighbour");
    select(posOf("Notes"));
    assert.deepEqual(canvas.state().wikilinkAtCaret, PLAN, "between two links, the left neighbour first");
    select(posOf(" end."));
    assert.equal(canvas.state().wikilink, null, "at the right edge the caret is not inside the link");
    assert.deepEqual(canvas.state().wikilinkAtCaret, NOTES, "the left neighbour");
  });

  await check("inside a link it equals wikilink; away from links and over a range it is null", () => {
    select(posOf("Plan") + 2);
    assert.deepEqual(canvas.state().wikilink, PLAN);
    assert.deepEqual(canvas.state().wikilinkAtCaret, PLAN);
    select(posOf("See") + 1);
    assert.equal(canvas.state().wikilinkAtCaret, null, "no link beside the caret");
    select(posOf("See"), posOf("Plan"));
    assert.equal(canvas.state().wikilinkAtCaret, null, "a range touching a link is not a caret");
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
