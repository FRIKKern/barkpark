// __desk_rejoin_words.test.mjs — task-293499f7e5ae7607: words typed while the
// socket was down stay after the rejoin, in a field the focus has left too.
//
// In a real browser on main (rev-29476, task-cb331e8b3a5f29e5 V2/V4): A's
// socket dropped, A typed into a row's string (or the title), clicked another
// field, and the rejoin drew the stored value over the typed words. Nothing
// was posted and no banner showed, with or without another editor's save.
// LiveView keeps only the focused input's value through a patch.
//
// This test patches an editor form with the morphdom LiveView ships, under
// LiveView's rule for the input that has the focus (the page's
// `onBeforeElUpdated` runs, then the focused input keeps its value). The
// page's callback is the one in root.html.heex; the field code is the REAL
// priv/static/assets/bp-rejoin-words.js. The drop is LiveView's own signal
// for it: `phx:page-loading-start` with `kind: "error"` (`displayError`).
//
// Run: node ../paper-editor-host-tests/__desk_rejoin_words.test.mjs
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { JSDOM } from "./jsdom.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const API = path.join(__dirname, "../..");
const ASSETS = path.join(API, "priv/static/assets");
const read = (...p) => fs.readFileSync(path.join(...p), "utf8");
const LIVE_VIEW_SRC = read(ASSETS, "phoenix_live_view.js");
const PHOENIX_SRC = read(ASSETS, "phoenix.js");
const ROOT = read(API, "lib/barkpark_web/layouts/root.html.heex");
const FIELD = path.join(ASSETS, "bp-rejoin-words.js");

const cbStart = ROOT.indexOf("onBeforeElUpdated: (fromEl, toEl) => {");
assert.ok(cbStart > 0, "root.html.heex passes an onBeforeElUpdated to the LiveSocket");
const cbEnd = ROOT.indexOf("\n        },", cbStart);
const CALLBACK = ROOT.slice(cbStart + "onBeforeElUpdated: ".length, cbEnd + "\n        }".length);

let failures = 0;
async function check(name, fn) {
  try {
    await fn();
    console.log(`PASS  ${name}`);
  } catch (e) {
    failures++;
    console.log(`FAIL  ${name}`);
    console.log(`      ${e.message}`);
  }
}

const RICH = "doc[main].text";

// The editor form as the server draws it: a title, one row string, a text
// area, a rich text's hidden input and a reference's.
const form = ({ doc = "d1", title = "T0", note = "n1", rt = "g0", kind = "a" } = {}) =>
  `<div id="pane-form-holder"><form id="editor-form" phx-value-_bp_doc="${doc}">` +
  `<input type="text" id="f-title" name="doc[title]" value="${title}">` +
  `<div id="row-r1"><input type="text" id="f-doc-rows-0-row-note" name="doc[rows][0].note" value="${note}"></div>` +
  `<textarea id="f-body" name="doc[body]">b0</textarea>` +
  `<select id="f-kind" name="doc[kind]">${["a", "b", "c"].map((v) => `<option value="${v}"${v === kind ? " selected" : ""}>${v}</option>`).join("")}</select>` +
  `<div id="rt-${rt}" phx-update="ignore"><input type="hidden" name="${RICH}" value="r0"><bp-rich-text-editor></bp-rich-text-editor></div>` +
  `<div id="ref" phx-update="ignore"><input type="hidden" name="doc[ref]" value="p1"></div>` +
  `</form></div>`;

// Another LiveView on the page (the server vitals): it rejoins with its own patch.
const vitals = (n) => `<div id="vitals"><span id="vitals-n">${n}</span></div>`;

