// __desk_reference_search_states.test.mjs — WP5 (task-2c6090f9b29683ea):
// the desk reference search's states, as TanStack's RefSearch (RefInput.tsx).
//   - Replace puts the current title in the search, selected, and lists it
//     (refs.spec.ts J08, its keyboard half).
//   - While a typed text is out the list says "Searching…" (a status) and
//     holds no option; ArrowDown then lights the first hit as it comes, and
//     Enter picks it (refs.spec.ts J08).
//   - An answer for an older text is dropped.
//   - Nothing found reads No results for “<text>” (odd-refs.spec.ts J27).
//   - The arm is spent: after a pick, Replace then Enter with no ArrowDown
//     picks nothing. A list closed by Escape stays closed when a search
//     still out answers, so two Escapes bring the card back.
// Outside the desk ArrowDown arms nothing: Enter there picks nothing, as before.
// Outside the desk the picker keeps its own words ("No matches").
//
// Runs the TRACKED static asset api/priv/static/assets/bp-reference-picker.js
// under jsdom.
//
// Run: node ../paper-editor-host-tests/__desk_reference_search_states.test.mjs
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

const PEOPLE = {
  "author-alan": "Alan Turing",
  "author-ada": "Ada Lovelace",
  "author-grace": "Grace Hopper",
};
// Each typed search waits until the test answers it: held[q] = answer().
const held = {};
const fetchMock = async (url, options = {}) => {
  if (options.method === "POST") return { ok: true, json: async () => ({}) };
  const u = new URL(String(url), "http://localhost");
  if (u.pathname.includes("/v1/data/doc/")) {
    return { ok: true, json: async () => ({ result: { _id: "author-alan", _type: "author", title: "Alan Turing" } }) };
  }
  if (u.pathname.endsWith("/suggestions")) return { ok: true, json: async () => ({ result: { recent: [], popular: [], nohits: [] } }) };
  const q = u.searchParams.get("q") || "";
  await new Promise((resolve) => (held[q] = resolve));
  const documents = Object.entries(PEOPLE)
    .filter(([, name]) => name.toLowerCase().split(" ").some((w) => w.startsWith(q.toLowerCase())) || name === q)
    .map(([_id, title]) => ({ _id, _type: "author", title }));
  return { ok: true, json: async () => ({ searchEventId: "e1", documents }) };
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
// Answer the search for `q` once it is out.
async function answer(q) {
  for (let i = 0; i < 50 && !held[q]; i++) await tick(10);
  assert.ok(held[q], `a search for "${q}" went out`);
  held[q]();
  delete held[q];
  await tick();
}

document.body.innerHTML =
  `<div data-type-labels='{"author":"Author"}' data-type-icons='{"*":"<svg data-icon=\\"doc\\"></svg>"}'>` +
  `<section class="dk-edit" data-pane-index="2"><div id="desk"></div></section><div id="studio"></div></div>`;

function mount(where, value) {
  const picker = document.createElement("bp-reference-picker");
  picker.setAttribute("ref-type", "author");
  if (value) picker.setAttribute("value", value);
  picker.setAttribute("data-input-id", "author");
  document.getElementById(where).appendChild(picker);
  picker._debounceMs = 0;
  const emitted = [];
  picker.addEventListener("bp-change", (e) => emitted.push(e.detail.value));
  return { picker, emitted };
}

const options = (picker) => [...picker.querySelectorAll('[role="option"]')];
const list = (picker) => picker.querySelector(".bp-ref-dropdown");

try {
  const { picker, emitted } = mount("desk", "author-alan");
  await tick();
  assert.equal(picker.querySelector(".ref-box .t").textContent, "Alan Turing");

  // ── Replace: the current title, selected, and listed ──────────────────────
  picker.querySelector('button[aria-label="Reference actions"]').click();
  [...picker.querySelectorAll('[role="menuitem"]')].find((b) => b.textContent === "Replace").click();
  const input = picker.querySelector("input.bp-ref-search-input");
  assert.equal(document.activeElement, input, "the search has the focus");
  assert.equal(input.value, "Alan Turing", "the current title is in it");
  assert.deepEqual([input.selectionStart, input.selectionEnd], [0, "Alan Turing".length], "selected: typing replaces it");
  await tick();
  assert.equal(list(picker).getAttribute("role"), "status", "waiting: a status");
  assert.equal(list(picker).textContent, "Searching…");
  assert.equal(options(picker).length, 0, "no option while waiting");
  assert.equal(input.getAttribute("aria-busy"), "true");
  await answer("Alan Turing");
  assert.equal(list(picker).getAttribute("role"), "listbox");
  assert.deepEqual(options(picker).map((o) => o.textContent), ["Alan Turing"], "the current one is listed");
  assert.equal(input.hasAttribute("aria-busy"), false);

  // ── A new text: Searching…, no stale option; ArrowDown then Enter ─────────
  type(input, "ada");
  assert.equal(list(picker).textContent, "Searching…", "at once, before the answer");
  assert.equal(options(picker).length, 0, "Alan is not left to pick");
  key(input, "ArrowDown");
  key(input, "Enter");
  assert.deepEqual(emitted, [], "Enter with nothing found yet picks nothing");
  assert.equal(document.activeElement, input, "and the focus stays in the search");
  await answer("ada");
  assert.deepEqual(options(picker).map((o) => o.textContent), ["Ada Lovelace"]);
  key(input, "Enter");
  assert.deepEqual(emitted, ["author-ada"], "Enter picks the first hit, lit by the ArrowDown before it");
  assert.equal(document.activeElement, picker.querySelector('a[href$="parentRefPath=author"]'), "the focus lands on the new card's link");

  // ── The arm is spent with the pick: Replace, then Enter alone picks nothing ─
  picker.querySelector('button[aria-label="Reference actions"]').click();
  [...picker.querySelectorAll('[role="menuitem"]')].find((b) => b.textContent === "Replace").click();
  const spent = picker.querySelector("input.bp-ref-search-input");
  await answer("Ada Lovelace");
  assert.deepEqual(options(picker).map((o) => o.textContent), ["Ada Lovelace"]);
  key(spent, "Enter");
  assert.deepEqual(emitted, ["author-ada"], "no ArrowDown since the pick: Enter picks nothing");

  // ── Escape before the answer: the late answer does not reopen the list ───
  key(spent, "Escape");
  key(spent, "Escape");
  assert.equal(picker.querySelector(".ref-box .t").textContent, "Ada Lovelace", "two Escapes: the card");
  picker.querySelector('button[aria-label="Reference actions"]').click();
  [...picker.querySelectorAll('[role="menuitem"]')].find((b) => b.textContent === "Replace").click();
  const early = picker.querySelector("input.bp-ref-search-input");
  key(early, "ArrowDown");
  for (let i = 0; i < 50 && !held["Ada Lovelace"]; i++) await tick(10);
  assert.ok(held["Ada Lovelace"], "the search is out");
  key(early, "Escape");
  assert.equal(list(picker).hidden, true, "Escape closes the list while the search is out");
  await answer("Ada Lovelace");
  assert.equal(list(picker).hidden, true, "the late answer leaves it closed");
  key(early, "Enter");
  assert.deepEqual(emitted, ["author-ada"], "and Escape spent the ArrowDown too");
  key(early, "Escape");
  assert.equal(picker.querySelector(".ref-box .t").textContent, "Ada Lovelace", "the second Escape: the card");

  // ── An answer for an older text is dropped ────────────────────────────────
  picker.querySelector('button[aria-label="Reference actions"]').click();
  [...picker.querySelectorAll('[role="menuitem"]')].find((b) => b.textContent === "Replace").click();
  const again = picker.querySelector("input.bp-ref-search-input");
  await answer("Ada Lovelace");
  type(again, "gr");
  await tick();
  type(again, "zz");
  await answer("gr");
  assert.equal(list(picker).textContent, "Searching…", "Grace (an answer for \"gr\") is not shown for \"zz\"");
  assert.equal(options(picker).length, 0);

  // ── Nothing found: TanStack's words ───────────────────────────────────────
  await answer("zz");
  assert.equal(list(picker).getAttribute("role"), "status");
  assert.equal(list(picker).textContent, "No results for “zz”");
  assert.equal(list(picker).querySelector("b").textContent, "“zz”", "the text in bold");
  assert.equal(picker.querySelector(".bp-ref-status").textContent, "", "said once: the list is the status");
  // Without ArrowDown, Enter picks nothing (typing cleared the light).
  type(again, "grace");
  await answer("grace");
  key(again, "Enter");
  assert.deepEqual(emitted, ["author-ada"], "no ArrowDown: Enter picks nothing");
  // Escape closes the list, a second one takes the field back.
  key(again, "Escape");
  assert.equal(list(picker).hidden, true);
  key(again, "Escape");
  assert.equal(picker.querySelector(".ref-box .t").textContent, "Ada Lovelace", "back to the card");

  // ── Control: outside the desk, the picker's own words ─────────────────────
  const { picker: studio } = mount("studio");
  await tick();
  const box = studio.querySelector("input.bp-ref-search-input");
  box.focus();
  type(box, "zz");
  assert.equal(list(studio).textContent, "", "no Searching… outside the desk");
  await answer("zz");
  assert.equal(list(studio).textContent, "No matches");
  assert.equal(list(studio).getAttribute("role"), "listbox");
  // ArrowDown before an answer arms nothing there: Enter then picks nothing.
  const studioPicks = [];
  studio.addEventListener("bp-change", (e) => studioPicks.push(e.detail.value));
  type(box, "ada");
  const down = new window.KeyboardEvent("keydown", { key: "ArrowDown", bubbles: true, cancelable: true });
  box.dispatchEvent(down);
  assert.equal(down.defaultPrevented, false, "nothing to move to: the key is the browser's, as before");
  await answer("ada");
  key(box, "Enter");
  assert.deepEqual(studioPicks, [], "outside the desk, Enter in the search picks nothing");

  console.log("desk reference search states: ok");
  process.exit(0);
} catch (e) {
  console.error(e);
  process.exit(1);
}
