// __editor_form_leave.test.mjs — task-8908b6e031268f77: an edit of the editor
// form that has not been posted yet is posted before the pane opens another
// document. The inputs post after a delay (phx-debounce); LiveView posts a
// waiting input at once on its `blur`. A hidden input never blurs, and a text
// input does not when the pane changes with the focus in it (browser Back).
// The page gives each input that changed that `blur` when a LiveView
// navigation starts or something outside the form is pressed.
//
// Runs the TRACKED static asset api/priv/static/assets/bp-array-focus.js under
// jsdom. A `blur` listener on each input stands in for LiveView's.
//
// Run: node ../paper-editor-host-tests/__editor_form_leave.test.mjs
import { readFileSync } from "node:fs";
import assert from "node:assert/strict";
import { JSDOM } from "./jsdom.mjs";

const dom = new JSDOM("<!doctype html><html><body></body></html>", { url: "http://localhost/", runScripts: "outside-only" });
const { window } = dom;
for (const name of ["document", "Element", "Event", "CustomEvent", "MouseEvent", "HTMLElement", "Node", "MutationObserver"]) {
  globalThis[name] = window[name];
}
globalThis.window = window;
await import("../../priv/static/assets/bp-array-focus.js");

const blurred = [];
function mount() {
  blurred.length = 0;
  document.body.innerHTML =
    `<a id="row" href="#">Another document</a><button id="open" type="button">Open</button>` +
    `<form id="editor-form">` +
    `<input type="text" name="doc[title]" phx-debounce="40">` +
    `<input type="hidden" name="doc[at]" phx-debounce="40">` +
    `<input type="text" name="doc[plain]">` +
    `<button id="inside" type="button">Add row</button></form>` +
    `<form id="other-form"><input type="text" name="q" phx-debounce="40"></form>`;
  const els = {
    title: document.querySelector('[name="doc[title]"]'),
    at: document.querySelector('[name="doc[at]"]'),
    plain: document.querySelector('[name="doc[plain]"]'),
    q: document.querySelector('[name="q"]'),
    row: document.getElementById("row"),
    open: document.getElementById("open"),
    inside: document.getElementById("inside"),
  };
  for (const key of ["title", "at", "plain", "q"]) {
    els[key].addEventListener("blur", () => blurred.push(key));
  }
  return els;
}

const edit = (el) => el.dispatchEvent(new window.Event("input", { bubbles: true }));
const click = (el) => el.dispatchEvent(new window.MouseEvent("click", { bubbles: true, cancelable: true }));
const fire = (name) => window.dispatchEvent(new window.CustomEvent(name, { detail: {} }));
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

let failures = 0;
async function check(name, fn) {
  try {
    await fn();
    console.log(`PASS  ${name}`);
  } catch (error) {
    failures += 1;
    console.log(`FAIL  ${name}\n      ${error.message}`);
  }
}

await check("a press on a row outside the form posts the edits that wait, before the click goes on", () => {
  const els = mount();
  const order = [];
  els.at.addEventListener("blur", () => order.push("post"));
  window.addEventListener("click", () => order.push("liveview click"), { once: true });
  edit(els.title);
  edit(els.at);
  click(els.row);
  assert.deepEqual(blurred.sort(), ["at", "title"]);
  assert.deepEqual(order, ["post", "liveview click"]);
});

await check("a LiveView patch started by the page posts them", () => {
  const els = mount();
  edit(els.at);
  fire("phx:page-loading-start");
  assert.deepEqual(blurred, ["at"]);
});

await check("browser Back or Forward (phx:navigate) posts them", () => {
  const els = mount();
  edit(els.title);
  fire("phx:navigate");
  assert.deepEqual(blurred, ["title"]);
});

await check("an edit is posted once: a second leave finds nothing waiting", () => {
  const els = mount();
  edit(els.at);
  click(els.open);
  fire("phx:page-loading-start");
  click(els.row);
  assert.deepEqual(blurred, ["at"]);
});

await check("a press inside the form leaves the delay alone", () => {
  const els = mount();
  edit(els.title);
  click(els.inside);
  click(els.title);
  assert.deepEqual(blurred, []);
});

