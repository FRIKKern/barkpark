// __mounted_canvas.mjs — a real <bp-paper-canvas> in jsdom, and the gestures its host switch and
// vocabulary tests share: a typed character, a key press and a paste travel ProseMirror's own handlers.
import assert from "node:assert/strict";
import { JSDOM } from "jsdom";

const { window } = new JSDOM("<!doctype html><html><head></head><body></body></html>", { pretendToBeVisual: true, url: "http://localhost/" });
for (const name of [
  "customElements", "CustomEvent", "document", "DOMParser", "Element", "Event", "EventTarget", "HTMLElement",
  "KeyboardEvent", "MouseEvent", "CompositionEvent", "MutationObserver", "Node", "NodeFilter", "Selection", "Text",
]) globalThis[name] = window[name];
globalThis.window = window;
Object.defineProperty(globalThis, "navigator", { configurable: true, value: window.navigator });
globalThis.getComputedStyle = window.getComputedStyle.bind(window);
globalThis.requestAnimationFrame = window.requestAnimationFrame.bind(window);
globalThis.cancelAnimationFrame = window.cancelAnimationFrame.bind(window);
globalThis.CSS ||= { escape: (value) => String(value) };
const BOX = { x: 0, y: 0, top: 0, left: 0, right: 10, bottom: 10, width: 10, height: 10 };
window.Range.prototype.getClientRects = () => [BOX];
window.Range.prototype.getBoundingClientRect = () => BOX;
window.Element.prototype.getClientRects = () => [BOX];
window.HTMLElement.prototype.scrollIntoView = () => {};
window.BP_PAPER_EDITOR_NO_INJECT = true;
await import("./index.js");

export { window };
export const tick = (ms = 0) => new Promise((resolve) => setTimeout(resolve, ms));
export const words = (value) => (value ? [{ type: "text", value }] : []);
export const paragraph = (id, ...content) => ({ id, type: "paragraph", content: content.flatMap((each) => (typeof each === "string" ? words(each) : [each])) });

export async function mount(attributes = {}, blocks = [paragraph("p-1", "")]) {
  const canvas = document.createElement("bp-paper-canvas");
  for (const [name, value] of Object.entries(attributes)) canvas.setAttribute(name, value);
  canvas.blocks = structuredClone(blocks);
  canvas.acknowledgedSaves = true;
  canvas.addEventListener("bp-canvas-ops", (event) => canvas.acknowledgeOps(event.detail.seq, true));
  document.body.append(canvas);
  await tick(30);
  assert.ok(canvas._editor?.view?.dom?.isConnected, "the real editor is mounted");
  return canvas;
}

export const select = (canvas, from, to = from) => canvas._editor.commands.setTextSelection({ from, to });

/** Types as the browser does: each character is offered to the editor's text handlers, then inserted if none took it. */
export function type(canvas, text) {
  for (const char of text) {
    const { view } = canvas._editor;
    const { from, to } = view.state.selection;
    const plain = () => view.state.tr.insertText(char, from, to);
    if (!view.someProp("handleTextInput", (handle) => handle(view, from, to, char, plain))) view.dispatch(plain());
  }
}

/** A keydown on the editor. `reached`: it bubbled out to the page. */
export function press(canvas, key, { code = "", keyCode = 0, ...held } = {}) {
  let reached = false;
  const hear = () => { reached = true; };
  document.addEventListener("keydown", hear);
  const event = new window.KeyboardEvent("keydown", { key, code, keyCode, bubbles: true, cancelable: true, ...held });
  canvas._editor.view.dom.dispatchEvent(event);
  document.removeEventListener("keydown", hear);
  return { prevented: event.defaultPrevented, reached };
}

export function paste(canvas, html, text) {
  const event = new window.Event("paste", { bubbles: true, cancelable: true });
  Object.defineProperty(event, "clipboardData", { value: {
    types: [...(html ? ["text/html"] : []), "text/plain"], files: [],
    getData: (kind) => (kind === "text/html" ? html : kind === "text/plain" ? text : ""),
  } });
  canvas._editor.view.dom.dispatchEvent(event);
}

/** Every run of words in the blocks, in document order, with a line end after each block. */
export function leaves(blocks) {
  const out = [];
  const walk = (node, look) => {
    if (Array.isArray(node)) { for (const each of node) walk(each, look); return; }
    if (!node || typeof node !== "object") return;
    if (typeof node.value === "string") { out.push({ ...look, text: node.value }); return; }
    const next = node.type === "em" ? { ...look, italic: true } : node.type === "link" ? { ...look, href: node.href }
      : node.type === "strong" ? { ...look, bold: true } : look;
    for (const [key, value] of Object.entries(node)) {
      if (key === "text" && typeof value === "string") out.push({ ...next, text: value });
      else if (key !== "attrs") walk(value, next);
    }
  };
  for (const block of blocks) { walk(block, {}); out.push({ text: "\n" }); }
  return out;
}

/** Runs the cases, prints each, and exits 1 when any failed or none ran. */
export async function run(cases) {
  let failed = 0;
  for (const [name, check] of cases) {
    try {
      await check();
      console.log(`PASS  ${name}`);
    } catch (error) {
      failed += 1;
      console.log(`FAIL  ${name}\n      ${String(error.message).replaceAll("\n", "\n      ")}`);
    }
    for (const canvas of document.querySelectorAll("bp-paper-canvas")) canvas.remove();
    await tick();
  }
  console.log(`\n${cases.length - failed} of ${cases.length} passed`);
  process.exit(failed || !cases.length ? 1 : 0);
}
