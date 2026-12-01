// __desk_reference_unavailable.test.mjs — WP5 (task-2c6090f9b29683ea): a
// reference whose target no document holds is TanStack's unavailable card
// (RefInput.tsx `Unavailable`, odd-refs.spec.ts:33-49): "Document
// unavailable", a help icon whose tip says why on hover or focus (Escape
// hides it), and the same "Reference actions" menu, whose Clear empties the
// field. The desk tells the card through `desk:ref-targets` (`missing: true`).
//
// Runs the TRACKED static asset api/priv/static/assets/bp-reference-picker.js
// under jsdom.
//
// Run: node ../paper-editor-host-tests/__desk_reference_unavailable.test.mjs
import assert from "node:assert/strict";
import { JSDOM } from "./jsdom.mjs";

const dom = new JSDOM("<!doctype html><html><head></head><body></body></html>", {
  pretendToBeVisual: true,
  url: "http://localhost/w/acme/p/web/d/production/studio/_desk/post;post-27",
});
const { window } = dom;
for (const name of ["customElements", "CustomEvent", "document", "Element", "Event", "EventTarget",
  "HTMLElement", "KeyboardEvent", "MouseEvent", "MutationObserver", "Node"]) {
  globalThis[name] = window[name];
}
globalThis.window = window;
globalThis.sessionStorage = window.sessionStorage;
Object.defineProperty(globalThis, "navigator", { configurable: true, value: window.navigator });
globalThis.CSS ||= { escape: (value) => String(value) };

// The target is gone: the doc read 404s and the search finds nothing.
const fetchMock = async (url, options = {}) => {
  if (options.method === "POST") return { ok: true, json: async () => ({}) };
  if (String(url).includes("/v1/data/doc/")) return { ok: false, status: 404, json: async () => ({}) };
  return { ok: true, json: async () => ({ searchEventId: "e1", documents: [] }) };
};
globalThis.fetch = fetchMock;
window.fetch = fetchMock;

await import("../../priv/static/assets/bp-search-intel.js");
globalThis.BpSearchIntel = window.BpSearchIntel;
await import("../../priv/static/assets/bp-reference-picker.js");

const tick = (ms = 50) => new Promise((r) => setTimeout(r, ms));
const targets = (refs) => window.dispatchEvent(new window.CustomEvent("phx:desk:ref-targets", { detail: { refs } }));
const escape = () => window.dispatchEvent(new window.KeyboardEvent("keydown", { key: "Escape", bubbles: true }));

document.body.innerHTML =
  `<div data-type-labels='{"author":"Author"}' data-type-icons='{"*":"<svg data-icon=\\"doc\\"></svg>"}'>` +
  `<section class="dk-edit" data-pane-index="2"><div id="desk"></div></section><div id="studio"></div></div>`;

function mount(where, value = "author-missing") {
  const picker = document.createElement("bp-reference-picker");
  picker.setAttribute("ref-type", "author");
  picker.setAttribute("value", value);
  picker.setAttribute("data-input-id", "author");
  document.getElementById(where).appendChild(picker);
  const emitted = [];
  picker.addEventListener("bp-change", (e) => emitted.push(e.detail.value));
  return { picker, emitted };
}

try {
  const { picker, emitted } = mount("desk");
  await tick();
  // Before the desk says so, the card is the plain one (its id as the title).
  assert.equal(picker.querySelector(".unavailable"), null, "no word from the desk yet: a plain card");

  // ── The desk says no document holds it ────────────────────────────────────
  targets([{ path: "author", id: "author-missing", missing: true }]);
  const card = picker.querySelector(".ref-box.ref-row");
  assert.ok(card, "still the card");
  const box = card.querySelector(".preview.unavailable");
  assert.ok(box, "the unavailable preview");
  assert.equal(box.querySelector(".text").textContent, "Document unavailable");
  assert.equal(card.querySelector('a[href$="parentRefPath=author"]'), null, "no link: there is no pane to open");
  const help = box.querySelector(".help");
  assert.equal(help.getAttribute("role"), "img");
  assert.equal(help.getAttribute("aria-label"), "Not found");
  assert.equal(help.tabIndex, 0, "the tip can be reached by keyboard");
  assert.ok(help.querySelector("svg"), "the help icon, after the words (odd-refs:36 hovers it)");
  assert.ok(box.querySelector(".text").compareDocumentPosition(help.querySelector("svg")) & window.Node.DOCUMENT_POSITION_FOLLOWING);
  const tip = help.querySelector('[role="tooltip"]');
  assert.equal(help.getAttribute("aria-describedby"), tip.id, "the icon is described by its tip");
  assert.equal(tip.querySelector("b").textContent, "Not found");
  assert.equal(tip.querySelector("code").textContent, "author-missing");
  assert.equal(
    tip.textContent,
    "Not foundThe referenced document does not exist (ID: author-missing). You can either remove the reference or replace it with another document."
  );

  // ── Escape hides the tip; the pointer or the focus brings it back ─────────
  escape();
  assert.ok(help.hasAttribute("data-dismissed"), "Escape dismisses");
  help.dispatchEvent(new window.MouseEvent("mouseenter"));
  assert.equal(help.hasAttribute("data-dismissed"), false, "the pointer is back");
  escape();
  help.dispatchEvent(new window.Event("focus"));
  assert.equal(help.hasAttribute("data-dismissed"), false, "the focus is back");

  // ── Clear from the same menu: the field is empty and searchable ───────────
  const actions = card.querySelector('button[aria-label="Reference actions"]');
  assert.ok(actions, "the Reference actions menu");
  actions.click();
  const clear = [...card.querySelectorAll('[role="menuitem"]')].find((b) => b.textContent === "Clear");
  assert.ok(clear, "Clear");
  clear.click();
  assert.deepEqual(emitted, [""], "Clear empties the field");
  assert.equal(picker.querySelector(".unavailable"), null, "the card is gone");
  assert.ok(picker.querySelector("input.bp-ref-search-input"), "a search box in its place");

  // ── The document comes back: a link card with its title again ─────────────
  const again = mount("desk").picker;
  await tick();
  targets([{ path: "author", id: "author-missing", missing: true }]);
  assert.ok(again.querySelector(".preview.unavailable"));
  targets([{ path: "author", id: "author-missing", title: "Back again", type: "author" }]);
  assert.equal(again.querySelector(".unavailable"), null, "drawn again as the card");
  assert.equal(again.querySelector("a.ref-preview .t").textContent, "Back again");

  // ── Control: another field's or another id's answer changes nothing ───────
  const other = mount("desk", "author-berg").picker;
  await tick();
  targets([{ path: "reviewer", id: "author-berg", missing: true }, { path: "author", id: "author-x", missing: true }]);
  assert.equal(other.querySelector(".unavailable"), null, "not this field's target");
  assert.ok(other.querySelector('a[href$="parentRefPath=author"]'), "still the link card");

  console.log("desk reference unavailable: ok");
  process.exit(0);
} catch (e) {
  console.error(e);
  process.exit(1);
}
