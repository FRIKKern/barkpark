// __desk_reference_create.test.mjs — WP5 (task-2c6090f9b29683ea): the desk
// reference search's Create, as TanStack's RefSearch (RefInput.tsx).
//   - One way to start the field's type: a "Create" button beside the search
//     (refs.spec.ts J22).
//   - Several (two target types, or a template): "Create…", a menu of them
//     (odd-refs.spec.ts J27).
//   - Each is the desk's own Create new: phx-click="new-document" with the
//     type, the template, the field's pane and path, and the search text as
//     it is when pressed.
// The ways to start are the panes' `data-new-choices` (NewDocMenu.stamp/1).
// No Create outside the desk's edit pane, for a field with no path, or for
// a type the desk does not offer.
//
// Runs the TRACKED static asset api/priv/static/assets/bp-reference-picker.js
// under jsdom.
//
// Run: node ../paper-editor-host-tests/__desk_reference_create.test.mjs
import assert from "node:assert/strict";
import { JSDOM } from "./jsdom.mjs";

const dom = new JSDOM("<!doctype html><html><head></head><body></body></html>", {
  pretendToBeVisual: true,
  url: "http://localhost/w/acme/p/web/d/production/studio/_desk/post;post-07",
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

const fetchMock = async (url) => {
  const u = new URL(String(url), "http://localhost");
  if (u.pathname.endsWith("/suggestions")) return { ok: true, json: async () => ({ result: { recent: [], popular: [], nohits: [] } }) };
  return { ok: true, json: async () => ({ searchEventId: "e1", documents: [] }) };
};
globalThis.fetch = fetchMock;
window.fetch = fetchMock;

await import("../../priv/static/assets/bp-search-intel.js");
globalThis.BpSearchIntel = window.BpSearchIntel;
await import("../../priv/static/assets/bp-reference-picker.js");

const tick = (ms = 20) => new Promise((r) => setTimeout(r, ms));
const key = (el, k) => el.dispatchEvent(new window.KeyboardEvent("keydown", { key: k, bubbles: true, cancelable: true }));
const type = (input, text) => {
  input.value = text;
  input.dispatchEvent(new window.Event("input", { bubbles: true }));
};

const CHOICES = {
  author: [{ id: "author", title: "Author" }],
  post: [{ id: "post", title: "Post" }, { id: "post-by-alan", title: "Post by Alan Turing" }],
};
document.body.innerHTML =
  `<div class="dk" id="desk-panes" data-new-choices='${JSON.stringify(CHOICES)}'>` +
  `<section class="dk-edit" data-pane-index="2"><div id="desk"></div></section><div id="list"></div></div>` +
  `<div id="studio"></div>`;

function mount(where, refType, inputId = "author") {
  const picker = document.createElement("bp-reference-picker");
  picker.setAttribute("ref-type", refType);
  if (inputId) picker.setAttribute("data-input-id", inputId);
  document.getElementById(where).appendChild(picker);
  picker._debounceMs = 0;
  return picker;
}

const creates = (picker) => [...picker.querySelectorAll(".bp-ref-create")];
const attrs = (el) =>
  Object.fromEntries(
    ["phx-click", "phx-value-type", "phx-value-template", "phx-value-desk-pane", "phx-value-ref-path", "phx-value-ref-title"].map(
      (a) => [a, el.getAttribute(a)]
    )
  );

try {
  // ── One way to start: a Create button ─────────────────────────────────────
  const one = mount("desk", "author");
  await tick();
  const [create] = creates(one);
  assert.ok(create, "a Create beside the search");
  assert.equal(create.textContent, "Create", "its name is the word alone (the icon is hidden)");
  assert.equal(create.querySelector("svg").getAttribute("aria-hidden"), "true");
  assert.equal(create.hasAttribute("aria-haspopup"), false, "a button, not a menu");
  const input = one.querySelector("input.bp-ref-search-input");
  type(input, "  Barbara Liskov ");
  create.click();
  assert.deepEqual(attrs(create), {
    "phx-click": "new-document",
    "phx-value-type": "author",
    "phx-value-template": "author",
    "phx-value-desk-pane": "2",
    "phx-value-ref-path": "author",
    "phx-value-ref-title": "Barbara Liskov",
  });
  // The text is read again at each press.
  type(input, "Ada");
  create.click();
  assert.equal(create.getAttribute("phx-value-ref-title"), "Ada");

  // ── Several: Create…, a menu of the ways to start ─────────────────────────
  const many = mount("desk", "author,post", "related");
  await tick();
  const [opener] = creates(many);
  assert.equal(opener.textContent, "Create…");
  assert.equal(opener.getAttribute("aria-haspopup"), "menu");
  assert.equal(opener.getAttribute("phx-click"), null, "the opener sends nothing");
  const menu = many.querySelector(".bp-ref-create-wrap [role=menu]");
  assert.equal(menu.hidden, true);
  opener.click();
  assert.equal(menu.hidden, false);
  assert.equal(opener.getAttribute("aria-expanded"), "true");
  const items = [...menu.querySelectorAll('[role="menuitem"]')];
  assert.deepEqual(items.map((i) => i.textContent), ["Author", "Post", "Post by Alan Turing"]);
  assert.equal(document.activeElement, items[0], "the first way to start has the focus");
  key(items[0], "ArrowDown");
  assert.equal(document.activeElement, items[1]);
  key(items[1], "Escape");
  assert.equal(menu.hidden, true, "Escape closes it");
  assert.equal(document.activeElement, opener, "and gives the button the focus back");

  type(many.querySelector("input.bp-ref-search-input"), "Grace");
  opener.click();
  items[2].click();
  assert.equal(menu.hidden, true, "a choice closes the menu");
  assert.deepEqual(attrs(items[2]), {
    "phx-click": "new-document",
    "phx-value-type": "post",
    "phx-value-template": "post-by-alan",
    "phx-value-desk-pane": "2",
    "phx-value-ref-path": "related",
    "phx-value-ref-title": "Grace",
  });

  // ── None where the desk cannot open one ───────────────────────────────────
  const nested = mount("desk", "author", null);
  const offered = mount("desk", "category");
  const studio = mount("studio", "author");
  const list = mount("list", "author");
  await tick();
  assert.equal(nested.querySelector("input.bp-ref-search-input") !== null, true);
  assert.equal(creates(nested).length, 0, "a field with no path (inside an object or array)");
  assert.equal(creates(offered).length, 0, "a type the desk does not offer");
  assert.equal(creates(studio).length, 0, "outside the desk");
  assert.equal(creates(list).length, 0, "outside the edit pane");

  // ── The card's menu is as it was: a click focuses the menu, not an item ───
  const card = mount("desk", "author");
  card._value = "author-alan";
  card._selectedTitle = "Alan Turing";
  card._selectedType = "author";
  card.innerHTML = "";
  card._render();
  const actions = card.querySelector('button[aria-label="Reference actions"]');
  actions.dispatchEvent(new window.MouseEvent("click", { bubbles: true, detail: 1 }));
  assert.equal(document.activeElement, card.querySelector(".ref-box [role=menu]"), "a click: the menu itself");
  assert.equal(creates(card).length, 0, "no Create beside a picked reference");

  console.log("desk reference create: ok");
  process.exit(0);
} catch (e) {
  console.error(e);
  process.exit(1);
}
