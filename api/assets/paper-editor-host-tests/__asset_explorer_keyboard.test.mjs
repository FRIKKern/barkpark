// task-6553d48bdfa3035d: Upload was <label><input type=file hidden></label>.
// A hidden input takes no focus, so Tab skipped it and a keyboard user could
// not upload. The library toggles showed their state only as a CSS class.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { JSDOM } from "./jsdom.mjs";

const dom = new JSDOM("<!doctype html><html><body></body></html>", {
  runScripts: "outside-only",
  pretendToBeVisual: true,
  url: "http://localhost/",
});
const { window } = dom;
window.fetch = async () => ({
  ok: true,
  status: 200,
  json: async () => ({ result: { assets: [], collections: [{ id: "col-1", title: "Covers" }] } }),
});
for (const file of ["bp-search-intel.js", "bp-asset-explorer-usage.js", "bp-asset-explorer.js"]) {
  window.eval(readFileSync(new URL(`../../priv/static/assets/${file}`, import.meta.url), "utf8"));
}

const el = window.document.createElement("bp-asset-explorer");
el.setAttribute("scope-prefix", "/w/agency/p/default");
window.document.body.appendChild(el);
const tick = (ms = 50) => new Promise((r) => setTimeout(r, ms));
await tick();

const pressed = (sel) =>
  Array.from(el.querySelectorAll(sel)).map((b) => `${b.textContent.trim()}=${b.getAttribute("aria-pressed")}`);

// task-c83e2f5bc6be8182: the search box drives a role=listbox of suggestions
// through aria-expanded/aria-controls, which are only allowed (and only
// announced) on a combobox (axe aria-allowed-attr).
const search = el.querySelector(".bp-ae-search");
assert.equal(search.getAttribute("role"), "combobox", "the suggesting search box is a combobox");
assert.equal(search.getAttribute("aria-autocomplete"), "list");
assert.equal(search.getAttribute("aria-controls"), "bp-ae-suggest-list");
assert.equal(el.querySelector("#bp-ae-suggest-list").getAttribute("role"), "listbox");

// Upload is a real, focusable button that opens the file input.
const upload = el.querySelector(".bp-ae-upload");
assert.equal(upload.tagName, "BUTTON", "Upload is a button, so Tab reaches it");
upload.focus();
assert.equal(window.document.activeElement, upload);
const input = el.querySelector(".bp-ae-upload-input");
let opened = 0;
input.click = () => opened++;
upload.click();
assert.equal(opened, 1, "activating Upload opens the file chooser");

// Choosing files still goes through the same uploader.
const sent = [];
el._uploadFiles = (files) => sent.push(files.map((f) => f.name));
Object.defineProperty(input, "files", {
  configurable: true,
  value: [new window.File(["x"], "a.png", { type: "image/png" })],
});
input.dispatchEvent(new window.Event("change"));
assert.equal(JSON.stringify(sent), JSON.stringify([["a.png"]]), "choosing a file still uploads it");

// Toggles expose their state, and it follows a change.
assert.deepEqual(pressed(".bp-ae-view-btn"), ["Grid=true", "List=false"]);
el.querySelector(".bp-ae-view-list").click();
assert.deepEqual(pressed(".bp-ae-view-btn"), ["Grid=false", "List=true"]);

assert.equal(pressed(".bp-ae-filter")[0], "All=true");
assert.ok(pressed(".bp-ae-filter").slice(1).every((p) => p.endsWith("=false")));
el.querySelector('.bp-ae-filter[data-kind="image"]').click();
await tick();
assert.equal(el.querySelector('.bp-ae-filter[data-kind="image"]').getAttribute("aria-pressed"), "true");
assert.equal(el.querySelector('.bp-ae-filter[data-kind="all"]').getAttribute("aria-pressed"), "false");

assert.deepEqual(pressed(".bp-ae-collection"), ["All assets=true", "Covers=false"]);
el.querySelector('.bp-ae-collection[data-id="col-1"]').click();
await tick();
assert.deepEqual(pressed(".bp-ae-collection"), ["All assets=false", "Covers=true"]);

assert.equal(el.querySelector(".bp-ae-new-collection").getAttribute("aria-label"), "New folder");

