// task-d621afa4baf3e166: the media library selected one file, could not delete
// at all, and uploaded only through the file input. bp-asset-explorer-bulk.js
// adds tick boxes, a bulk bar (delete, add to folder) and drop-to-upload.
// Run: node ../paper-editor-host-tests/__asset_explorer_bulk.test.mjs
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { JSDOM } from "./jsdom.mjs";

const dom = new JSDOM("<!doctype html><html><body></body></html>", {
  runScripts: "outside-only",
  pretendToBeVisual: true,
  url: "http://localhost/",
});
const { window } = dom;
const BASE = "/w/agency/p/default/v1/media/production";

// The fake server: `hits` is the library, `answer` decides each delete-many.
let hits = [];
let calls = [];
let answer = (ids) => ({ status: 200, body: { result: { deleted: ids, gone: [], refused: [] } } });
const json = (status, body) => ({ ok: status < 400, status, json: async () => body });
window.fetch = async (url, init = {}) => {
  const path = String(url);
  const method = init.method || "GET";
  if (method !== "GET") calls.push({ path, method, headers: init.headers, body: init.body });
  if (path.endsWith("/delete-many")) {
    const { status, body } = answer(JSON.parse(init.body).ids);
    const out = body.result || body.error.details;
    const gone = out.deleted.concat(out.gone || []);
    hits = hits.filter((row) => !gone.includes(row.id));
    return json(status, body);
  }
  if (path.includes("/collections")) return json(200, { result: { collections: [{ id: "col-1", title: "Covers" }] } });
  return json(200, { result: { hits, total: hits.length, facets: {} } });
};
window.requestAnimationFrame = (fn) => setTimeout(fn, 0);
// jsdom has no layout; the inspector scrolls a picked card into view.
window.Element.prototype.scrollIntoView = () => {};
for (const file of ["bp-search-intel.js", "bp-modal-focus.js", "bp-asset-explorer-bulk.js", "bp-asset-explorer.js"]) {
  window.eval(readFileSync(new URL(`../../priv/static/assets/${file}`, import.meta.url), "utf8"));
}

const tick = (ms = 30) => new Promise((r) => setTimeout(r, ms));
const library = (n) =>
  Array.from({ length: n }, (_, i) => ({
    id: `blob-${i}`,
    assetDocId: `asset-${i}`,
    originalName: `file-${i}.png`,
    mimeType: "image/png",
    thumbnailUrl: `/media/files/t-${i}.png`,
  }));

async function mount(n) {
  window.document.body.innerHTML = "";
  hits = library(n);
  calls = [];
  const el = window.document.createElement("bp-asset-explorer");
  el.setAttribute("scope-prefix", "/w/agency/p/default");
  el._pageSize = 500;
  window.document.body.appendChild(el);
  await tick(60);
  return el;
}
const box = (el, i) => el.querySelector(`.bp-ae-tick[data-tick-id="asset-${i}"]`);
const tickBox = (el, i, opts = {}) =>
  box(el, i).dispatchEvent(new window.MouseEvent("click", { bubbles: true, cancelable: true, ...opts }));
const ticked = (el) => Array.from(el.querySelectorAll(".bp-ae-tick:checked")).map((b) => b.dataset.tickId);
const deletes = () => calls.filter((c) => c.path === `${BASE}/delete-many`).map((c) => JSON.parse(c.body));
async function confirmDelete(el, trigger = ".bp-ae-bulk-delete") {
  el.querySelector(trigger).click();
  const dialog = el.querySelector(".bp-ae-bulk-confirm");
  assert.ok(dialog, "Delete asks first, in a dialog");
  assert.equal(deletes().length - confirmDelete.before, 0, "nothing is sent before the confirm");
  dialog.querySelector(".bp-ae-bulk-confirm-ok").click();
  await tick(80);
  return dialog;
}
confirmDelete.before = 0;

