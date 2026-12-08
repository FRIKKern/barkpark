// __desk_toast.test.mjs: the browser half of the desk's toasts
// (bp-desk-toast.js, `Desk.Toasts`, task-f227aa4f6a593e09), as the TanStack
// Studio's Toasts.tsx:
//
//   - a toast is its own live region: role=status, role=alert when critical;
//   - a bold title, a description, Details (the server's reason), Close;
//   - "%{title}" in a title is the toast's name, in bold;
//   - up 5 s by default with the timed bar (--toast-ms), or the time asked;
//   - the same key replaces the toast on screen, and a plain-text toast keys
//     itself by its words;
//   - a sticky toast stays until it is taken down;
//   - the stack is a manual popover, open while it holds a toast;
//   - a flash in the carrier (#dk-flash) is shown once and cleared;
//   - the `desk:toast` event shows one.
//
// Runs the TRACKED static asset api/priv/static/assets/bp-desk-toast.js
// under jsdom.
//
// Run: node ../paper-editor-host-tests/__desk_toast.test.mjs
import assert from "node:assert/strict";
import { JSDOM } from "./jsdom.mjs";

const dom = new JSDOM(
  "<!doctype html><html><head></head><body>" +
    '<div id="desk-panes"></div>' +
    '<div id="dk-toasts" class="dk-toasts" popover="manual" data-close="Lukk" data-details="Detaljer"></div>' +
    '<div id="dk-flash" hidden></div>' +
    '<template id="dk-toast-close"><button type="button" class="toast-close" aria-label="Lukk"><svg></svg></button></template>' +
    "</body></html>",
  { url: "http://localhost/w/a/p/b/d/production/studio/_desk", pretendToBeVisual: true },
);
const { window } = dom;
globalThis.window = window;
globalThis.document = window.document;
const doc = window.document;

// jsdom has no popover: the stack's open state, as a browser keeps it.
const stack = doc.getElementById("dk-toasts");
let open = false;
stack.showPopover = () => (open = true);
stack.hidePopover = () => (open = false);
const matches = stack.matches.bind(stack);
stack.matches = (sel) => (sel === ":popover-open" ? open : matches(sel));

const pushes = [];
doc.getElementById("desk-panes").bpPush = (event, payload) => pushes.push([event, payload]);

await import("../../priv/static/assets/bp-desk-toast.js");
const T = window.BarkparkDeskToast;
assert.ok(T, "the script registers itself");

const toasts = () => [...stack.querySelectorAll(".toast")];
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// A plain toast: status, default tone, bold title, timed 5 s, the stack open.
T.toast({ title: "The URL is copied to the clipboard" });
let [t] = toasts();
assert.equal(toasts().length, 1);
assert.equal(t.getAttribute("role"), "status");
assert.equal(t.dataset.tone, "default");
assert.equal(t.querySelector("strong").textContent, "The URL is copied to the clipboard");
assert.ok(t.hasAttribute("data-timed"));
assert.equal(t.style.getPropertyValue("--toast-ms"), "5000ms");
assert.equal(open, true, "the stack opens with its first toast");
const close = t.querySelector("button.toast-close");
assert.equal(close.getAttribute("aria-label"), "Lukk", "Close is the page's button, in its words");
assert.ok(close.querySelector("svg"), "with the desk's close icon");

// The same words again replace it: never two alike.
T.toast({ title: "The URL is copied to the clipboard" });
assert.equal(toasts().length, 1, "a plain-text toast keys itself by its words");
assert.notEqual(toasts()[0], t, "the new one replaced the old");

// A key replaces across words.
T.toast({ title: "Replaced 1", key: "find-replaced" });
T.toast({ title: "Replaced 2", key: "find-replaced" });
assert.deepEqual(
  toasts().map((x) => x.textContent.includes("Replaced")),
  [false, true],
  "the same key leaves one toast",
);

// Critical: an alert, with Details in the page's words.
T.toast({ tone: "critical", title: "An error occurred during publish", details: "slug_taken" });
t = toasts().at(-1);
assert.equal(t.getAttribute("role"), "alert");
assert.equal(t.querySelector("details.toast-details summary").textContent, "Detaljer");
assert.match(t.querySelector("details.toast-details").textContent, /slug_taken/);

// A name: "<b>Post</b> was published".
T.toast({ tone: "positive", title: "%{title} was published", name: "Post", description: "One advisory" });
t = toasts().at(-1);
assert.equal(t.querySelector(".toast-title strong").textContent, "Post");
assert.equal(t.querySelector(".toast-title").textContent, "Post was published");
assert.equal(t.querySelector(".toast-description").textContent, "One advisory");
assert.equal(t.dataset.tone, "positive");

// Close takes one down; the stack closes when it is empty.
for (const x of toasts()) x.querySelector(".toast-close").click();
assert.equal(toasts().length, 0);
assert.equal(open, false, "an empty stack closes");

// The time asked, then gone.
T.toast({ title: "Published 2 of 3" }, 30);
assert.equal(toasts()[0].style.getPropertyValue("--toast-ms"), "30ms");
await sleep(60);
assert.equal(toasts().length, 0, "gone after its time");

// Sticky: no timer, until taken down.
T.sticky("connect", { tone: "caution", title: "Trying to connect…" });
assert.equal(toasts().length, 1);
assert.ok(!toasts()[0].hasAttribute("data-timed"), "a sticky toast has no timed bar");
await sleep(20);
T.sticky("connect", null);
assert.equal(toasts().length, 0, "taken down with null");

// The `desk:toast` event.
window.dispatchEvent(new window.CustomEvent("phx:desk:toast", { detail: { tone: "positive", title: "Order reset" } }));
assert.equal(toasts().at(-1).querySelector("strong").textContent, "Order reset");
toasts().forEach((x) => x.remove());

// A flash in the carrier: once, as a toast, then cleared.
const carrier = doc.getElementById("dk-flash");
carrier.innerHTML = '<p data-kind="info">Unpublished</p><p data-kind="error">This workspace is suspended.</p>';
await sleep(0);
const [info, error] = toasts();
assert.equal(info.dataset.tone, "default");
assert.equal(info.textContent.includes("Unpublished"), true);
assert.equal(error.dataset.tone, "critical");
assert.equal(error.getAttribute("role"), "alert");
assert.deepEqual(pushes, [
  ["lv:clear-flash", { key: "info" }],
  ["lv:clear-flash", { key: "error" }],
]);
// The same words drawn again before the clear lands are not a second toast.
carrier.querySelector("p").setAttribute("data-x", "1");
await sleep(0);
assert.equal(toasts().length, 2);
// Cleared, then raised again: a new toast.
carrier.innerHTML = "";
await sleep(0);
carrier.innerHTML = '<p data-kind="info">Unpublished</p>';
await sleep(0);
assert.equal(pushes.length, 3);

console.log("desk toast: ok");