// The inspector belongs to the file it shows. Each answer below is held back
// and given by hand, so one for file A can land after file B was selected.
// It used to be painted onto B: A's lock, A's address under Copy link, and a
// Check out that locked A.
const hits = ["a", "b"].map((x) => ({
  id: `blob-${x}`,
  assetDocId: `asset-${x}`,
  originalName: `${x}.png`,
  mimeType: "image/png",
  originalUrl: `/media/files/${x}-list-original.png`,
  previewUrl: `/media/files/${x}-list-preview.png`,
  thumbnailUrl: `/media/files/${x}-list-thumb.png`,
}));
const detail = (x, asset = {}, extra = {}) => ({
  id: `blob-${x}`,
  originalUrl: `/media/files/${x}-original.png`,
  previewUrl: `/media/files/${x}-preview.png`,
  thumbnailUrl: `/media/files/${x}-thumb.png`,
  visibility: "public",
  asset: { title: `${x}.png`, ...asset },
  ...extra,
});
const lockedDetail = (x, who) => detail(x, { checkedOutBy: "user:1" }, { checkoutLabel: who });
const relatedTo = (title) => ({
  outbound: [{ relation: "derivative", asset: { asset: { title } } }],
  inbound: [],
});

let waiting = [];
let folders = [];
const reply = (status, result) => ({ ok: status < 400, status, json: async () => ({ result }) });
window.fetch = (url, opts) => {
  const path = String(url);
  const folder = path.match(/\/collections\/(col-[ab])\/share$/);
  const m = folder || path.match(/\/blob-([ab])(?:\/(relations|checkout|undo-checkout))?(?:\?|$)/);
  if (m) {
    return new Promise((resolve, reject) =>
      waiting.push({
        file: m[1],
        what: folder
          ? opts.method === "DELETE" ? "revoke" : "share"
          : path.includes("/members/") ? "member" : m[2] || "detail",
        answer: (status, result) => resolve(reply(status, result)),
        fail: () => reject(new Error("offline")),
      }),
    );
  }
  if (/\/collections\?/.test(path)) return Promise.resolve(reply(200, { collections: folders }));
  return Promise.resolve(reply(200, { hits, total: hits.length, facets: {} }));
};
const copied = [];
Object.defineProperty(window.navigator, "clipboard", {
  configurable: true,
  value: { writeText: async (text) => void copied.push(text) },
});
// jsdom has no layout: selecting scrolls the card into view.
window.HTMLElement.prototype.scrollIntoView = () => {};

const asked = (file, what) => waiting.filter((w) => w.file === file && w.what === what).length;
// The oldest unanswered request of this kind.
const take = (file, what) => {
  const i = waiting.findIndex((w) => w.file === file && w.what === what);
  assert.notEqual(i, -1, `a ${what} request for file ${file} is waiting`);
  return waiting.splice(i, 1)[0];
};
const give = async (request, status, result) => {
  request.answer(status, result);
  await tick(10);
};

async function library() {
  waiting = [];
  const ex = window.document.createElement("bp-asset-explorer");
  ex.setAttribute("scope-prefix", "/w/agency/p/default");
  window.document.body.appendChild(ex);
  await tick();
  const body = ex.querySelector(".bp-ae-inspector-body");
  const part = (name) => body.querySelector(`.bp-ae-${name}`);
  return {
    ex,
    body,
    part,
    select(x) {
      const card = ex.querySelector(`.bp-ae-grid [data-id="asset-${x}"]`);
      assert.ok(card, `file ${x} is in the list`);
      card.click();
      assert.equal(part("inspector-title").textContent, `${x}.png`);
    },
    copy(kind) {
      const before = copied.length;
      part("copy-toggle").click();
      body.querySelector(`.bp-ae-copy-dropdown [data-link="${kind}"]`).click();
      assert.equal(copied.length, before + 1, `Copy link, ${kind}, copies one address`);
      return copied[copied.length - 1];
    },
    // What the panel says about the lock: the badge, and which button is offered.
    lock() {
      return {
        badge: part("checkout-row").hidden ? "" : part("checkout-row").textContent,
        checkOut: !part("checkout").hidden,
        release: !part("undo-checkout").hidden,
      };
    },
  };
}
const UNKNOWN = { badge: "", checkOut: false, release: false };
const FREE = { badge: "", checkOut: true, release: false };
const lockedBy = (who) => ({ badge: `Checked out by ${who}`, checkOut: false, release: true });

