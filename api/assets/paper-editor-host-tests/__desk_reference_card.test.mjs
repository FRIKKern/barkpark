// __desk_reference_card.test.mjs — LOOKS PR 5b: in the desk's edit pane a
// picked reference is the TanStack Studio's card (RefInput.tsx): the type's
// tile, the title, the type under it, and one "Reference actions" menu with
// Clear and Replace. Outside the desk the pill with Change and Remove stays.
// The card's preview is a link that opens the document in the next pane
// (refs.spec.ts refMenu and refLink: `.ref-row` holds both the link and the
// button), and a pick or a cancelled Replace lands the focus on it.
//
// Runs the TRACKED static asset api/priv/static/assets/bp-reference-picker.js
// under jsdom.
//
// Run: node ../paper-editor-host-tests/__desk_reference_card.test.mjs
import test from "node:test";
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

const fetchMock = async (url, options = {}) => {
  if (options.method === "POST") return { ok: true, json: async () => ({}) };
  if (String(url).includes("/v1/data/doc/")) {
    return { ok: true, json: async () => ({ result: { _id: "author-berg", _type: "author", title: "Ola Berg" } }) };
  }
  return {
    ok: true,
    json: async () => ({ searchEventId: "e1", documents: [{ _id: "author-ness", _type: "author", title: "Ingrid Ness" }] }),
  };
};
globalThis.fetch = fetchMock;
window.fetch = fetchMock;

await import("../../priv/static/assets/bp-search-intel.js");
globalThis.BpSearchIntel = window.BpSearchIntel;
await import("../../priv/static/assets/bp-reference-picker.js");

const tick = (ms = 50) => new Promise((r) => setTimeout(r, ms));
// A pointer click (detail 1); el.click() is a keyboard one (detail 0).
const press = (el) => el.dispatchEvent(new window.MouseEvent("click", { bubbles: true, cancelable: true, detail: 1 }));
const key = (el, k) =>
  el.dispatchEvent(new window.KeyboardEvent("keydown", { key: k, bubbles: true, cancelable: true }));

// The desk's edit pane: the shell stamps the type words and icons.
document.body.innerHTML =
  `<div data-type-labels='{"author":"Author"}' data-type-icons='{"*":"<svg data-icon=\\"doc\\"></svg>"}'>` +
  `<section class="dk-edit" data-pane-index="2"><div id="desk"></div></section><div id="studio"></div></div>`;

function mount(where) {
  const picker = document.createElement("bp-reference-picker");
  picker.setAttribute("ref-type", "author");
  picker.setAttribute("value", "author-berg");
  picker.setAttribute("data-input-id", "author");
  document.getElementById(where).appendChild(picker);
  const emitted = [];
  picker.addEventListener("bp-change", (e) => emitted.push(e.detail.value));
  return { picker, emitted };
}

