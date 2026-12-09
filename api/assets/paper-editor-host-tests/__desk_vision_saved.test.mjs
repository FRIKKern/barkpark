// The desk Vision's saved queries, the page side (bp-desk-vision-saved.js,
// Desk.VisionSaved, task-e3b1be08a06dac4c): Save query and Update send the
// query, perspective and dataset as the form holds them; a change sends them
// once typing pauses (for Sanity's "Edited" dot); a Load from the server is put
// into the form as typed, so the Vision script keeps it.
//
// Runs the TRACKED static asset api/priv/static/assets/bp-desk-vision-saved.js
// in jsdom. Run: cd api/assets/paper-editor && node ../paper-editor-host-tests/__desk_vision_saved.test.mjs
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { JSDOM } from "./jsdom.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const dom = new JSDOM("<!doctype html><html><head></head><body></body></html>", { url: "http://localhost:4000/", runScripts: "outside-only" });
const { window } = dom;
const doc = window.document;
doc.body.innerHTML = `<div id="desk-panes"><div id="dk-vision" data-desk-vision>
  <select data-vision-dataset><option value="production" selected>production</option><option value="staging">staging</option><option value="locked" disabled>locked</option></select>
  <select data-vision-perspective><option value="raw">raw</option><option value="published">published</option><option value="drafts" selected>drafts</option></select>
  <textarea id="dk-vision-query">post?limit=3</textarea>
</div>
<aside id="dk-vision-saved"><button type="button" data-vision-saved-save>+</button>
  <button type="button" data-vision-saved-update="k1">Update</button>
  <button type="button" data-vision-saved-save disabled id="off">+</button></aside></div>`;
const pushed = [];
doc.getElementById("desk-panes").bpPush = (event, payload) => pushed.push([event, JSON.parse(JSON.stringify(payload))]);
window.eval(readFileSync(join(here, "../../priv/static/assets/bp-desk-vision-saved.js"), "utf8"));
assert.ok(window.BarkparkDeskVisionSaved, "the script sets window.BarkparkDeskVisionSaved");

const $ = (sel) => doc.querySelector(sel);
const wait = (ms) => new Promise((r) => setTimeout(r, ms));
const now = { query: "post?limit=3", perspective: "drafts", dataset: "production" };

// Save and Update carry the query as the form holds it.
$("[data-vision-saved-save]").click();
assert.deepEqual(pushed, [["vision-saved-save", now]]);
pushed.length = 0;
$("[data-vision-saved-update]").click();
assert.deepEqual(pushed, [["vision-saved-update", { ...now, key: "k1" }]]);
pushed.length = 0;
$("#off").click();
assert.deepEqual(pushed, [], "a Save that is off sends nothing");

// Typing sends the query once it pauses, not on every key.
const box = $("#dk-vision-query");
for (const text of ["post?limit=3&", "post?limit=3&o", "post?limit=3&offset=1"]) {
  box.value = text;
  box.dispatchEvent(new window.Event("input", { bubbles: true }));
}
assert.deepEqual(pushed, []);
await wait(300);
assert.deepEqual(pushed, [["vision-saved-current", { ...now, query: "post?limit=3&offset=1" }]]);
pushed.length = 0;

// A Load is put in as typed: the box, the perspective and a listed dataset, each with its event.
const heard = [];
for (const kind of ["input", "change"]) doc.addEventListener(kind, () => heard.push(kind));
const load = (detail) => window.dispatchEvent(new window.CustomEvent("phx:desk-vision-load", { detail }));
const loaded = { key: "k1", query: "*[_type == 'author']", perspective: "published", dataset: "staging" };
load(loaded);
assert.equal(box.value, "*[_type == 'author']");
assert.equal($("[data-vision-perspective]").value, "published");
assert.equal($("[data-vision-dataset]").value, "staging");
assert.deepEqual(heard.sort(), ["change", "change", "input"], "the box hears input, as typed; each picker change");
assert.deepEqual(pushed.splice(0), [["vision-saved-loaded", loaded]], "the live view selects the row only once the form applies it");

// Reject the entire load if either picker cannot select the saved value.
for (const [dataset, perspective, reason] of [
  ["locked", "drafts", "dataset"],
  ["gone", "drafts", "dataset"],
  ["production", "legacy", "perspective"],
]) {
  heard.length = 0;
  load({ key: "k2", query: "do not replace the draft", perspective, dataset });
  assert.deepEqual(pushed.splice(0), [["vision-saved-load-unavailable", { reason }]]);
  assert.deepEqual(heard, [], "rejection dispatches no form events");
  assert.equal($("[data-vision-dataset]").value, "staging");
  assert.equal($("[data-vision-perspective]").value, "published");
  assert.equal(box.value, loaded.query);
}

// jsdom supplies focus and key events. Simulate the browser's button activation
// and popover toggle to exercise the real Desk focus and keyboard handlers.
$("#dk-vision-saved").insertAdjacentHTML("beforeend", `
  <button type="button" id="dk-vsq-k1-button" aria-label="Query actions"
    aria-haspopup="menu" aria-expanded="false" popovertarget="dk-vsq-k1">…</button>
  <div id="dk-vsq-k1" class="dk-vision-saved-menu" popover role="menu"
    aria-labelledby="dk-vsq-k1-button">
    <button type="button" role="menuitem" tabindex="-1" phx-click="vision-saved-delete">Delete</button>
  </div>
`);
window.eval(readFileSync(join(here, "../../priv/static/assets/bp-desk.js"), "utf8"));
const hook = Object.assign(Object.create(window.BarkparkDesk), { el: $("#desk-panes"), pushEvent() {} });
hook.mounted();
const actions = $("#dk-vsq-k1-button");
const menu = $("#dk-vsq-k1");
const remove = menu.querySelector("button");
const toggle = (newState) => {
  const event = new window.Event("toggle");
  event.newState = newState;
  menu.dispatchEvent(event);
};
actions.addEventListener("click", () => toggle("open"));
let deleted = 0;
remove.addEventListener("click", () => { deleted += 1; });
menu.hidePopover = () => toggle("closed");
function press(key) {
  const active = doc.activeElement;
  const event = new window.KeyboardEvent("keydown", { key, bubbles: true, cancelable: true });
  if (active.dispatchEvent(event) && key === "Enter") active.click();
  return event;
}

actions.focus();
press("Enter");
assert.equal(actions.getAttribute("aria-expanded"), "true");
assert.equal(doc.activeElement, remove);
assert.equal(press("ArrowDown").defaultPrevented, true);
assert.equal(doc.activeElement, remove);
press("Enter");
assert.equal(deleted, 1);
press("Tab");
assert.equal(actions.getAttribute("aria-expanded"), "false");
hook.destroyed();
window.close();
console.log("desk vision saved: ok");