// 1. A's answer lands after B's: everything in the panel is still B's.
{
  const lib = await library();
  lib.select("a");
  lib.select("b");
  const lateA = take("a", "detail");
  await give(take("b", "detail"), 200, detail("b"));
  assert.deepEqual(lib.lock(), FREE);
  lib.part("checkout").focus();
  const shown = lib.body.innerHTML;

  await give(lateA, 200, lockedDetail("a", "Kari Eksempel"));
  assert.equal(lib.copy("original"), "/media/files/b-original.png", "Copy link gives the shown file's address");
  assert.equal(lib.copy("preview"), "/media/files/b-preview.png");
  assert.equal(lib.copy("thumb"), "/media/files/b-thumb.png");
  assert.deepEqual(lib.lock(), FREE, "A's lock is not shown on B");
  assert.equal(lib.body.innerHTML, shown, "A's late answer changes nothing in B's panel");
  assert.equal(window.document.activeElement, lib.part("checkout"), "focus stays on B's Check out");
  assert.equal(asked("a", "relations"), 0, "A's relations are not read for B's panel");

  lib.part("checkout").click();
  assert.equal(asked("b", "checkout"), 1, "Check out locks the shown file");
  assert.equal(asked("a", "checkout"), 0, "Check out never locks the file left behind");
}

// 2. A's answer lands while B's is still on the way: B offers no lock button
// yet, a press does nothing, and Copy link already gives B's address.
{
  const lib = await library();
  lib.select("a");
  lib.select("b");
  await give(take("a", "detail"), 200, detail("a"));
  assert.deepEqual(lib.lock(), UNKNOWN, "B's lock is unknown until B's own answer");
  lib.part("checkout").click();
  lib.part("undo-checkout").click();
  for (const x of ["a", "b"]) {
    assert.equal(asked(x, "checkout") + asked(x, "undo-checkout"), 0, `no lock change is sent for ${x}`);
  }
  assert.equal(lib.copy("original"), "/media/files/b-list-original.png");
  await give(take("b", "detail"), 200, lockedDetail("b", "Kari Eksempel"));
  assert.deepEqual(lib.lock(), lockedBy("Kari Eksempel"), "B's own answer is used");
  assert.equal(lib.copy("original"), "/media/files/b-original.png");
}

// 3. B has no relations of its own: A's never stand under it.
{
  const lib = await library();
  lib.select("a");
  lib.select("b");
  const lateA = take("a", "detail");
  await give(take("b", "detail"), 200, detail("b"));
  await give(take("b", "relations"), 200, { outbound: [], inbound: [] });
  await give(lateA, 200, detail("a"));
  if (asked("a", "relations")) await give(take("a", "relations"), 200, relatedTo("a-crop.png"));
  assert.equal(lib.part("relations").hidden, true, "B shows no relations");
  assert.equal(lib.part("relations").textContent, "");

  // The relations answer itself is the late one.
  lib.select("a");
  await give(take("a", "detail"), 200, detail("a"));
  const lateRelations = take("a", "relations");
  lib.select("b");
  await give(take("b", "detail"), 200, detail("b"));
  await give(lateRelations, 200, relatedTo("a-crop.png"));
  assert.equal(lib.part("relations").hidden, true);
  await give(take("b", "relations"), 200, relatedTo("b-crop.png"));
  assert.equal(lib.part("relations").hidden, false, "B's own relations are shown");
  assert.match(lib.part("relations").textContent, /b-crop\.png/);
  assert.doesNotMatch(lib.part("relations").textContent, /a-crop\.png/);
}

// 4. A, B, then A again, and the first answer for A comes last: it is older
// than the one on screen, so the lock it does not know about stays.
{
  const lib = await library();
  lib.select("a");
  const firstA = take("a", "detail");
  lib.select("b");
  lib.select("a");
  await give(take("a", "detail"), 200, lockedDetail("a", "Kari Eksempel"));
  await give(firstA, 200, detail("a"));
  assert.deepEqual(lib.lock(), lockedBy("Kari Eksempel"), "the older answer does not undo the newer");
  assert.equal(asked("a", "relations"), 1, "the shown panel reads its relations once");
}

