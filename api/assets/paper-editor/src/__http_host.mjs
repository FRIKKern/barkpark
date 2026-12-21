import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { JSDOM } from "jsdom";

const contract = readFileSync(new URL("../EMBED-CONTRACT.md", import.meta.url), "utf8");
const fenced = contract.split("<!-- http-host:begin -->")[1]?.split("<!-- http-host:end -->")[0];
assert.ok(fenced, "EMBED-CONTRACT.md carries the http-host block");
const recipe = fenced.replace(/^\s*```js\s*/, "").replace(/```\s*$/, "");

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
window.Range.prototype.getClientRects ||= () => [];
window.Range.prototype.getBoundingClientRect ||= () => ({ top: 0, left: 0, right: 0, bottom: 0, width: 0, height: 0 });

await import("./index.js");
await import("./canvas/index.js");

const para = (id, text) => ({ id, type: "paragraph", content: [{ type: "text", value: text }] });
const textOf = (block) => (block.content || []).map((n) => n.value).join("");

export { recipe, para, textOf };
