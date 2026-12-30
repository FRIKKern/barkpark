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
let memberStatus;
let answer;
const deleteAll = (ids) => ({ status: 200, body: { result: { deleted: ids, gone: [], refused: [] } } });
const json = (status, body) => ({ ok: status < 400, status, json: async () => body });
window.fetch = async (url, init = {}) => {
  const path = String(url);
  const method = init.method || "GET";
  if (method !== "GET") calls.push({ path, method, headers: init.headers, body: init.body });
  if (path.endsWith("/delete-many")) {
    const { status, body } = answer(JSON.parse(init.body).ids);
    const gone = (body.result || body.error.details).deleted;
    hits = hits.filter((row) => !gone.includes(row.id));
    return json(status, body);
  }
  if (path.includes("/members")) return json(memberStatus, {});
  if (path.includes("/collections")) return json(200, { result: { collections: [{ id: "col-1", title: "Covers" }] } });
  return json(200, { result: { hits, total: hits.length, facets: {} } });
};
window.requestAnimationFrame = (fn) => setTimeout(fn, 0);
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

async function mount(n, scope = "/w/agency/p/default") {
  window.document.body.innerHTML = "";
  hits = library(n);
  calls = [];
  memberStatus = 200;
  answer = deleteAll;
  const el = window.document.createElement("bp-asset-explorer");
  if (scope) el.setAttribute("scope-prefix", scope);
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

let failed = 0;
let passed = 0;
async function check(name, fn) {
  try {
    await fn();
    passed += 1;
    console.log(`PASS  ${name}`);
  } catch (e) {
    failed += 1;
    console.log(`FAIL  ${name}\n      ${e.message.split("\n").slice(0, 12).join("\n      ")}`);
  }
}

// 5. Structure -> Media opens the same library inside the desk. Its tag must
//    hand over the workspace address, as the Media tab's does; without it an
//    upload goes to the address that refuses a signed-in account.
for (const page of ["media_live.ex", "studio_live/components.ex"]) {
  await check(page, async () => {
    const source = readFileSync(new URL(`../../lib/barkpark_web/live/studio/${page}`, import.meta.url), "utf8");
    const tags = source.match(/<bp-asset-explorer\s[\s\S]*?\/>/g) || [];
    assert.equal(tags.length, 1, `${page} renders the library once`);
    const el = await mount(1, /\sscope-prefix=\{[^}]*\bscope_prefix\b[^}]*\}/.test(tags[0]) ? "/w/agency/p/default" : "");
    await el._uploadFiles([new window.File(["x"], "a.png", { type: "image/png" })]);
    assert.deepEqual(calls.map((c) => c.path), [`${BASE}/upload`], "uploads to the workspace's address");
  });
}

// 6. A 401 says what did not happen, not that the session has ended, and the
//    first one still stops the run.
{
  const refusedWith = async (status, act) => {
    const el = await mount(3);
    const said = [];
    el._toast = (m) => said.push(m);
    memberStatus = status;
    answer = () => ({ status, body: { error: { details: { deleted: [] } } } });
    [0, 1, 2].forEach((i) => tickBox(el, i));
    await act(el);
    assert.equal(calls.length, 1, "the first refusal stops the run");
    return said;
  };
  const addAll = async (el) => {
    const folder = el.querySelector(".bp-ae-bulk-add");
    folder.value = "col-1";
    folder.dispatchEvent(new window.Event("change"));
    await tick(80);
  };
  await check("delete, 401", async () => {
    assert.deepEqual(await refusedWith(401, confirmDelete), ["Delete failed (401)"]);
  });
  await check("add to folder, 401", async () => {
    assert.deepEqual(await refusedWith(401, addAll), ["3 of 3 could not be added"]);
  });
  await check("add to folder, 403", async () => {
    assert.deepEqual(await refusedWith(403, addAll), ["You do not have permission to change these files."]);
  });
}