// 5. Answers that fail. A's failure leaves B alone; B, deleted by someone
// else, offers no lock button and takes nothing from A.
{
  const lib = await library();
  lib.select("a");
  lib.select("b");
  const lateA = take("a", "detail");
  await give(take("b", "detail"), 200, detail("b"));
  const shown = lib.body.innerHTML;
  lateA.fail();
  await tick(10);
  assert.equal(lib.body.innerHTML, shown, "a failed answer for A changes nothing in B's panel");
  assert.equal(asked("a", "relations"), 0);

  lib.select("a");
  lib.select("b");
  const laterA = take("a", "detail");
  await give(take("b", "detail"), 404, null);
  await give(laterA, 200, lockedDetail("a", "Kari Eksempel"));
  assert.deepEqual(lib.lock(), UNKNOWN);
  assert.equal(lib.copy("original"), "/media/files/b-list-original.png", "without an answer the address is still B's");
}

// 6. The panel is closed meanwhile: the answer opens and asks nothing.
{
  const lib = await library();
  lib.select("a");
  const lateA = take("a", "detail");
  lib.ex.querySelector('.bp-ae-filter[data-kind="all"]').click();
  await tick(10);
  await give(lateA, 200, lockedDetail("a", "Kari Eksempel"));
  assert.equal(lib.body.hidden, true, "the panel stays closed");
  assert.equal(lib.ex.querySelector(".bp-ae-inspector-empty").hidden, false);
  assert.equal(asked("a", "relations"), 0, "nothing more is read for a closed panel");
  lib.select("b");
  assert.deepEqual(lib.lock(), UNKNOWN);
  assert.equal(lib.copy("original"), "/media/files/b-list-original.png");
}

// 7. Check out pressed on A, and the user moves on before it is done.
{
  const lib = await library();
  lib.select("a");
  await give(take("a", "detail"), 200, detail("a"));
  lib.part("checkout").click();
  const locking = take("a", "checkout");
  lib.select("b");
  await give(take("b", "detail"), 200, detail("b"));
  const shown = lib.body.innerHTML;
  await give(locking, 200, {});
  if (asked("a", "detail")) await give(take("a", "detail"), 200, lockedDetail("a", "you"));
  assert.equal(lib.body.innerHTML, shown, "A's new lock is not shown on B");
  assert.equal(lib.copy("original"), "/media/files/b-original.png");

  // Back on A before it is done: A's panel shows the lock, also when the
  // answer from before the lock comes last.
  lib.select("a");
  await give(take("a", "detail"), 200, detail("a"));
  lib.part("checkout").click();
  const lockingAgain = take("a", "checkout");
  lib.select("b");
  lib.select("a");
  const beforeLock = take("a", "detail");
  await give(lockingAgain, 200, {});
  await give(take("a", "detail"), 200, lockedDetail("a", "you"));
  assert.deepEqual(lib.lock(), lockedBy("you"));
  await give(beforeLock, 200, detail("a"));
  assert.deepEqual(lib.lock(), lockedBy("you"), "the answer from before the lock does not hide it");
}

// 8. Remove from collection draws the same file again. Copy link keeps the
// address the file's own answer gave (the signed one) until a newer answer
// lands, also when the new read fails. It never follows to another file.
{
  folders = [{ id: "col-1", title: "Covers", kind: "folder" }];
  const lib = await library();
  lib.ex.querySelector('.bp-ae-collection[data-id="col-1"]').click();
  await tick(10);
  const answered = () => {
    for (const kind of ["original", "preview", "thumb"]) {
      assert.equal(lib.copy(kind), `/media/files/a-${kind}.png`, `${kind} keeps the address A already had`);
    }
  };
  lib.select("a");
  await give(take("a", "detail"), 200, detail("a"));
  answered();

  lib.part("remove-member").click();
  await give(take("a", "member"), 200, {});
  assert.equal(asked("a", "detail"), 1, "A is drawn again and asks again");
  assert.equal(lib.part("inspector-title").textContent, "a.png");
  assert.deepEqual(lib.lock(), UNKNOWN, "the lock waits for the new answer");
  answered();
  take("a", "detail").fail();
  await tick(10);
  answered();

  // A newer answer still replaces it.
  lib.part("remove-member").click();
  await give(take("a", "member"), 200, {});
  await give(take("a", "detail"), 200, detail("a", {}, { originalUrl: "/media/files/a-newer.png" }));
  assert.equal(lib.copy("original"), "/media/files/a-newer.png");

  // The removal of A ends after B was selected: B is drawn again, with B's address.
  lib.part("remove-member").click();
  const removing = take("a", "member");
  lib.select("b");
  assert.equal(lib.copy("original"), "/media/files/b-list-original.png", "A's address does not follow to B");
  await give(removing, 200, {});
  assert.equal(lib.part("inspector-title").textContent, "b.png");
  assert.equal(lib.copy("original"), "/media/files/b-list-original.png");
  while (asked("b", "detail")) await give(take("b", "detail"), 404, null);
  assert.equal(lib.copy("original"), "/media/files/b-list-original.png");
}