function page(first = form()) {
  const dom = new JSDOM(`<!doctype html><html><body>${first}${vitals(1)}</body></html>`, {
    runScripts: "outside-only",
    url: "http://localhost/",
    pretendToBeVisual: true,
  });
  const { window } = dom;
  const { document } = window;
  window.eval(PHOENIX_SRC);
  const instrumented = LIVE_VIEW_SRC.replace(",ot=dn;", ",ot=dn;window.__bpShippedMorphdom=ot;");
  assert.notEqual(instrumented, LIVE_VIEW_SRC, "the shipped LiveView bundle exposes its vendored morphdom in this test");
  window.eval(instrumented);
  const morphdom = window.__bpShippedMorphdom;
  window.BarkparkPreviewDay = { day() {} };
  if (fs.existsSync(FIELD)) window.eval(fs.readFileSync(FIELD, "utf8"));
  const onBeforeElUpdated = window.eval(`(${CALLBACK})`);

  const el = (name) => document.querySelector(`[name="${name}"]`);
  const posts = [];
  document.addEventListener("input", (e) => posts.push(e.target.name));
  // LiveView posts a waiting input at once on this event, which does not bubble.
  const flushed = [];
  document.addEventListener("blur", (e) => e.isTrusted || flushed.push(e.target.name), true);

  const patch = (next, root = "pane-form-holder") => {
    const focused = document.activeElement;
    const to = document.createElement("div");
    to.innerHTML = next;
    morphdom(document.getElementById(root), to.firstChild, {
      getNodeKey: (node) => node.id,
      onBeforeElUpdated: (fromEl, toEl) => {
        onBeforeElUpdated(fromEl, toEl);
        if (fromEl.getAttribute("phx-update") === "ignore") return false;
        const formInput = /^(INPUT|TEXTAREA|SELECT)$/.test(fromEl.tagName);
        if (focused && fromEl.isSameNode(focused) && formInput && fromEl.type !== "hidden") {
          for (const { name, value } of [...toEl.attributes]) if (name !== "value") fromEl.setAttribute(name, value);
          return false;
        }
        return true;
      },
    });
  };
  // A keystroke: the value changes and the field fires `input`.
  const type = (name, text) => {
    el(name).focus();
    el(name).value = text;
    el(name).dispatchEvent(new window.Event("input", { bubbles: true }));
  };
  // A rich text editor writes its words to its hidden input.
  const write = (name, text) => {
    el(name).value = text;
    el(name).dispatchEvent(new window.Event("input", { bubbles: true }));
  };
  const drop = () =>
    window.dispatchEvent(new window.CustomEvent("phx:page-loading-start", { detail: { kind: "error", to: "http://localhost/" } }));
  const settle = () => new Promise((r) => window.setTimeout(r, 5));
  return { window, document, el, patch, type, write, drop, settle, posts, flushed };
}

const ROW = "doc[rows][0].note";

await check("a row string typed while down, then left: the rejoin keeps the words and posts them", async () => {
  const p = page();
  p.drop();
  p.type(ROW, "n1 Y");
  p.el("doc[title]").focus();
  p.posts.length = 0;
  p.patch(form());
  assert.equal(p.el(ROW).value, "n1 Y", "the rejoin drew the stored value over A's words");
  await p.settle();
  assert.deepEqual(p.posts, [ROW], "the kept words are posted once, as a keystroke");
});

await check("the same with another editor's value in the rejoin: A's words are kept (the server holds or merges)", async () => {
  const p = page();
  p.drop();
  p.type(ROW, "n1 Y");
  p.el("doc[title]").focus();
  p.posts.length = 0;
  p.patch(form({ note: "BB" }));
  assert.equal(p.el(ROW).value, "n1 Y");
  await p.settle();
  assert.deepEqual(p.posts, [ROW]);
});

await check("the title typed while down, then left: kept and posted", async () => {
  const p = page();
  p.drop();
  p.type("doc[title]", "T0 Y");
  p.el(ROW).focus();
  p.posts.length = 0;
  p.patch(form({ title: "TB" }));
  assert.equal(p.el("doc[title]").value, "T0 Y");
  await p.settle();
  assert.deepEqual(p.posts, ["doc[title]"]);
});