// 7. Another folder is opened: the ticks, the Delete question and the "Delete
//    anyway" list of the folder that was left go at once. Before, they stayed,
//    and could delete that folder's files while the new one was open.
{
  const file = (id) => ({
    id: `blob-${id}`,
    assetDocId: `asset-${id}`,
    originalName: `${id}.png`,
    mimeType: "image/png",
    thumbnailUrl: `/media/files/${id}.png`,
  });
  let folders; // folder id -> the files in it
  let inUse; // files documents use: refused without force
  let held; // request name -> { wait, open }: the answer waits for open()
  let broken; // the folder whose files cannot be read
  // The grid's end comes into view: jsdom has no layout, so the test says when.
  let atEnd;
  window.IntersectionObserver = class {
    constructor(seen) { atEnd = () => seen([{ isIntersecting: true }]); }
    observe() {}
    disconnect() {}
  };
  const hold = (name) => {
    let open;
    const wait = new Promise((r) => (open = r));
    held[name] = { wait };
    return async () => {
      delete held[name];
      open();
      await tick();
    };
  };
  window.fetch = async (url, init = {}) => {
    const path = String(url);
    const method = init.method || "GET";
    if (method !== "GET") calls.push({ path, method, headers: init.headers, body: init.body });
    const folder = (path.match(/\/collections\/([^/?]+)\/assets/) || [])[1];
    const name = path.endsWith("/delete-many") ? "delete" : folder || (path.includes("/collections") ? (method === "POST" ? "create" : "folders") : "all");
    const aborted = new Promise((_, no) => {
      if (init.signal) init.signal.addEventListener("abort", () => no(new window.DOMException("left", "AbortError")));
    });
    aborted.catch(() => {});
    if (held[name]) await Promise.race([held[name].wait, aborted]);
    if (name === "delete") {
      const { ids, force } = JSON.parse(init.body);
      const kept = force ? [] : ids.filter((id) => inUse.includes(id));
      const deleted = ids.filter((id) => !kept.includes(id));
      for (const id of Object.keys(folders)) folders[id] = folders[id].filter((f) => !deleted.includes(f.id));
      const lists = { deleted, gone: [], refused: kept.map((id) => ({ id, referencedByCount: 1 })) };
      return kept.length ? json(409, { error: { code: "conflict", details: lists } }) : json(200, { result: lists });
    }
    if (name === "create") {
      folders["col-new"] = [];
      return json(200, { result: { id: "col-new" } });
    }
    if (name === "folders") return json(200, { result: { collections: Object.keys(folders).map((id) => ({ id, title: id, kind: "folder" })) } });
    if (folder && folder === broken) return json(500, {});
    const list = folder ? folders[folder] : Object.values(folders).flat();
    const { offset, limit } = Object.fromEntries(new URL(path, "http://localhost/").searchParams);
    const page = list.slice(Number(offset), Number(offset) + Number(limit));
    return json(200, { result: { hits: page, total: list.length, facets: {} } });
  };

  // The library with folder A open and `ticks` ticked in it.
  async function inFolderA(...ticks) {
    folders = { "col-a": ["a1", "a2"].map(file), "col-b": ["b1", "b2"].map(file) };
    inUse = [];
    held = {};
    broken = null;
    const el = await mount(0);
    openFolder(el, "col-a");
    await tick();
    ticks.forEach((id) => clickBox(el, id));
    return el;
  }
  const openFolder = (el, id) => Array.from(el.querySelectorAll(".bp-ae-collection")).find((b) => b.dataset.id === id).click();
  const clickBox = (el, id) => el.querySelector(`.bp-ae-tick[data-tick-id="asset-${id}"]`)?.click();
  const newFolder = async (el) => {
    el.querySelector(".bp-ae-new-collection").focus();
    el.querySelector(".bp-ae-new-collection").click();
    el.querySelector(".bp-ae-modal-submit").click();
    await tick();
  };
  const question = (el) => el.querySelector(".bp-ae-bulk-confirm");
  const yes = async (el) => {
    question(el)?.querySelector(".bp-ae-bulk-confirm-ok").click();
    await tick();
  };
  // Everything a quick user can try on what is still on screen.
  async function tryToDelete(el, id) {
    clickBox(el, id);
    const card = el.querySelector(`[data-id="asset-${id}"]`);
    card?.dispatchEvent(new window.MouseEvent("click", { bubbles: true, cancelable: true, ctrlKey: true }));
    el.querySelector(".bp-ae-tick")?.focus();
    if (window.document.activeElement === window.document.body) el.querySelector(".bp-ae-card")?.focus();
    window.document.activeElement.dispatchEvent(new window.KeyboardEvent("keydown", { key: "a", ctrlKey: true, bubbles: true, cancelable: true }));
    el.querySelector(".bp-ae-bulk-delete").click();
    await yes(el);
    el.querySelector(".bp-ae-bulk-force")?.click();
    await yes(el);
  }
  const panel = (el) => el.querySelector(".bp-ae-bulk-refused");
  // jsdom gives focus to a hidden button too; a browser does not.
  const focusSeen = (el) => {
    const at = window.document.activeElement;
    return at !== el && el.contains(at) && !at.closest("[hidden]");
  };
  const toast = (el) => el.querySelector(".bp-ae-toast").textContent;
  const shown = (el) => Array.from(el.querySelectorAll(".bp-ae-card")).map((c) => c.dataset.id);

  // (a) A question left open while a new folder is on its way.
  await check("a Delete question does not outlive its folder", async () => {
    const el = await inFolderA("a1");
    const created = hold("create");
    await newFolder(el);
    el.querySelector(".bp-ae-bulk-delete").click();
    assert.ok(question(el), "the question is asked in folder A");
    await created();
    assert.equal(el._collectionId, "col-new", "the new folder is open");
    const stayed = !!question(el);
    await yes(el);
    assert.deepEqual(deletes(), [], "nothing from folder A is deleted in the new folder");
    assert.equal(stayed, false, "the question is gone");
    assert.ok(focusSeen(el), "focus is on something that can be seen");
  });

  await check("a Delete anyway question does not outlive its folder", async () => {
    const el = await inFolderA("a1");
    inUse = ["blob-a1"];
    el.querySelector(".bp-ae-bulk-delete").click();
    await yes(el);
    assert.equal(panel(el).hidden, false, "the file in use is kept and named");
    const created = hold("create");
    await newFolder(el);
    el.querySelector(".bp-ae-bulk-force").click();
    assert.ok(question(el), "the question is asked in folder A");
    await created();
    const stayed = !!question(el);
    await yes(el);
    assert.deepEqual(deletes().filter((d) => d.force), [], "nothing is force-deleted in the new folder");
    assert.equal(stayed, false, "the question is gone");
    assert.equal(panel(el).hidden, true, "so is the list it came from");
    assert.ok(focusSeen(el), "focus is on something that can be seen");
  });

  await check("the Delete anyway list goes when another folder is opened", async () => {
    const el = await inFolderA("a1");
    inUse = ["blob-a1"];
    el.querySelector(".bp-ae-bulk-delete").click();
    await yes(el);
    assert.equal(panel(el).hidden, false, "the file in use is kept and named");
    openFolder(el, "col-b");
    const stayed = !panel(el).hidden;
    await tick();
    el.querySelector(".bp-ae-bulk-force")?.click();
    await yes(el);
    assert.deepEqual(deletes().filter((d) => d.force), [], "folder A's file is not force-deleted from folder B");
    assert.equal(stayed, false, "the list is gone at once");
  });

  // (b) The old list is still on screen: each way out of folder A.
  const pill = (el) => el.querySelector('.bp-ae-pill[data-field="collection"]').click();
  const ways = [
    ["another folder", "col-b", (el) => openFolder(el, "col-b")],
    ["All assets", "all", (el) => openFolder(el, "")],
    ["a file type", "all", (el) => el.querySelector('.bp-ae-filter[data-kind="image"]').click()],
    ["the folder's pill", "all", pill],
    ["a new folder, before the folders are read", "folders", newFolder],
    ["a new folder, before its files are read", "col-new", newFolder],
  ];
  for (const [way, name, leave] of ways) {
    await check(`old ticks and Delete do nothing on the way to ${way}`, async () => {
      const el = await inFolderA("a1");
      const arrive = hold(name);
      await leave(el);
      const left = ticked(el);
      assert.deepEqual(shown(el), ["asset-a1", "asset-a2"], "the old list is still on screen");
      await tryToDelete(el, "a2");
      assert.deepEqual(deletes(), [], "no file of folder A is deleted");
      assert.deepEqual(left, [], "the ticks went at once");
      assert.equal(el.querySelector(".bp-ae-bulk").hidden, true, "so did the bar");
      await arrive();
      assert.deepEqual(ticked(el), [], "and none come back with the new list");
    });
  }

  await check("a late list of the old folder cannot be deleted from in the new one", async () => {
    const el = await inFolderA();
    const listed = hold("col-a");
    el.querySelector(".bp-ae-sort").dispatchEvent(new window.Event("change"));
    hold("folders");
    await newFolder(el);
    await listed();
    assert.equal(el._collectionId, "col-new", "the new folder is open");
    await tryToDelete(el, "a1");
    assert.deepEqual(deletes(), []);
  });

  // The next page is asked for while a folder is being made: it is the new
  // folder's, and must not make the old files on screen count as that folder's.
  const nextPage = [
    ["Load more", (el) => el.querySelector(".bp-ae-load-more").click()],
    ["scrolling to the end", () => atEnd()],
  ];
  // Folder A with one of its two files read.
  async function halfOfFolderA() {
    const el = await inFolderA();
    el._pageSize = 1;
    el.querySelector(".bp-ae-sort").dispatchEvent(new window.Event("change"));
    await tick();
    assert.deepEqual(shown(el), ["asset-a1"], "there is more to read in folder A");
    return el;
  }
  for (const [way, more] of nextPage) {
    for (const [answer, fails] of [["is empty", false], ["cannot be read", true]]) {
      await check(`${way} on the way to a new folder that ${answer} does not unlock the old files`, async () => {
        const el = await halfOfFolderA();
        const listed = hold("folders");
        if (fails) broken = "col-new";
        await newFolder(el);
        more(el);
        await tryToDelete(el, "a1");
        await tick();
        await tryToDelete(el, "a1");
        assert.deepEqual(deletes(), [], "no file of folder A is deleted in the new folder");
        assert.deepEqual(shown(el), [], "folder A's files are not shown as the new folder's");
        broken = null;
        await listed();
        assert.deepEqual(shown(el), []);
        assert.deepEqual(ticked(el), []);
      });
    }
    await check(`control: ${way} in the folder on screen adds the next files and keeps the ticks`, async () => {
      const el = await halfOfFolderA();
      clickBox(el, "a1");
      more(el);
      await tick();
      assert.deepEqual(shown(el), ["asset-a1", "asset-a2"]);
      assert.deepEqual(ticked(el), ["asset-a1"]);
    });
  }

  // (c) The answer to a delete comes after its folder was left.
  await check("a late refusal does not offer Delete anyway in the next folder", async () => {
    const el = await inFolderA("a1");
    inUse = ["blob-a1"];
    const answered = hold("delete");
    el.querySelector(".bp-ae-bulk-delete").click();
    await yes(el);
    openFolder(el, "col-b");
    await tick();
    await answered();
    const offered = !panel(el).hidden;
    el.querySelector(".bp-ae-bulk-force")?.click();
    await yes(el);
    assert.deepEqual(deletes().filter((d) => d.force), [], "folder A's file is not force-deleted from folder B");
    assert.equal(offered, false, "folder B shows no list from folder A");
    assert.equal(toast(el), "1 file was not deleted", "it is still said that the file was kept");
    clickBox(el, "b1");
    assert.deepEqual(ticked(el), ["asset-b1"], "folder B can be worked in");
  });

  // Back in folder A, but its list has not come again when the answer does.
  for (const [seen, slow] of [["after folder B was read", false], ["before folder B was read", true]]) {
    await check(`a refusal is told to a user who went back ${seen}, also while the list is slow`, async () => {
      const el = await inFolderA("a1");
      inUse = ["blob-a1"];
      const answered = hold("delete");
      el.querySelector(".bp-ae-bulk-delete").click();
      await yes(el);
      if (slow) hold("col-b");
      openFolder(el, "col-b");
      await tick();
      const listed = hold("col-a");
      openFolder(el, "col-a");
      await tick();
      await answered();
      const told = () => !panel(el).hidden && /1 file was not deleted.*a1\.png/.test(panel(el).textContent);
      assert.ok(told(), "the file that was kept is named before the list comes");
      await listed();
      assert.ok(told(), "and still named after");
      assert.deepEqual(shown(el), ["asset-a1", "asset-a2"]);
      el.querySelector(".bp-ae-bulk-force").click();
      await yes(el);
      assert.deepEqual(deletes()[1], { ids: ["blob-a1"], force: true }, "Delete anyway works in its own folder");
    });
  }

  // (d) Controls: these hold before and after.
  await check("control: Delete in the folder on screen works, also after a switch", async () => {
    const el = await inFolderA("a1");
    openFolder(el, "col-b");
    await tick();
    assert.deepEqual(shown(el), ["asset-b1", "asset-b2"]);
    clickBox(el, "b2");
    el.querySelector(".bp-ae-bulk-delete").click();
    await yes(el);
    assert.deepEqual(deletes(), [{ ids: ["blob-b2"] }]);
    assert.deepEqual(shown(el), ["asset-b1"]);
    openFolder(el, "col-a");
    await tick();
    clickBox(el, "a1");
    el.querySelector(".bp-ae-bulk-delete").click();
    await yes(el);
    assert.deepEqual(deletes()[1], { ids: ["blob-a1"] });
  });

  await check("control: a new order in the same folder keeps the ticks and the list", async () => {
    const el = await inFolderA("a1", "a2");
    inUse = ["blob-a1"];
    el.querySelector(".bp-ae-bulk-delete").click();
    await yes(el);
    el.querySelector(".bp-ae-sort").dispatchEvent(new window.Event("change"));
    await tick();
    assert.deepEqual(ticked(el), ["asset-a1"]);
    assert.equal(panel(el).hidden, false);
    el.querySelector(".bp-ae-bulk-force").click();
    await yes(el);
    assert.deepEqual(deletes()[1], { ids: ["blob-a1"], force: true });
  });

  await check("control: back in the folder before the answer, the refusal is offered there", async () => {
    const el = await inFolderA("a1");
    inUse = ["blob-a1"];
    const answered = hold("delete");
    el.querySelector(".bp-ae-bulk-delete").click();
    await yes(el);
    openFolder(el, "col-b");
    await tick();
    openFolder(el, "col-a");
    await tick();
    await answered();
    assert.equal(panel(el).hidden, false);
    assert.match(panel(el).textContent, /a1\.png/);
  });
}

dom.window.close();
console.log(`workspace, refusals and folder switch: ${passed} passed, ${failed} failed`);
if (!failed) console.log("ok asset explorer bulk: one delete-many call, refusals kept and named, chunks of 100, drop uploads, workspace address, true words on a 401, nothing left over from another folder");
process.exit(failed ? 1 : 0);