// 1. Two ticked files, Delete, confirm: ONE delete-many call, both ids, no force.
{
  const el = await mount(3);
  assert.equal(el.querySelector(".bp-ae-bulk").hidden, true, "no bar while nothing is ticked");
  tickBox(el, 0);
  tickBox(el, 2);
  assert.deepEqual(ticked(el), ["asset-0", "asset-2"]);
  assert.equal(el.querySelector(".bp-ae-bulk").hidden, false);
  assert.equal(el.querySelector(".bp-ae-bulk-count").textContent, "2 selected");
  assert.equal(el.querySelector(".bp-ae-bulk-live").textContent, "2 selected", "the count is announced");
  assert.equal(el._selected, null, "ticking does not open the inspector");

  const dialog = await confirmDelete(el);
  assert.match(dialog.querySelector(".bp-ae-modal-title").textContent, /Delete 2 files\?/);
  assert.deepEqual(deletes(), [{ ids: ["blob-0", "blob-2"] }], "one call, both ids, no force");
  assert.equal(calls[0].headers["x-requested-with"], "bp-asset-explorer", "sent with the explorer's own headers");
  assert.deepEqual(ticked(el), [], "ticks on deleted files go away");
  assert.equal(el.querySelectorAll(".bp-ae-tick").length, 1, "the grid reloaded without them");
  assert.equal(el.querySelector(".bp-ae-bulk").hidden, true);
}

// 2. A refused file stays ticked and says how many documents use it; force is
//    sent only after "Delete anyway" and its own confirm.
{
  const el = await mount(3);
  answer = (ids) => ({
    status: 409,
    body: {
      error: {
        code: "conflict",
        details: {
          deleted: ids.filter((id) => id !== "blob-1"),
          gone: [],
          refused: [{ id: "blob-1", code: "conflict", message: "refusing", referencedByCount: 3 }],
        },
      },
    },
  });
  tickBox(el, 0);
  tickBox(el, 1);
  await confirmDelete(el);
  assert.deepEqual(deletes(), [{ ids: ["blob-0", "blob-1"] }]);
  assert.deepEqual(ticked(el), ["asset-1"], "the refused file stays ticked");
  const panel = el.querySelector(".bp-ae-bulk-refused");
  assert.equal(panel.hidden, false);
  assert.match(panel.textContent, /1 file was not deleted/);
  assert.match(panel.textContent, /file-1\.png/);
  assert.match(panel.textContent, /Used by 3 documents/);

  answer = (ids) => ({ status: 200, body: { result: { deleted: ids, gone: [], refused: [] } } });
  confirmDelete.before = 1;
  const dialog = await confirmDelete(el, ".bp-ae-bulk-force");
  assert.match(dialog.textContent, /will show a broken file/);
  assert.deepEqual(deletes()[1], { ids: ["blob-1"], force: true }, "force goes only with the second confirm");
  assert.equal(el.querySelector(".bp-ae-bulk-refused").hidden, true);
  assert.deepEqual(ticked(el), []);
  confirmDelete.before = 0;
}

// 3. Shift+click ticks the range, Ctrl+A ticks everything loaded, Escape
//    clears, and 101 ids go in two calls of at most 100.
{
  const el = await mount(101);
  tickBox(el, 2);
  tickBox(el, 5, { shiftKey: true });
  assert.deepEqual(ticked(el), ["asset-2", "asset-3", "asset-4", "asset-5"]);
  const key = (k, opts = {}) =>
    window.document.dispatchEvent(new window.KeyboardEvent("keydown", { key: k, bubbles: true, cancelable: true, ...opts }));
  key("Escape");
  assert.deepEqual(ticked(el), [], "Escape clears the ticks");
  box(el, 0).focus();
  key("a", { ctrlKey: true });
  assert.equal(ticked(el).length, 101, "Ctrl+A in the grid ticks every loaded file");

  await confirmDelete(el);
  const sent = deletes();
  assert.deepEqual(sent.map((b) => b.ids.length), [100, 1], "101 ids are sent in chunks of at most 100");
  assert.equal(new Set(sent.flatMap((b) => b.ids)).size, 101);
  assert.ok(sent.every((b) => !("force" in b)));
}