await check("another view's rejoin patch comes first: the editor's patch still keeps the words", async () => {
  const p = page();
  p.drop();
  p.type(ROW, "n1 Y");
  p.el("doc[title]").focus();
  p.posts.length = 0;
  p.patch(vitals(2), "vitals");
  await p.settle();
  p.patch(form({ note: "BB" }));
  assert.equal(p.el(ROW).value, "n1 Y", "the vitals patch ended the rejoin before the editor's");
  await p.settle();
  assert.deepEqual(p.posts, [ROW]);
});

await check("a text area typed while down, then left: kept", async () => {
  const p = page();
  p.drop();
  p.type("doc[body]", "b0 Y");
  p.el(ROW).focus();
  p.patch(form());
  assert.equal(p.el("doc[body]").value, "b0 Y");
});

await check("the field still focused at the rejoin: kept, as LiveView keeps it, and posted", async () => {
  const p = page();
  p.drop();
  p.type(ROW, "n1 Y");
  p.posts.length = 0;
  p.patch(form());
  assert.equal(p.el(ROW).value, "n1 Y");
  await p.settle();
  assert.deepEqual(p.posts, [ROW]);
});

await check("typed just before the drop (a debounced post that never left): kept", async () => {
  const p = page();
  p.type(ROW, "n1 Y");
  p.drop();
  p.el("doc[title]").focus();
  p.patch(form());
  assert.equal(p.el(ROW).value, "n1 Y");
});

await check("typed long before the drop: the server's value, as before", async () => {
  const p = page();
  const real = p.window.Date.now;
  p.window.Date.now = () => real() - 60_000;
  p.type(ROW, "n1 old");
  p.window.Date.now = real;
  p.drop();
  p.el("doc[title]").focus();
  p.patch(form({ note: "BB" }));
  assert.equal(p.el(ROW).value, "BB");
});

await check("a field not typed in while down takes the other editor's value; nothing is posted", async () => {
  const p = page();
  p.drop();
  p.type("doc[title]", "T0 Y");
  p.el(ROW).focus();
  p.el("doc[title]").focus();
  p.posts.length = 0;
  p.patch(form({ note: "BB" }));
  assert.equal(p.el(ROW).value, "BB");
  await p.settle();
  assert.deepEqual(p.posts, ["doc[title]"]);
});

await check("no drop: a patch draws the server's value into an unfocused field, as LiveView does", async () => {
  const p = page();
  p.type(ROW, "n1 Y");
  p.el("doc[title]").focus();
  const real = p.window.Date.now;
  p.window.Date.now = () => real() + 60_000;
  p.patch(form({ note: "BB" }));
  p.window.Date.now = real;
  assert.equal(p.el(ROW).value, "BB");
});

await check("the rejoin draws another document: its value, nothing kept", async () => {
  const p = page();
  p.drop();
  p.type(ROW, "n1 Y");
  p.el("doc[title]").focus();
  p.posts.length = 0;
  p.patch(form({ doc: "d2", note: "other" }));
  assert.equal(p.el(ROW).value, "other");
  await p.settle();
  assert.deepEqual(p.posts, []);
});

await check("only the rejoin's patch: a later patch draws the server's value again", async () => {
  const p = page();
  p.drop();
  p.type(ROW, "n1 Y");
  p.el("doc[title]").focus();
  p.patch(form());
  await p.settle();
  p.el(ROW).value = "n1 Y";
  p.patch(form({ note: "held" }));
  assert.equal(p.el(ROW).value, "held");
});

await check("a read-only field takes the server's value", async () => {
  const p = page();
  p.drop();
  p.type(ROW, "n1 Y");
  p.el("doc[title]").focus();
  p.patch(form().replace('value="n1">', 'value="n1" readonly>'));
  assert.equal(p.el(ROW).value, "n1");
});

