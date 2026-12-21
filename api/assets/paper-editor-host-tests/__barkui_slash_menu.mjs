// From api/ with both packages installed: node assets/paper-editor-host-tests/__barkui_slash_menu.mjs
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { JSDOM, VirtualConsole } from "./jsdom.mjs";
import { applyOps } from "../paper-editor/src/canvas/patch-fold.js";

const errors = [];
const consoleForDom = new VirtualConsole();
consoleForDom.on("jsdomError", (error) => {
  // jsdom 25 cannot parse the SDK's CSS layers.
  if (error.type !== "css parsing") errors.push(error);
});
const { window } = new JSDOM("<!doctype html><body></body>", {
  url: "http://localhost/", pretendToBeVisual: true, virtualConsole: consoleForDom,
});
globalThis.window = window;
for (const name of [
  "AbortController", "AbortSignal", "customElements", "CustomEvent", "document", "DOMParser",
  "Document", "Element", "Event", "EventTarget", "HTMLElement", "HTMLInputElement", "HTMLTextAreaElement",
  "KeyboardEvent", "MutationObserver", "Node", "NodeFilter", "Selection", "ShadowRoot", "Text",
]) globalThis[name] = window[name];
Object.defineProperty(globalThis, "navigator", { configurable: true, value: window.navigator });
globalThis.getComputedStyle = window.getComputedStyle.bind(window);
globalThis.requestAnimationFrame = window.requestAnimationFrame.bind(window);
globalThis.cancelAnimationFrame = window.cancelAnimationFrame.bind(window);
globalThis.CSS ||= { escape: String };
Element.prototype.getAnimations ||= () => [];
Element.prototype.scrollIntoView ||= () => {};
window.Range.prototype.getClientRects ||= () => [];
window.Range.prototype.getBoundingClientRect ||= () => new window.DOMRect();
window.BP_PAPER_EDITOR_NO_INJECT = true;
await import("../../priv/static/assets/bp-paper-editor.bundle.js");
const { attachSlashMenu } = await import("../../../js/packages/barkui/editor/slash-menu.mjs");

const canvas = document.createElement("bp-paper-canvas");
const blocks = [{ id: "start", type: "paragraph", content: [{ type: "text", value: "Alpha" }] }];
const ops = [];
canvas.blocks = structuredClone(blocks);
canvas.addEventListener("bp-canvas-ops", (event) => ops.push(...event.detail.ops));
const detach = attachSlashMenu(canvas);
const tick = () => new Promise((resolve) => setTimeout(resolve, 30));
try {
  document.body.append(canvas);
  await tick();
  const editor = canvas._editor; // Test driver only. The menu never receives the editor.
  const key = (key) => editor.view.dom.dispatchEvent(new KeyboardEvent("keydown", { key, bubbles: true, cancelable: true }));
  editor.chain().focus().setTextSelection(6).splitBlock().insertContent("/").run();
  await tick();
  assert.deepEqual(errors, []);
  assert.equal(document.querySelector(".bp-slash-menu"), null);
  assert.equal(document.querySelector("ui-trigger-menu")?.api.isOpen(), true);
  const labels = () => Array.from(document.querySelectorAll("ui-trigger-menu-item"), (el) => el.textContent);
  assert.ok(!labels().includes("Sheet"));
  canvas.setAttribute("data-paper-packs", '["sheets"]');
  await tick();
  assert.ok(labels().includes("Sheet"));
  canvas.removeAttribute("data-paper-packs");
  await tick();
  assert.ok(!labels().includes("Sheet"));
  editor.commands.insertContent("head");
  await tick();
  assert.deepEqual(labels().slice(0, 2), ["Heading 1", "Heading 2"]);
  key("ArrowDown");
  key("Enter");
  await tick();
  assert.deepEqual(errors, []);
  assert.equal(document.querySelector("ui-trigger-menu"), null);
  editor.commands.insertContent("Typed heading");
  canvas.flushPendingChanges();
  await tick();
  const doc = { packs: [], blocks: applyOps(blocks, ops) };
  assert.equal(doc.blocks.length, 2);
  assert.equal(doc.blocks[0].content[0].value, "Alpha");
  assert.equal(doc.blocks[1].type, "heading");
  assert.equal(doc.blocks[1].level, 2);
  assert.equal(doc.blocks[1].text, "Typed heading");
  execFileSync("mix", ["run", "--no-start", "-e",
    ":ok = IO.read(:stdio, :eof) |> Jason.decode!() |> Barkpark.PortableDoc.Validate.validate()"],
    { env: { ...process.env, MIX_ENV: "test" }, input: JSON.stringify(doc), stdio: ["pipe", "inherit", "inherit"] });
  editor.chain().splitBlock().insertContent("/no-such-row").run();
  await tick();
  assert.equal(document.querySelector("ui-trigger-menu-item[aria-disabled=true]")?.textContent, "No blocks match");
  key("Escape");
  await tick();
  assert.equal(document.querySelector("ui-trigger-menu"), null);
  assert.equal(editor.state.selection.$from.parent.textContent, "/no-such-row");
  editor.commands.insertContent("x");
  await tick();
  assert.ok(document.querySelector("ui-trigger-menu"));
  detach();
  assert.equal(document.querySelector("ui-trigger-menu"), null);
  assert.equal(editor.view.dom.hasAttribute("aria-controls"), false);
  canvas.setAttribute("slash-menu", "off");
  editor.chain().splitBlock().insertContent("/").run();
  assert.equal(document.querySelector("ui-trigger-menu, .bp-slash-menu"), null);
  canvas.removeAttribute("slash-menu");
  editor.chain().splitBlock().insertContent("/").run();
  assert.ok(document.querySelector(".bp-slash-menu"));
  assert.equal(document.querySelector("ui-trigger-menu"), null);
  assert.deepEqual(errors, []);
  console.log("BarkUI slash menu: live pack changes, Heading 2 by keyboard, typed ops validated, built-in restored");
} finally {
  canvas.remove();
  await tick();
  window.close();
}
