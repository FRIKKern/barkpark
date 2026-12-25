// __desk_rejoin_words_document.test.mjs: what bp-rejoin-words.js remembers of
// one document does not count in the next one.
//
// The morphdom, LiveView's rule and the page's onBeforeElUpdated are the real
// ones, as in __desk_rejoin_words.test.mjs. Every patch ends with the
// `bp:patch-end` event root.html.heex sends (onPatchEnd). Another document
// opens in two patches, as on the page: one without the form, then one with
// the new document's form (doc_swap.ex; the desk loads it in a second step).
//
// RØD: red without the per-document clearing. VERN: what must keep working.
// DOWN: the rejoin ends also when it draws no form, or another document's.
// AWAY: from a document to a page with no form, and back.
//
// Run: node ../paper-editor-host-tests/__desk_rejoin_words_document.test.mjs
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { JSDOM } from "./jsdom.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const API = path.join(__dirname, "../..");
const ASSETS = path.join(API, "priv/static/assets");
const read = (...p) => fs.readFileSync(path.join(...p), "utf8");
const ROOT = read(API, "lib/barkpark_web/layouts/root.html.heex");
const at = ROOT.indexOf("onBeforeElUpdated: (fromEl, toEl) => {");
assert.ok(at > 0, "root.html.heex has onBeforeElUpdated");
assert.ok(ROOT.includes('new CustomEvent("bp:patch-end"'), "root.html.heex sends bp:patch-end");
const CALLBACK = ROOT.slice(at + "onBeforeElUpdated: ".length, ROOT.indexOf("\n        },", at) + "\n        }".length);

let failures = 0;
async function check(name, fn) {
  try {
    await fn();
    console.log(`PASS  ${name}`);
  } catch (e) {
    failures++;
    console.log(`FAIL  ${name}\n      ${String(e.message).replace(/\n/g, "\n      ")}`);
  }
}

const QTY = (i) => `doc[people][${i}].qty`;
// The form is one element for every document (post_identity.ex). rows: [key or null, number].
const form = ({ doc = "A", title = `${doc}0`, amount = 1, rows = [] } = {}) =>
  `<div id="holder"><form id="editor-form" phx-value-_bp_doc="${doc}">` +
  `<input type="text" id="f-title" name="doc[title]" value="${title}">` +
  `<input type="number" id="f-amount" name="doc[amount]" value="${amount}">` +
  `<ol id="people">` +
  rows
    .map(([key, qty], i) => `<li${key ? ` data-row-key="${key}"` : ""}><input type="number" id="f-people-${key ?? i}-qty" name="${QTY(i)}" value="${qty}"></li>`)
    .join("") +
  `</ol></form></div>`;
// A list, a document with no form, or the step between two documents.
const NO_FORM = `<div id="holder"></div>`;
// Another view on the page (the server vitals): it rejoins with its own patch.
const other = (n) => `<div id="other"><i>${n}</i></div>`;

function page(first) {
  const dom = new JSDOM(`<!doctype html><html><body>${first}${other(1)}</body></html>`, { runScripts: "outside-only", url: "http://localhost/", pretendToBeVisual: true });
  const { window } = dom;
  const { document } = window;
  window.eval(read(ASSETS, "phoenix.js"));
  const source = read(ASSETS, "phoenix_live_view.js");
  const open = source.replace(",ot=dn;", ",ot=dn;window.__m=ot;");
  assert.notEqual(open, source, "the test reaches the morphdom LiveView ships");
  window.eval(open);
  window.BarkparkPreviewDay = { day() {} };
  window.eval(read(ASSETS, "bp-rejoin-words.js"));
  const before = window.eval(`(${CALLBACK})`);
  const el = (name) => document.querySelector(`[name="${name}"]`);
  const posts = [];
  document.addEventListener("input", (e) => posts.push([e.target.name, e.target.value]));
  const api = {
    el,
    posts,
    value: (name) => el(name)?.value,
    patch(next, root = "holder") {
      const focused = document.activeElement;
      const to = document.createElement("div");
      to.innerHTML = next;
      window.__m(document.getElementById(root), to.firstChild, {
        getNodeKey: (node) => node.id,
        onBeforeElUpdated: (fromEl, toEl) => {
          before(fromEl, toEl);
          if (fromEl !== focused || fromEl.tagName !== "INPUT") return true;
          for (const { name, value } of [...toEl.attributes]) if (name !== "value") fromEl.setAttribute(name, value);
          return false;
        },
      });
      window.dispatchEvent(new window.CustomEvent("bp:patch-end", { detail: { liveSocket: {} } }));
    },
    // Another document opens: the form goes, then the new one is drawn.
    open(next) {
      api.patch(NO_FORM);
      assert.equal(document.getElementById("editor-form"), null, "no form between two documents");
      api.patch(next);
    },
    // Types and leaves the field, as a press on another document does.
    type(name, text) {
      el(name).focus();
      el(name).value = text;
      el(name).dispatchEvent(new window.Event("input", { bubbles: true }));
      el(name).blur();
    },
    drop: () => window.dispatchEvent(new window.CustomEvent("phx:page-loading-start", { detail: { kind: "error" } })),
    settle: () => new Promise((resolve) => window.setTimeout(resolve, 5)),
  };
  return api;
}