// A folder's share link belongs to that folder. The answer to Generate link
// used to be drawn on whatever was open when it came: folder B showed and
// copied A's link, and a file's panel was replaced by the folder's.
async function shareLibrary() {
  folders = [
    { id: "col-a", title: "Covers", kind: "folder" },
    { id: "col-b", title: "Posters", kind: "folder" },
  ];
  const lib = await library();
  const toast = lib.ex.querySelector(".bp-ae-toast");
  return {
    ...lib,
    async open(id) {
      lib.ex.querySelector(`.bp-ae-collection[data-id="${id}"]`).click();
      await tick(10);
      assert.equal(lib.part("inspector-title").textContent, folders.find((f) => f.id === id).title);
    },
    // The link on screen, what Copy gives, and whether Revoke is offered.
    link() {
      const before = copied.length;
      lib.part("share-copy").click();
      return {
        shown: lib.part("share-row").hidden ? "" : lib.part("share-url").value,
        copied: copied.slice(before).join(),
        revoke: !lib.part("share-revoke").hidden,
      };
    },
    // What the page has said since last asked.
    said() {
      const text = toast.textContent;
      toast.textContent = "";
      return text;
    },
  };
}
const NO_LINK = { shown: "", copied: "", revoke: false };
const linkTo = (name) => ({
  shown: `http://localhost/shared/${name}`,
  copied: `http://localhost/shared/${name}`,
  revoke: true,
});
const shared = (name) => ({ shareUrl: `/shared/${name}` });

// 9. The link for A is ready after B was opened. B stays as it was, each
// folder has its own link, and A's is there when the user comes back.
{
  const lib = await shareLibrary();
  await lib.open("col-a");
  lib.part("share-create").click();
  await lib.open("col-b");
  const shown = lib.body.innerHTML;
  await give(take("col-a", "share"), 200, shared("a-1"));
  assert.deepEqual(lib.link(), NO_LINK, "folder B neither shows nor copies A's link");
  assert.equal(lib.body.innerHTML, shown, "A's link changes nothing in B's panel");
  assert.equal(lib.said(), "", "nothing is said about A while B is shown");

  lib.part("share-create").click();
  await give(take("col-b", "share"), 200, shared("b-1"));
  assert.equal(lib.said(), "Share link created");
  assert.deepEqual(lib.link(), linkTo("b-1"));
  await lib.open("col-a");
  assert.deepEqual(lib.link(), linkTo("a-1"), "A still has the link that was made");
  await lib.open("col-b");
  assert.deepEqual(lib.link(), linkTo("b-1"));
}

// 10. A file in A is opened meanwhile, or the panel is closed: neither is
// replaced by the folder's panel.
{
  const lib = await shareLibrary();
  await lib.open("col-a");
  lib.part("share-create").click();
  lib.select("b");
  const shown = lib.body.innerHTML;
  await give(take("col-a", "share"), 200, shared("a-1"));
  assert.equal(lib.body.innerHTML, shown, "the file's panel stays");
  await lib.open("col-a");
  assert.deepEqual(lib.link(), linkTo("a-1"));

  lib.part("share-create").click();
  lib.ex.querySelector('.bp-ae-filter[data-kind="all"]').click();
  await tick(10);
  await give(take("col-a", "share"), 200, shared("a-2"));
  assert.equal(lib.body.hidden, true, "the panel stays closed");
  await lib.open("col-a");
  assert.deepEqual(lib.link(), linkTo("a-2"));
}