test("desk card, keyboard, live targets and Studio pill", async () => {
  // ── The card ──────────────────────────────────────────────────────────────
  const { picker, emitted } = mount("desk");
  await tick();
  const card = picker.querySelector(".ref-box.ref-row");
  assert.ok(card, "the desk draws the card");
  assert.equal(picker.querySelector(".ref-selected"), null, "not the pill");
  assert.ok(card.querySelector(".dk-media svg[data-icon=doc]"), "the type's tile");
  assert.equal(card.querySelector(".t").textContent, "Ola Berg", "the title");
  assert.equal(card.querySelector(".s").textContent, "Author", "the type under it");
  const actions = card.querySelector('button[aria-label="Reference actions"]');
  assert.ok(actions, "one Reference actions button");

  // ── The link: in the same .ref-row as the button, to the next pane ────────
  const BASE = "/w/acme/p/web/d/production/studio/_desk/";
  const link = card.querySelector('a[href$="parentRefPath=author"]');
  assert.ok(link, "the preview is a link ending parentRefPath=<field>");
  assert.equal(link.getAttribute("href"), BASE + "post;post-07;author-berg,type=author,parentRefPath=author");
  assert.equal(link.getAttribute("data-phx-link"), "patch", "LiveView patches to it");
  assert.equal(link.getAttribute("data-phx-link-state"), "push");
  assert.equal(link.textContent, "Ola BergAuthor", "named by the target's title and type");
  assert.equal(link.closest(".ref-row"), actions.closest(".ref-row"), "one row holds the link and the button");
  assert.ok(link.compareDocumentPosition(actions) & window.Node.DOCUMENT_POSITION_FOLLOWING, "the link comes first");
  assert.equal(link.tabIndex, 0, "a Tab stop");
  // The panes kept: up to this pane's own, its split siblings with it.
  const at = (path, index) => {
    dom.reconfigure({ url: "http://localhost" + BASE + path });
    card.closest("[data-pane-index]").setAttribute("data-pane-index", String(index));
    return picker._openHref().slice(BASE.length);
  };
  assert.equal(at("post;post-07;author-x,type=author,parentRefPath=author", 2),
    "post;post-07;author-berg,type=author,parentRefPath=author", "panes to the right are dropped");
  assert.equal(at("post;post-07|,view=preview", 3),
    "post;post-07|,view=preview;author-berg,type=author,parentRefPath=author", "a split group stays whole");
  assert.equal(at("post;post-07|,view=preview", 2),
    "post;post-07|,view=preview;author-berg,type=author,parentRefPath=author", "from either side of it");
  assert.equal(at("post;post-07%7C,view=preview", 3),
    "post;post-07|,view=preview;author-berg,type=author,parentRefPath=author", "a split's bar is printed as the server prints it");
  // The panes changed under the card (Split pane right is a patch; the card is
  // not drawn again): the href is read again as the link is reached.
  dom.reconfigure({ url: "http://localhost" + BASE + "post;post-07%7C," });
  card.closest("[data-pane-index]").setAttribute("data-pane-index", "3");
  assert.equal(link.getAttribute("href"), BASE + "post;post-07;author-berg,type=author,parentRefPath=author", "stale until reached");
  for (const reach of ["pointerdown", "focus", "click"]) {
    link.setAttribute("href", "/stale");
    link.dispatchEvent(new window.Event(reach, { bubbles: reach !== "focus", cancelable: true }));
    assert.equal(link.getAttribute("href"), BASE + "post;post-07|,;author-berg,type=author,parentRefPath=author", reach + " reads the panes again");
  }
  assert.equal(at("post;post-07", 2), "post;post-07;author-berg,type=author,parentRefPath=author");
  link.dispatchEvent(new window.Event("focus"));
  assert.equal(actions.getAttribute("aria-haspopup"), "menu");
  assert.equal(
    [...card.querySelectorAll("button")].filter((b) => /Change|Remove/.test(b.textContent)).length,
    0,
    "no Change or Remove buttons beside it"
  );

  // ── The menu: keyboard opens it on its first item; arrows; Escape returns ──
  const menu = card.querySelector('[role="menu"]');
  assert.equal(menu.hidden, true);
  actions.focus();
  key(actions, "ArrowDown");
  assert.equal(menu.hidden, false, "ArrowDown opens the menu");
  assert.equal(actions.getAttribute("aria-expanded"), "true");
  const items = [...menu.querySelectorAll('[role="menuitem"]')];
  assert.deepEqual(items.map((i) => i.textContent), ["Clear", "Replace"]);
  assert.equal(document.activeElement, items[0], "on Clear");
  key(items[0], "ArrowDown");
  assert.equal(document.activeElement, items[1], "ArrowDown moves to Replace");
  key(items[1], "ArrowDown");
  assert.equal(document.activeElement, items[0], "and wraps");
  key(items[0], "Escape");
  assert.equal(menu.hidden, true, "Escape closes it");
  assert.equal(document.activeElement, actions, "and gives the focus back to the button");

  // ── Replace: the search, with the focus; Escape brings the pick back ──────
  press(actions);
  assert.equal(document.activeElement, menu, "a pointer click focuses the menu, no item lit");
  [...menu.querySelectorAll('[role="menuitem"]')][1].click();
  const input = picker.querySelector(".bp-ref-search-input");
  assert.equal(document.activeElement, input, "Replace focuses the search");
  key(input, "Escape");
  await tick();
  assert.ok(picker.querySelector(".ref-box"), "Escape brings the card back");
  assert.equal(
    document.activeElement,
    picker.querySelector(".ref-row a.ref-preview"),
    "with the focus on its link"
  );
  assert.deepEqual(emitted, [], "nothing changed");

  // ── Replace, then a pick: the card shows it, focus on its button ───────────
  picker.querySelector('button[aria-label="Reference actions"]').click();
  picker.querySelectorAll('[role="menuitem"]')[1].click();
  const search = picker.querySelector(".bp-ref-search-input");
  search.value = "in";
  search.dispatchEvent(new window.Event("input", { bubbles: true }));
  await tick(500);
  picker.querySelector('[role="option"]').click();
  await tick();
  assert.equal(picker.querySelector(".ref-box .t").textContent, "Ingrid Ness");
  assert.deepEqual(emitted, ["author-ness"], "the pick is sent");
  const picked = picker.querySelector('.ref-row a[href$="parentRefPath=author"]');
  assert.equal(picked.getAttribute("href"), BASE + "post;post-07;author-ness,type=author,parentRefPath=author", "the link follows the pick");
  assert.equal(document.activeElement, picked, "the focus is on the link: Enter opens it");

  // ── Clear: the value goes, the search takes the focus ─────────────────────
  picker.querySelector('button[aria-label="Reference actions"]').click();
  picker.querySelectorAll('[role="menuitem"]')[0].click();
  assert.deepEqual(emitted, ["author-ness", ""], "Clear sends the empty value");
  assert.equal(picker.querySelector(".ref-box"), null);
  assert.equal(document.activeElement, picker.querySelector(".bp-ref-search-input"), "the search has the focus");

  // ── A click outside closes an open menu ───────────────────────────────────
  const other = mount("desk").picker;
  await tick();
  const b2 = other.querySelector('button[aria-label="Reference actions"]');
  b2.click();
  document.body.dispatchEvent(new window.MouseEvent("mousedown", { bubbles: true }));
  assert.equal(other.querySelector('[role="menu"]').hidden, true, "a click outside closes it");

  // ── The desk's targets (EditorHost pushes desk:ref-targets) ───────────────
  // With no event the card is right by its own read (above: "Ola Berg").
  const targets = (refs, options = {}) =>
    window.dispatchEvent(new window.CustomEvent("phx:desk:ref-targets", { detail: { refs, ...options } }));
  const live = mount("desk").picker;
  await tick();
  const liveTitle = () => live.querySelector(".ref-box .t").textContent;
  assert.equal(liveTitle(), "Ola Berg", "no event: the mount's own read");
  targets([{ path: "author", id: "author-berg", title: "Ola Berg X", type: "author" }]);
  assert.equal(liveTitle(), "Ola Berg X", "a rename elsewhere shows on the card");
  assert.equal(live.querySelector("a.ref-preview").textContent, "Ola Berg XAuthor", "and names its link");
  targets([{ path: "author", id: "author-other", title: "Someone else", type: "author" }]);
  assert.equal(liveTitle(), "Ola Berg X", "a target this field does not hold is ignored");
  live.querySelector('button[aria-label="Reference actions"]').click();
  live.querySelectorAll('[role="menuitem"]')[1].click();
  targets([{ path: "reviewer", id: "author-berg", missing: true }]);
  key(live.querySelector(".bp-ref-search-input"), "Escape");
  assert.equal(liveTitle(), "Ola Berg X", "another field's update leaves the title cached for Cancel");
  targets([{ path: "reviewer", id: "author-berg", title: "Wrong field", type: "author" }]);
  assert.equal(liveTitle(), "Ola Berg X", "another field's update leaves the displayed title in place");
  targets([]);
  assert.equal(liveTitle(), "Ola Berg X", "an empty update leaves the title in place without a reset");
  // The value changed meanwhile (a pick): a late answer for the old id is dropped.
  live.querySelector('button[aria-label="Reference actions"]').click();
  live.querySelectorAll('[role="menuitem"]')[1].click();
  const s2 = live.querySelector(".bp-ref-search-input");
  s2.value = "in";
  s2.dispatchEvent(new window.Event("input", { bubbles: true }));
  await tick(500);
  live.querySelector('[role="option"]').click();
  targets([{ path: "author", id: "author-berg", title: "Late", type: "author" }]);
  assert.equal(liveTitle(), "Ingrid Ness", "a late answer for the replaced value is ignored");
  let answer;
  globalThis.fetch = window.fetch = (url, options = {}) =>
    String(url).includes("/v1/data/doc/") ? new Promise((r) => (answer = r)) : fetchMock(url, options);
  const pending = mount("desk").picker;
  targets([{ path: "reviewer", id: "author-berg", title: "Wrong field", type: "author" }]);
  answer({ ok: true, json: async () => ({ result: { _id: "author-berg", _type: "author", title: "Ola Berg" } }) });
  await tick();
  assert.equal(pending.querySelector(".ref-box .t").textContent, "Ola Berg", "the mount's read can still paint after another field's update");

  // The mount's own read, answering after the desk did, does not paint over it.
  const slow = mount("desk").picker;
  targets([{ path: "author", id: "author-berg", title: "Ola Berg, renamed", type: "author" }]);
  answer({ ok: true, json: async () => ({ result: { _id: "author-berg", _type: "author", title: "Ola Berg" } }) });
  await tick();
  assert.equal(slow.querySelector(".ref-box .t").textContent, "Ola Berg, renamed", "an older read does not replace the desk's title");
  globalThis.fetch = window.fetch = fetchMock;
  // Taken out of the page it stops listening; put back, it listens again.
  slow.remove();
  targets([{ path: "author", id: "author-berg", title: "While away", type: "author" }]);
  document.getElementById("desk").appendChild(slow);
  assert.equal(slow.querySelector(".ref-box .t").textContent, "Ola Berg, renamed");
  targets([{ path: "author", id: "author-berg", title: "Back", type: "author" }]);
  assert.equal(slow.querySelector(".ref-box .t").textContent, "Back", "re-attached: it follows again");

  // A failed viewer recheck explicitly clears the active and cached titles.
  slow.querySelector('button[aria-label="Reference actions"]').click();
  slow.querySelectorAll('[role="menuitem"]')[1].click();
  targets([], { reset: true });
  assert.equal(pending.querySelector(".ref-box .t").textContent, "author-berg", "reset clears the displayed title");
  key(slow.querySelector(".bp-ref-search-input"), "Escape");
  assert.equal(slow.querySelector(".ref-box .t").textContent, "author-berg", "reset clears the title that Cancel restores");

  // ── Control: outside the desk, the pill with Change and Remove ────────────
  const studio = mount("studio").picker;
  await tick();
  assert.equal(studio.querySelector(".ref-box"), null, "no card outside the desk");
  assert.ok(studio.querySelector(".ref-selected"), "the pill");
  assert.equal(studio.querySelector("a"), null, "and no link");
  assert.deepEqual(
    [...studio.querySelectorAll("button")].map((b) => b.textContent),
    ["Change", "Remove"]
  );

  console.log("desk reference card: ok");
});