await check("RØD 1: the title is typed in A, B opens, the socket drops, somebody else changes the title in B", async () => {
  const p = page(form({ doc: "A" }));
  p.type("doc[title]", "A0 x");
  p.open(form({ doc: "B" }));
  p.posts.length = 0;
  p.drop();
  p.patch(form({ doc: "B", title: "B0 other" }));
  await p.settle();
  assert.equal(p.value("doc[title]"), "B0 other", "the other editor's title shows");
  assert.deepEqual(p.posts, [], "nothing is posted: nobody typed in B");
});

await check("RØD 2: the same with a number", async () => {
  const p = page(form({ doc: "A" }));
  p.type("doc[amount]", "7");
  p.open(form({ doc: "B", amount: 100 }));
  p.posts.length = 0;
  p.drop();
  p.patch(form({ doc: "B", amount: 200 }));
  await p.settle();
  assert.equal(p.value("doc[amount]"), "200");
  assert.deepEqual(p.posts, []);
});

await check("RØD 3: a row without a key is inserted first in B", async () => {
  const p = page(form({ doc: "A", rows: [[null, 1000], [null, 2000]] }));
  p.type(QTY(0), "1010");
  p.open(form({ doc: "B", rows: [[null, 5000], [null, 6000]] }));
  p.posts.length = 0;
  p.drop();
  p.patch(form({ doc: "B", rows: [[null, 15000], [null, 5000], [null, 6000]] }));
  await p.settle();
  assert.deepEqual([0, 1, 2].map((i) => p.value(QTY(i))), ["15000", "5000", "6000"]);
  assert.deepEqual(p.posts, []);
});

await check("RØD 4: to B and back to A", async () => {
  const p = page(form({ doc: "A" }));
  p.type("doc[amount]", "7");
  p.open(form({ doc: "B", amount: 100 }));
  p.open(form({ doc: "A", amount: 7 }));
  p.posts.length = 0;
  p.drop();
  p.patch(form({ doc: "A", amount: 9 }));
  await p.settle();
  assert.equal(p.value("doc[amount]"), "9", "the number typed was posted before B was drawn, and somebody else has changed it since");
  assert.deepEqual(p.posts, []);
});

await check("VERN 1: typed just before the drop in the same document: kept and posted", async () => {
  const p = page(form({ doc: "A" }));
  p.type("doc[title]", "A0 x");
  p.posts.length = 0;
  p.drop();
  p.patch(form({ doc: "A" }));
  await p.settle();
  assert.equal(p.value("doc[title]"), "A0 x");
  assert.deepEqual(p.posts, [["doc[title]", "A0 x"]]);
});

await check("VERN 2: the same document is patched between the word and the drop: kept and posted", async () => {
  const p = page(form({ doc: "A" }));
  p.type("doc[title]", "A0 x");
  p.patch(form({ doc: "A", title: "A0 x", amount: 2 }));
  p.posts.length = 0;
  p.drop();
  p.patch(form({ doc: "A", amount: 2 }));
  await p.settle();
  assert.equal(p.value("doc[title]"), "A0 x");
  assert.deepEqual(p.posts, [["doc[title]", "A0 x"]]);
});