// 4. A file drop uploads through the Upload button's path, once per file; a
//    drag that carries no files is ignored.
{
  const el = await mount(1);
  const wrap = el.querySelector(".bp-ae-grid-wrap");
  const drag = (type, dataTransfer) => {
    const e = new window.Event(type, { bubbles: true, cancelable: true });
    Object.defineProperty(e, "dataTransfer", { value: dataTransfer });
    wrap.dispatchEvent(e);
    return e;
  };
  const files = ["a.png", "b.png"].map((n) => new window.File(["x"], n, { type: "image/png" }));

  const text = drag("dragenter", { types: ["text/plain"], files: [] });
  assert.equal(text.defaultPrevented, false, "a text drag is left to the browser");
  assert.equal(wrap.classList.contains("is-drop-target"), false);
  drag("drop", { types: ["text/plain"], files: [] });

  drag("dragenter", { types: ["Files"], files });
  assert.equal(wrap.classList.contains("is-drop-target"), true, "the drop zone shows while files are over the grid");
  const dropped = drag("drop", { types: ["Files"], files });
  assert.equal(dropped.defaultPrevented, true);
  assert.equal(wrap.classList.contains("is-drop-target"), false);
  await tick(60);
  const uploads = calls.filter((c) => c.path === `${BASE}/upload`);
  assert.equal(uploads.length, 2, "one upload per dropped file");
  assert.ok(uploads.every((c) => c.method === "POST" && c.headers["x-requested-with"] === "bp-asset-explorer"));
}

// 5. task-5dee1f8c0a00e6fb: a double click on the confirm. The browser sends
//    click, click, dblclick to whatever is under the pointer; once the dialog
//    is gone that is a file card, whose dblclick opens the file and leaves the
//    page mid-delete. The dialog stays, its confirm off, until the grid reloads.
{
  const el = await mount(3);
  const opened = [];
  el._openDoc = (doc) => opened.push(doc._id);
  tickBox(el, 0);
  tickBox(el, 1);
  el.querySelector(".bp-ae-bulk-delete").click();
  const dialog = el.querySelector(".bp-ae-bulk-confirm");
  const ok = dialog.querySelector(".bp-ae-bulk-confirm-ok");
  // No layout in jsdom: the top element at the pointer is the confirm while
  // the dialog is in the page, else the card under it.
  const under = () => (dialog.isConnected ? ok : el.querySelector('.bp-ae-card[data-id="asset-2"]'));
  const mouse = (type, detail) => new window.MouseEvent(type, { bubbles: true, cancelable: true, detail });
  ok.dispatchEvent(mouse("click", 1));
  for (const [type, detail] of [["click", 2], ["dblclick", 2]]) {
    const target = under();
    // A browser sends no mouse events to a disabled button.
    if (!target.disabled) target.dispatchEvent(mouse(type, detail));
  }
  assert.equal(dialog.isConnected, true, "the confirm stays up while the delete runs");
  assert.equal(ok.disabled, true, "and cannot be pressed again");
  assert.equal(window.document.activeElement, dialog, "the busy dialog holds focus itself");
  await tick(80);
  assert.deepEqual(deletes(), [{ ids: ["blob-0", "blob-1"] }], "a double click sends one delete");
  assert.deepEqual(opened, [], "a double click on the confirm does not open a file and leave the page");
  assert.equal(el._selected, null, "nor open one in the inspector");
  assert.equal(dialog.isConnected, false, "the confirm closes when the grid reloads");
  assert.equal(el.querySelectorAll(".bp-ae-tick").length, 1, "the grid reloaded without the deleted files");
  assert.equal(el.querySelector(".bp-ae-bulk").hidden, true, "nothing ticked: the bar hides");
  assert.equal(window.document.activeElement, box(el, 2), "focus lands on the grid, not the hidden bar");
}

// 6. A later chunk fails after the first one deleted 90 and found 10 already
//    gone: the message counts the 90 this delete removed, not 100.
{
  const el = await mount(150);
  const toasts = [];
  const toast = el._toast.bind(el);
  el._toast = (msg) => {
    toasts.push(msg);
    toast(msg);
  };
  let n = 0;
  answer = (ids) =>
    ++n === 1
      ? { status: 200, body: { result: { deleted: ids.slice(10), gone: ids.slice(0, 10), refused: [] } } }
      : { status: 500, body: { error: { code: "internal", details: { deleted: [] } } } };
  box(el, 0).focus();
  window.document.dispatchEvent(new window.KeyboardEvent("keydown", { key: "a", ctrlKey: true, bubbles: true, cancelable: true }));
  await confirmDelete(el);
  assert.deepEqual(deletes().map((b) => b.ids.length), [100, 50]);
  assert.equal(toasts.length, 1);
  assert.match(toasts[0], /Delete failed \(500\)/, "the failure is named");
  assert.match(toasts[0], /90 files deleted/, "and how many this delete removed before it");
  assert.doesNotMatch(toasts[0], /100 files/, "files already gone are not counted as deleted");
  assert.equal(ticked(el).length, 50, "the 50 not deleted stay ticked");
  answer = (ids) => ({ status: 200, body: { result: { deleted: ids, gone: [], refused: [] } } });
}