// 11. Answers that fail. A's failure is not told on B, and takes no link away.
{
  const lib = await shareLibrary();
  await lib.open("col-a");
  lib.part("share-create").click();
  await lib.open("col-b");
  const shown = lib.body.innerHTML;
  await give(take("col-a", "share"), 500, null);
  assert.equal(lib.body.innerHTML, shown);
  assert.equal(lib.said(), "", "B does not say that its link failed");
  await lib.open("col-a");
  assert.deepEqual(lib.link(), NO_LINK);

  lib.part("share-create").click();
  await give(take("col-a", "share"), 200, shared("a-1"));
  lib.said();
  lib.part("share-create").click();
  take("col-a", "share").fail();
  await tick(10);
  assert.equal(lib.said(), "Share link failed", "a failure is told while A is shown");
  assert.deepEqual(lib.link(), linkTo("a-1"), "and the link A had stays");
}

// 12. Back on A before the answer comes: it is drawn there. Of two links asked
// for, the newest stays, also when its answer comes first.
{
  const lib = await shareLibrary();
  await lib.open("col-a");
  lib.part("share-create").click();
  await lib.open("col-b");
  await lib.open("col-a");
  assert.deepEqual(lib.link(), NO_LINK);
  lib.part("share-create").click();
  const first = take("col-a", "share");
  await give(take("col-a", "share"), 200, shared("a-2"));
  assert.deepEqual(lib.link(), linkTo("a-2"));
  await give(first, 200, shared("a-1"));
  assert.deepEqual(lib.link(), linkTo("a-2"), "the older answer does not bring back the replaced link");
}

// 13. Revoke on A ends after B was opened: only A loses its link.
{
  const lib = await shareLibrary();
  for (const x of ["b", "a"]) {
    await lib.open(`col-${x}`);
    lib.part("share-create").click();
    await give(take(`col-${x}`, "share"), 200, shared(`${x}-1`));
  }
  lib.part("share-revoke").click();
  await lib.open("col-b");
  lib.said();
  await give(take("col-a", "revoke"), 200, {});
  assert.equal(lib.said(), "", "nothing is said about A while B is shown");
  assert.deepEqual(lib.link(), linkTo("b-1"), "B keeps its link");
  await lib.open("col-a");
  assert.deepEqual(lib.link(), NO_LINK, "A's link is gone");
}

// 14. Revoke on A fails after folder B, or a file, was opened. A's link is
// still public, so the user is told; what is open stays as it was.
{
  const lib = await shareLibrary();
  await lib.open("col-a");
  lib.part("share-create").click();
  await give(take("col-a", "share"), 200, shared("a-1"));
  for (const leave of [() => lib.open("col-b"), () => lib.select("b")]) {
    lib.part("share-revoke").click();
    await leave();
    const shown = lib.body.innerHTML;
    lib.said();
    await give(take("col-a", "revoke"), 500, null);
    assert.equal(lib.said(), "Revoke failed", "the user is told that the link was not closed");
    assert.equal(lib.body.innerHTML, shown, "A's failure changes nothing in the open panel");
    await lib.open("col-a");
    assert.deepEqual(lib.link(), linkTo("a-1"), "A still has its link");
  }
}

// 15. Rotate on A fails after folder B, or a file, was opened. The old link
// still works, so the user is told; what is open stays as it was.
{
  const lib = await shareLibrary();
  await lib.open("col-a");
  lib.part("share-create").click();
  await give(take("col-a", "share"), 200, shared("a-1"));
  for (const leave of [() => lib.open("col-b"), () => lib.select("b")]) {
    assert.equal(lib.part("share-create").textContent, "Rotate link");
    lib.part("share-create").click();
    await leave();
    const shown = lib.body.innerHTML;
    lib.said();
    await give(take("col-a", "share"), 500, null);
    assert.equal(lib.said(), "Share link failed", "the user is told that the link was not replaced");
    assert.equal(lib.body.innerHTML, shown, "A's failure changes nothing in the open panel");
    await lib.open("col-a");
    assert.deepEqual(lib.link(), linkTo("a-1"), "A still has the old link");
  }
}