await check("VERN 3: the socket drops before B is drawn, and A comes back: the word in A is kept and posted", async () => {
  const p = page(form({ doc: "A" }));
  p.type("doc[title]", "A0 x");
  // B was pressed here, but the socket dropped before the answer came.
  p.posts.length = 0;
  p.drop();
  p.patch(form({ doc: "A" }));
  await p.settle();
  assert.equal(p.value("doc[title]"), "A0 x");
  assert.deepEqual(p.posts, [["doc[title]", "A0 x"]]);
});

await check("RØD 5: a number typed in A, then the title in B: only the title is kept and posted", async () => {
  const p = page(form({ doc: "A" }));
  p.type("doc[amount]", "7");
  p.open(form({ doc: "B", amount: 100 }));
  p.type("doc[title]", "B0 y");
  p.posts.length = 0;
  p.drop();
  p.patch(form({ doc: "B", amount: 200 }));
  await p.settle();
  assert.equal(p.value("doc[title]"), "B0 y");
  assert.equal(p.value("doc[amount]"), "200");
  assert.deepEqual(p.posts, [["doc[title]", "B0 y"]]);
});

await check("VERN 4: only the title is typed, in B: kept and posted, and only that", async () => {
  const p = page(form({ doc: "A" }));
  p.open(form({ doc: "B", amount: 100 }));
  p.type("doc[title]", "B0 y");
  p.posts.length = 0;
  p.drop();
  p.patch(form({ doc: "B", amount: 200 }));
  await p.settle();
  assert.equal(p.value("doc[title]"), "B0 y");
  assert.equal(p.value("doc[amount]"), "200");
  assert.deepEqual(p.posts, [["doc[title]", "B0 y"]]);
});

await check("DOWN 1: the socket drops in the list, B opens, the socket drops again: the word in B is kept and posted", async () => {
  const p = page(NO_FORM);
  p.drop();
  p.patch(NO_FORM);
  await p.settle();
  p.patch(form({ doc: "B" }));
  p.type("doc[title]", "B0 x");
  p.posts.length = 0;
  p.drop();
  p.patch(form({ doc: "B" }));
  await p.settle();
  assert.equal(p.value("doc[title]"), "B0 x");
  assert.deepEqual(p.posts, [["doc[title]", "B0 x"]]);
});

await check("DOWN 2: the socket drops between the two patches from A to B, then again in B: the word in B is kept and posted", async () => {
  const p = page(form({ doc: "A" }));
  p.patch(NO_FORM);
  p.drop();
  p.patch(form({ doc: "B" }));
  await p.settle();
  p.type("doc[title]", "B0 x");
  p.posts.length = 0;
  p.drop();
  p.patch(form({ doc: "B" }));
  await p.settle();
  assert.equal(p.value("doc[title]"), "B0 x");
  assert.deepEqual(p.posts, [["doc[title]", "B0 x"]]);
});

await check("DOWN 3: another view rejoins first: the word in A is kept and posted", async () => {
  const p = page(form({ doc: "A" }));
  p.drop();
  p.type("doc[title]", "A0 x");
  p.posts.length = 0;
  p.patch(other(2), "other");
  await p.settle();
  p.patch(form({ doc: "A" }));
  await p.settle();
  assert.equal(p.value("doc[title]"), "A0 x");
  assert.deepEqual(p.posts, [["doc[title]", "A0 x"]]);
});

await check("DOWN 4: the socket drops in the list, B opens, nobody types: the stored title shows and nothing is posted", async () => {
  const p = page(NO_FORM);
  p.drop();
  p.patch(NO_FORM);
  p.patch(form({ doc: "B" }));
  p.patch(form({ doc: "B", title: "B0 other" }));
  await p.settle();
  assert.equal(p.value("doc[title]"), "B0 other");
  assert.deepEqual(p.posts, []);
});

await check("AWAY 1: from A to a page with no form and back to A: the stored number shows and nothing is posted", async () => {
  const p = page(form({ doc: "A" }));
  p.type("doc[amount]", "7");
  p.open(form({ doc: "A", amount: 7 }));
  p.posts.length = 0;
  p.drop();
  p.patch(form({ doc: "A", amount: 9 }));
  await p.settle();
  assert.equal(p.value("doc[amount]"), "9");
  assert.deepEqual(p.posts, []);
});

console.log(failures ? `${failures} FAIL` : "all PASS");
process.exit(failures ? 1 : 0);