// Collects the explorer's toasts.
const toastsOf = (el) => {
  const toasts = [];
  const toast = el._toast.bind(el);
  el._toast = (msg) => {
    toasts.push(msg);
    toast(msg);
  };
  return toasts;
};

// 7. Nothing deleted before the failure: the message names the failure only.
{
  const el = await mount(2);
  const toasts = toastsOf(el);
  answer = () => ({ status: 500, body: { error: { code: "internal", details: { deleted: [] } } } });
  tickBox(el, 0);
  await confirmDelete(el);
  assert.deepEqual(toasts, ["Delete failed (500)"], "no deleted count when nothing was deleted");
  assert.deepEqual(ticked(el), ["asset-0"], "the file stays ticked");
  assert.equal(el.querySelector(".bp-ae-bulk-confirm"), null, "the confirm closes");
  assert.equal(window.document.activeElement, el.querySelector(".bp-ae-bulk-delete"), "focus goes back to the visible bar");
  answer = (ids) => ({ status: 200, body: { result: { deleted: ids, gone: [], refused: [] } } });
}

// 8. The reload is slow: the dialog stays, both buttons off, focus on it and
//    Tab kept there, until the reload lands; then focus goes to the grid.
{
  const el = await mount(3);
  const reload = el._loadAssets.bind(el);
  let land;
  const held = new Promise((r) => (land = r));
  el._loadAssets = () => held.then(() => reload());
  tickBox(el, 0);
  el.querySelector(".bp-ae-bulk-delete").click();
  const dialog = el.querySelector(".bp-ae-bulk-confirm");
  dialog.querySelector(".bp-ae-bulk-confirm-ok").click();
  await tick(80);
  assert.deepEqual(deletes(), [{ ids: ["blob-0"] }], "the delete went out");
  assert.equal(dialog.isConnected, true, "the dialog waits for the reload");
  assert.equal(dialog.querySelector(".bp-ae-bulk-confirm-ok").disabled, true);
  assert.equal(dialog.querySelector(".bp-ae-bulk-confirm-cancel").disabled, true);
  assert.equal(dialog.getAttribute("aria-busy"), "true");
  assert.equal(window.document.activeElement, dialog, "focus is on the busy dialog");
  for (const shiftKey of [false, true]) {
    const tab = new window.KeyboardEvent("keydown", { key: "Tab", shiftKey, bubbles: true, cancelable: true });
    window.document.activeElement.dispatchEvent(tab);
    assert.equal(tab.defaultPrevented, true, "Tab does not leave the busy dialog");
    assert.equal(window.document.activeElement, dialog);
  }
  window.document.dispatchEvent(new window.KeyboardEvent("keydown", { key: "Escape", bubbles: true, cancelable: true }));
  assert.equal(dialog.isConnected, true, "Escape does not close it mid-delete");
  land();
  await tick(80);
  assert.equal(dialog.isConnected, false, "the dialog closes when the reload lands");
  assert.equal(window.document.activeElement, box(el, 1), "focus goes to the grid's first file");
}

// 9. The reload fails: the dialog still closes and focus lands somewhere seen.
{
  const el = await mount(1);
  el._loadAssets = () => Promise.reject(new Error("reload failed"));
  tickBox(el, 0);
  const dialog = await confirmDelete(el);
  assert.equal(dialog.isConnected, false, "a failed reload does not leave the dialog up");
  const active = window.document.activeElement;
  assert.notEqual(active, window.document.body, "focus is not lost");
  assert.equal(active.closest("[hidden]"), null, "nor left in the hidden bar");
  assert.equal(active, box(el, 0), "the grid was not redrawn, so it goes to the file still shown");
}

dom.window.close();
console.log("ok asset explorer bulk: one delete-many call, refusals kept and named, chunks of 100, drop uploads, double-click confirm, partial failure count, busy focus, reload held and failed");
process.exit(0);
