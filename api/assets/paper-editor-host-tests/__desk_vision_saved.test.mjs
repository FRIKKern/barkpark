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
load({ query: "*[_type == 'author']", perspective: "published", dataset: "staging" });
assert.equal(box.value, "*[_type == 'author']");
assert.equal($("[data-vision-perspective]").value, "published");
assert.equal($("[data-vision-dataset]").value, "staging");
assert.deepEqual(heard.sort(), ["change", "change", "input"], "the box hears input, as typed; each picker change");

// A dataset this page does not list, or lists greyed, is left as it was.
load({ query: "x", perspective: "drafts", dataset: "locked" });
assert.equal($("[data-vision-dataset]").value, "staging");
load({ query: "y", perspective: "drafts", dataset: "gone" });
assert.equal($("[data-vision-dataset]").value, "staging");
assert.equal(box.value, "y");
console.log("desk vision saved: ok");