await check("the kept words are posted at once, before a second patch can draw the stored value", async () => {
  const p = page();
  p.drop();
  p.type("doc[title]", "T0 Y");
  p.el(ROW).focus();
  p.posts.length = 0;
  p.flushed.length = 0;
  p.patch(form());
  await null;
  assert.deepEqual(p.posts, ["doc[title]"], "posted before the next message is read");
  assert.deepEqual(p.flushed, ["doc[title]"], "and without its delay");
});

await check("a post the server never answered, long before the drop was noticed: kept and posted", async () => {
  const p = page();
  const real = p.window.Date.now;
  p.window.Date.now = () => real() - 60_000;
  p.type("doc[title]", "T0 Y");
  p.write(RICH, "r0 Y");
  p.window.Date.now = real;
  p.el("doc[title]").setAttribute("data-phx-ref-lock", "3");
  p.el(RICH).setAttribute("data-phx-ref-lock", "4");
  p.el(ROW).focus();
  p.drop();
  p.posts.length = 0;
  p.patch(form());
  assert.equal(p.el("doc[title]").value, "T0 Y");
  await p.settle();
  assert.deepEqual(p.posts, ["doc[title]", RICH]);
});

await check("a rich text typed while down: posted once after the rejoin, at once", async () => {
  const p = page();
  p.drop();
  p.write(RICH, "r0 Y");
  p.write(RICH, "r0 YY");
  p.posts.length = 0;
  p.flushed.length = 0;
  p.patch(form());
  await p.settle();
  assert.equal(p.el(RICH).value, "r0 YY");
  assert.deepEqual(p.posts, [RICH]);
  assert.deepEqual(p.flushed, [RICH]);
});

await check("a rich text typed just before the drop: posted; one typed long before and answered: not", async () => {
  const p = page();
  p.write(RICH, "r0 Y");
  p.drop();
  p.posts.length = 0;
  p.patch(form());
  await p.settle();
  assert.deepEqual(p.posts, [RICH]);

  const old = page();
  const real = old.window.Date.now;
  old.window.Date.now = () => real() - 60_000;
  old.write(RICH, "r0 old");
  old.window.Date.now = real;
  old.drop();
  old.posts.length = 0;
  old.patch(form());
  await old.settle();
  assert.deepEqual(old.posts, []);
});

await check("the rejoin draws another document: its rich text is not posted", async () => {
  const p = page();
  p.drop();
  p.write(RICH, "r0 Y");
  p.posts.length = 0;
  p.patch(form({ doc: "d2" }));
  await p.settle();
  assert.deepEqual(p.posts, []);
});

await check("the rejoin draws the rich text anew: the input that went is not posted", async () => {
  const p = page();
  p.drop();
  p.write(RICH, "r0 Y");
  p.posts.length = 0;
  p.patch(form({ rt: "g1" }));
  await p.settle();
  assert.equal(p.el(RICH).value, "r0");
  assert.deepEqual(p.posts, []);
});

await check("a choice made while down: kept and posted", async () => {
  const p = page();
  p.drop();
  p.type("doc[kind]", "b");
  p.el(ROW).focus();
  p.posts.length = 0;
  p.patch(form());
  assert.equal(p.el("doc[kind]").value, "b");
  await p.settle();
  assert.deepEqual(p.posts, ["doc[kind]"]);
});

await check("a choice made while down, another editor chose too: theirs, nothing posted", async () => {
  const p = page();
  p.drop();
  p.type("doc[kind]", "b");
  p.el(ROW).focus();
  p.posts.length = 0;
  p.patch(form({ kind: "c" }));
  assert.equal(p.el("doc[kind]").value, "c");
  await p.settle();
  assert.deepEqual(p.posts, []);
});

await check("a hidden input that is no rich text's (a reference) is not posted again", async () => {
  const p = page();
  p.drop();
  p.write("doc[ref]", "p2");
  p.posts.length = 0;
  p.patch(form());
  await p.settle();
  assert.deepEqual(p.posts, []);
});

if (failures) {
  console.log(`\n${failures} failing`);
  process.exit(1);
}
console.log("ok desk rejoin words: what was typed while the socket was down stays, focused or not");