test("each menu takes its name from its own actions button", () => {
  for (const picker of [mount("desk").picker, mount("desk").picker]) {
    const menu = picker.querySelector('[role="menu"]');
    const button = picker.querySelector('[aria-haspopup="menu"]');
    assert.ok(button.id);
    assert.equal(document.getElementById(menu.getAttribute("aria-labelledby")), button);
  }
});

for (const [where, name, prefix] of [
  ["desk", "doc[profile][author]", "bp-ref-wrap-profile-author"],
  ["desk", "doc[authors][0]", "bp-aref-authors-0"],
  ["studio", "doc[author]", "bp-ref-wrap-author"],
]) {
  test(`${where} keeps focus after clearing ${name} and replacing its bridge`, async () => {
    const form = document.createElement("form");
    document.getElementById(where).append(form);
    // LiveView changes the wrapper id with the value. The form path survives.
    const draw = (value, hash) => {
      const id = prefix + "-" + hash;
      const target = prefix.startsWith("bp-aref") ? id + "-h" : "bp-ref-hidden-author";
      form.innerHTML = `<div id="${id}" phx-hook="BarkparkFieldBridge" phx-update="ignore">
        <input type="hidden" id="${target}" name="${name}" value="${value}">
        <bp-reference-picker ref-type="author" data-bridge-target="${target}" value="${value}"></bp-reference-picker>
      </div>`;
    };
    draw("author-berg", 1);
    const picker = form.querySelector("bp-reference-picker");
    picker.querySelector('[aria-haspopup="menu"]')?.click();
    const clear = [...picker.querySelectorAll("button")].find(b => b.textContent === (where === "desk" ? "Clear" : "Remove"));
    clear.focus();
    clear.click();
    assert.equal(document.activeElement, picker.querySelector(".bp-ref-search-input"));
    draw("", 2);
    await tick(0);
    assert.equal(document.activeElement, form.querySelector(".bp-ref-search-input"), "focus follows the field");

    // A delayed patch must not pull the editor back after they moved on.
    draw("author-berg", 3);
    form.querySelector('[aria-haspopup="menu"]')?.click();
    const next = document.createElement("button");
    form.after(next);
    [...form.querySelectorAll("button")].find(b => /^(Clear|Remove)$/.test(b.textContent)).click();
    next.focus();
    draw("", 4);
    await tick(0);
    assert.equal(document.activeElement, next);
    next.remove();
    form.remove();
  });
}