// The list under the search box. Each answer is held back and given by hand.
// One that came after the user had gone on to a file used to open the list
// again over the files, and an older one could replace a newer one.
const theRest = window.fetch;
window.fetch = (url, opts) => {
  const m = String(url).match(/\/search\/suggestions\?(.*)$/);
  if (!m) return theRest(url, opts);
  return new Promise((resolve) =>
    waiting.push({
      file: new URLSearchParams(m[1]).get("q") || "",
      what: "suggestions",
      answer: (status, result) => resolve(reply(status, result)),
    }),
  );
};
const found = (...words) => ({ recent: words.map((query) => ({ query, filters: {} })), popular: [], nohits: [] });

async function searchLibrary() {
  const lib = await library();
  const field = lib.ex.querySelector(".bp-ae-search");
  const list = lib.ex.querySelector(".bp-ae-suggest");
  return {
    ...lib,
    field,
    list,
    // The request for these words, once the field has sent it.
    async request(words) {
      for (let i = 0; i < 100 && !asked(words, "suggestions"); i++) await tick(10);
      return take(words, "suggestions");
    },
    write(words) {
      field.focus();
      field.value = words;
      field.dispatchEvent(new window.Event("input", { bubbles: true }));
    },
    // The words offered, or "closed".
    offered() {
      assert.equal(field.getAttribute("aria-expanded"), String(!list.hidden), "the field says whether the list is open");
      if (list.hidden) return "closed";
      return Array.from(list.querySelectorAll(".bp-ae-suggest-label")).map((n) => n.textContent).join();
    },
  };
}

// 16. The field is left for a file before the answer comes, right away or
// after the list has had time to close: the list stays closed.
for (const pause of [0, 250]) {
  const lib = await searchLibrary();
  lib.write("cat");
  const late = await lib.request("cat");
  lib.field.blur();
  lib.select("a");
  await tick(pause);
  await give(late, 200, found("cat"));
  assert.equal(lib.offered(), "closed", `a late answer does not open the list over the files (${pause} ms after)`);
  assert.equal(lib.part("inspector-title").textContent, "a.png", "the file stays open");
}

// 17. The answer to "ca" comes after the one to "cat": "cat" keeps its list.
{
  const lib = await searchLibrary();
  lib.write("ca");
  const older = await lib.request("ca");
  lib.write("cat");
  await give(await lib.request("cat"), 200, found("cat"));
  assert.equal(lib.offered(), "cat");
  await give(older, 200, found("car", "cat"));
  assert.equal(lib.offered(), "cat", "the older answer does not replace the newer");
}

// 18. The answer to "ca" comes when "cat" is written but not yet asked for.
{
  const lib = await searchLibrary();
  lib.write("ca");
  const older = await lib.request("ca");
  lib.write("cat");
  await give(older, 200, found("car"));
  assert.equal(lib.offered(), "closed", "only the last words written get a list");
  await give(await lib.request("cat"), 200, found("cat"));
  assert.equal(lib.offered(), "cat");
}

// 19. Ordinary use: the list opens on focus and while writing, also with a
// space at the end, closes when the field is left, opens again on the way
// back, and a pick fills the field.
{
  const lib = await searchLibrary();
  lib.field.focus();
  await give(await lib.request(""), 200, found("dog"));
  assert.equal(lib.offered(), "dog", "the empty field offers recent searches");
  lib.write("cat ");
  await give(await lib.request("cat"), 200, found("cat", "cat food"));
  assert.equal(lib.offered(), "cat,cat food");
  lib.field.blur();
  await tick(250);
  assert.equal(lib.offered(), "closed");
  lib.field.focus();
  await give(await lib.request("cat"), 200, found("cat", "cat food"));
  assert.equal(lib.offered(), "cat,cat food", "back in the field the list opens again");
  lib.list.querySelectorAll(".bp-ae-suggest-item")[1].click();
  assert.equal(lib.field.value, "cat food");
  assert.equal(lib.offered(), "closed");
}

console.log(
  "ok asset explorer keyboard: Upload is a button, toggles carry aria-pressed, + is named, the inspector keeps to the shown file or folder, late suggestions stay away",
);
window.close();