await check("an input with no delay, and one of another form, are not touched", () => {
  const els = mount();
  edit(els.plain);
  edit(els.q);
  click(els.row);
  assert.deepEqual(blurred, []);
});

await check("an input whose own delay has posted it is not blurred later", async () => {
  const els = mount();
  edit(els.at);
  await sleep(400);
  click(els.row);
  fire("phx:navigate");
  assert.deepEqual(blurred, []);
});

await check("an input that left the page is not blurred", () => {
  const els = mount();
  edit(els.at);
  els.at.remove();
  click(els.row);
  assert.deepEqual(blurred, []);
});

await check("focus in the form, and the input leaves the page after a navigation: the header's focus is asked for", async () => {
  const els = mount();
  let asked = 0;
  const count = () => (asked += 1);
  window.addEventListener("phx:bp:focus-doc-header", count);
  els.row.focus();
  fire("phx:navigate");
  await sleep(120);
  assert.equal(asked, 0, "focus on a list row: left alone");
  els.title.focus();
  fire("phx:navigate");
  await sleep(120);
  assert.equal(asked, 0, "the input is still on the page: nothing yet");
  els.title.remove();
  await sleep(120);
  assert.equal(asked, 1, "the input went: the header is asked for, once");
  await sleep(120);
  assert.equal(asked, 1);
  window.removeEventListener("phx:bp:focus-doc-header", count);
});

await check("a key pressed after the navigation ends the wait", async () => {
  const els = mount();
  let asked = 0;
  const count = () => (asked += 1);
  window.addEventListener("phx:bp:focus-doc-header", count);
  els.title.focus();
  fire("phx:navigate");
  document.dispatchEvent(new window.KeyboardEvent("keydown", { key: "a", bubbles: true }));
  els.title.remove();
  await sleep(150);
  assert.equal(asked, 0);
  window.removeEventListener("phx:bp:focus-doc-header", count);
});

await check("with nothing waiting a press does nothing", () => {
  mount();
  click(document.getElementById("row"));
  fire("phx:page-loading-start");
  assert.deepEqual(blurred, []);
});

// Run the layout's actual focus listener alongside the form leave handler.
const layout = readFileSync(new URL("../../lib/barkpark_web/layouts/root.html.heex", import.meta.url), "utf8");
const start = layout.indexOf('window.addEventListener("phx:bp:focus-doc-header"');
assert.ok(start > 0);
window.eval(layout.slice(start, layout.indexOf("\n    });", start) + "\n    });".length));

function backFromField() {
  document.dispatchEvent(new window.KeyboardEvent("keydown", { key: "Tab", bubbles: true }));
  document.body.innerHTML = `
    <div id="desk-panes">
      <section><a href="#other" data-desk-row>Fjorden</a>
        <a id="fjellet-open" href="#fjellet" data-desk-row data-desk-opens="doc" aria-current="true">Fjellet</a>
      </section>
      <section class="dk-edit" data-pane-editing>
        <form id="editor-form"><input phx-debounce="300"></form>
      </section>
    </div>`;
  const input = document.querySelector("input");
  input.focus();
  input.value = "edit";
  edit(input);
  window.dispatchEvent(new window.CustomEvent("phx:navigate", { detail: { pop: true, direction: "backward" } }));
  document.querySelector("[data-pane-editing]").remove();
  document.getElementById("fjellet-open").outerHTML = '<a id="fjellet-open" href="#fjellet" data-desk-row>Fjellet</a>';
}

await check("Back from a field to the list focuses the document's redrawn row", async () => {
  backFromField();
  await sleep(120);
  assert.equal(document.activeElement.id, "fjellet-open", document.activeElement.tagName);
});

await check("Back to another document prefers its header over the row", async () => {
  backFromField();
  document.getElementById("desk-panes").insertAdjacentHTML("beforeend",
    '<section class="dk-edit" data-pane-editing><div data-focus-doc-header class="pane-header" tabindex="-1">Fjorden</div></section>');
  await sleep(120);
  assert.equal(document.activeElement.textContent, "Fjorden");
});

window.close();
if (failures) {
  console.log(`\n${failures} check(s) failed`);
  process.exit(1);
}
console.log("\neditor form leave: all checks passed");