test("detaching an open card releases its outside listener across remounts", (t) => {
  const listeners = new Set();
  for (const method of ["addEventListener", "removeEventListener"]) {
    const original = document[method];
    t.mock.method(document, method, function (type, listener, ...args) {
      if (type === "mousedown") {
        if (method === "addEventListener") listeners.add(listener);
        else listeners.delete(listener);
      }
      return original.call(this, type, listener, ...args);
    });
  }
  const { picker } = mount("desk");
  const button = picker.querySelector('[aria-haspopup="menu"]');
  button.click();
  assert.equal(listeners.size, 1);
  picker.remove();
  document.getElementById("desk").append(picker);
  assert.equal(listeners.size, 0);
  assert.equal(button.getAttribute("aria-expanded"), "false");
  button.click();
  picker.value = "";
  assert.equal(listeners.size, 0);
  picker.remove();
});

test("a card mounted again after a remote rename reads the pane's latest title", async (t) => {
  const pane = document.querySelector(".dk-edit");
  const { picker } = mount("desk");
  await tick();
  assert.equal(picker.querySelector(".t").textContent, "Ola Berg");
  const refs = [{ path: "author", id: "author-berg", title: "Ola Dahl", type: "author" }];
  pane.dataset.deskRefTargets = JSON.stringify(refs);
  t.after(() => delete pane.dataset.deskRefTargets);
  window.dispatchEvent(new CustomEvent("phx:desk:ref-targets", { detail: { refs } }));
  assert.equal(picker.querySelector(".t").textContent, "Ola Dahl");
  picker.remove();

  const replacement = mount("desk").picker;
  t.after(() => replacement.remove());
  await tick();
  assert.equal(replacement.querySelector(".t").textContent, "Ola Dahl");
});
