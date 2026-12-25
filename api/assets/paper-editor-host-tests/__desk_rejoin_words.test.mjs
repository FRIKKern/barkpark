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
// for it: `phx:page-loading-start` with `kind: "error"` (`displayError`), and
// the line is back with its `phx:page-loading-stop` of the main view, after the
// patch.
//
// What is sent then (task-39a0fec32d005c71): each field the server can tell
// somebody else saved meanwhile, alone in its post and without its delay.
//
// Run: node ../paper-editor-host-tests/__desk_rejoin_words.test.mjs
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { JSDOM } from "./jsdom.mjs";

// The fields the server cannot tell about, through LiveView itself.
import "./__desk_rejoin_fields.test.mjs";
import "./__desk_rejoin_words_choice.test.mjs";
import "./__desk_rejoin_words_instant.test.mjs";
import "./__desk_rejoin_words_picks.test.mjs";
import "./__desk_rejoin_words_plain.test.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const API = path.join(__dirname, "../..");
const ASSETS = path.join(API, "priv/static/assets");
const read = (...p) => fs.readFileSync(path.join(...p), "utf8");
const LIVE_VIEW_SRC = read(ASSETS, "phoenix_live_view.js");
const PHOENIX_SRC = read(ASSETS, "phoenix.js");
const ROOT = read(API, "lib/barkpark_web/layouts/root.html.heex");
const FIELD = path.join(ASSETS, "bp-rejoin-words.js");
const RENAME = path.join(ASSETS, "bp-rt-rename.js");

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

const WORDS = ["doc[body]", "doc[main]", "doc[rows][].in.deep", "doc[rows][].note", "doc[title]"];
const quoted = (value) => value.replace(/"/g, "&quot;");
const editor = (id, attrs, name, more = "") =>
  `<div id="${id}" phx-update="ignore"${attrs}><input type="hidden" id="bp-rt-hidden-${id}" name="${name}" value="r0">${more}<bp-rich-text-editor></bp-rich-text-editor></div>`;
// A row, by its key: its text inputs and its rich text go with it.
const drawn = ([key, note], i) =>
  `<div id="row-${key}">` +
  (key.startsWith("plain") ? "" : `<input type="hidden" id="key-${key}" name="doc[rows][${i}]._key" value="${key}">`) +
  `<input type="text" id="f-${key}-note" name="doc[rows][${i}].note" value="${note}">` +
  `<input type="text" id="f-${key}-deep" name="doc[rows][${i}].in.deep" value="d0">` +
  editor(`rt-${key}`, ` data-pt-subfield="doc[rows][${i}].rt"`, `doc[rows][${i}].rt`,
    `<input type="hidden" name="_bp_rt_drew[]" data-bp-rt-drew value="doc[rows][${i}].rt|${key}">`) +
  `</div>`;

// The editor form as the server draws it. `data-bp-words` names the fields the
// server can tell about (`RejoinWords.attr/1`).
const form = ({ doc = "d1", title = "T0", note = "n1", rows = [["r1", note]], rt = "g0", kind = "a" } = {}) =>
  `<div id="pane-form-holder"><form id="editor-form" phx-value-_bp_doc="${doc}" data-bp-words="${quoted(JSON.stringify(WORDS))}">` +
  `<input type="text" id="f-title" name="doc[title]" value="${title}">` +
  rows.map(drawn).join("") +
  `<textarea id="f-body" name="doc[body]">b0</textarea>` +
  `<input type="date" id="f-when" name="doc[when]" value="2026-01-01">` +
  `<textarea id="f-lang" name="doc[lang].en">l0</textarea>` +
  `<select id="f-kind" name="doc[kind]">${["a", "b", "c"].map((v) => `<option value="${v}"${v === kind ? " selected" : ""}>${v}</option>`).join("")}</select>` +
  editor(`main-${rt}`, "", "doc[main]") +
  editor("blurb", "", "doc[blurb].en") +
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
  window.eval(fs.readFileSync(RENAME, "utf8"));
  const onBeforeElUpdated = window.eval(`(${CALLBACK})`);

  const el = (name) => document.querySelector(`[name="${name}"]`);
  const posts = [];
  document.addEventListener("input", (e) => posts.push(e.target.name));
  // LiveView posts a waiting input at once on this event, which does not
  // bubble: whether alone, and the form as it is read then.
  const sent = [];
  document.addEventListener("blur", (e) => {
    if (e.isTrusted) return;
    const f = document.getElementById("editor-form");
    sent.push({ name: e.target.name, only: f.getAttribute("phx-value-_bp_only"), form: [...new window.FormData(f)] });
  }, true);

  const patch = (next, root = "pane-form-holder") => {
    const focused = document.activeElement;
    const to = document.createElement("div");
    to.innerHTML = next;
    morphdom(document.getElementById(root), to.firstChild, {
      getNodeKey: (node) => node.id,
      onBeforeElUpdated: (fromEl, toEl) => {
        onBeforeElUpdated(fromEl, toEl);
        if (fromEl.getAttribute("phx-update") === "ignore") {
          for (const { name, value } of [...toEl.attributes]) if (name.startsWith("data-")) fromEl.setAttribute(name, value);
          return false;
        }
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
  const drop = () =>
    window.dispatchEvent(new window.CustomEvent("phx:page-loading-start", { detail: { kind: "error", to: "http://localhost/" } }));
  // A rich text editor, a picker: words or a choice written to a hidden input.
  const write = (name, text) => {
    el(name).dispatchEvent(new window.CustomEvent("bp-change", { bubbles: true, detail: { value: text } }));
    el(name).value = text;
    el(name).dispatchEvent(new window.Event("input", { bubbles: true }));
  };
  // The main view has joined again; then what the page does in a moment.
  const back = () => {
    window.dispatchEvent(new window.CustomEvent("phx:page-loading-stop", { detail: { kind: "initial", to: "http://localhost/" } }));
    return new Promise((r) => window.setTimeout(r, 5));
  };
  // Long before now.
  const longAgo = (fn) => {
    const real = window.Date.now;
    window.Date.now = () => real() - 60_000;
    fn();
    window.Date.now = real;
  };
  const names = () => sent.map((s) => s.name);
  return { window, document, el, patch, type, write, drop, back, longAgo, posts, sent, names };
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
  await p.back();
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
  await p.back();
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
  await p.back();
  assert.deepEqual(p.posts, ["doc[title]"]);
});

await check("another view's rejoin patch comes first: the editor's patch still keeps the words", async () => {
  const p = page();
  p.drop();
  p.type(ROW, "n1 Y");
  p.el("doc[title]").focus();
  p.posts.length = 0;
  p.patch(vitals(2), "vitals");
  await new Promise((r) => p.window.setTimeout(r, 5));
  p.patch(form({ note: "BB" }));
  assert.equal(p.el(ROW).value, "n1 Y", "the vitals patch ended the rejoin before the editor's");
  await p.back();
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
  await p.back();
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
  await p.back();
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
  await p.back();
  assert.deepEqual(p.posts, []);
});

await check("only the rejoin's patch: a later patch draws the server's value again", async () => {
  const p = page();
  p.drop();
  p.type(ROW, "n1 Y");
  p.el("doc[title]").focus();
  p.patch(form());
  await p.back();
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

const RICH = "doc[rows][0].rt";

await check("sent at once and alone, before the next message can draw the stored value", async () => {
  const p = page();
  p.drop();
  p.type("doc[title]", "T0 Y");
  p.type(ROW, "n1 Y");
  p.patch(form());
  // What came for the page while it joined is drawn before the line is back.
  p.patch(form());
  assert.equal(p.el(ROW).value, "n1 Y");
  p.back();
  await null;
  assert.deepEqual(p.sent.map((s) => [s.name, s.only]), [["doc[title]", "1"], [ROW, "1"]]);
  assert.equal(p.document.getElementById("editor-form").hasAttribute("phx-value-_bp_only"), false);
});

await check("a post the server never answered, long before the drop was noticed: sent", async () => {
  const p = page();
  p.longAgo(() => {
    p.type("doc[title]", "T0 Y");
    p.write(RICH, "r0 Y");
  });
  p.el("doc[title]").setAttribute("data-phx-ref-lock", "3");
  p.el(RICH).setAttribute("data-phx-ref-lock", "4");
  p.el(ROW).focus();
  p.drop();
  p.patch(form());
  assert.equal(p.el("doc[title]").value, "T0 Y");
  await p.back();
  assert.deepEqual(p.names(), ["doc[title]", RICH]);
});

for (const name of [RICH, "doc[main]"]) {
  await check(`${name}, a rich text, typed while down: sent once; just before the drop: sent; long before: not`, async () => {
    const p = page();
    p.drop();
    p.write(name, "r0 Y");
    p.write(name, "r0 YY");
    p.patch(form());
    await p.back();
    assert.equal(p.el(name).value, "r0 YY");
    assert.deepEqual(p.sent.map((s) => [s.name, s.only]), [[name, "1"]]);

    const recent = page();
    recent.write(name, "r0 Y");
    recent.drop();
    recent.patch(form());
    await recent.back();
    assert.deepEqual(recent.names(), [name]);

    const old = page();
    old.longAgo(() => old.write(name, "r0 old"));
    old.drop();
    old.patch(form());
    await old.back();
    assert.deepEqual(old.names(), []);
  });
}

await check("the rejoin draws another document, or the rich text anew: it is not sent", async () => {
  const p = page();
  p.drop();
  p.write("doc[main]", "r0 Y");
  p.patch(form({ doc: "d2" }));
  await p.back();
  assert.deepEqual(p.names(), []);

  const anew = page();
  anew.drop();
  anew.write("doc[main]", "r0 Y");
  anew.patch(form({ rt: "g1" }));
  await anew.back();
  assert.equal(anew.el("doc[main]").value, "r0");
  assert.deepEqual(anew.names(), []);
});

await check("another editor puts a row in front meanwhile: the words are sent from their own row's new place", async () => {
  const p = page(form({ rows: [["r1", "n1"], ["r2", "n2"]] }));
  p.drop();
  p.type("doc[rows][1].note", "n2 Y");
  p.write("doc[rows][1].rt", "r2 Y");
  p.el("doc[title]").focus();
  const theirs = form({ rows: [["r0", "n0"], ["r1", "n1"], ["r2", "n2"]] });
  p.patch(theirs);
  p.patch(theirs);
  await p.back();
  assert.deepEqual(p.names(), ["doc[rows][2].note", "doc[rows][2].rt"]);
  for (const { form: posted } of p.sent) {
    const has = (name) => posted.filter(([k]) => k === name).map(([, v]) => v);
    assert.deepEqual(has("doc[rows][2]._key"), ["r2"]);
    assert.deepEqual(has("doc[rows][2].note"), ["n2 Y"]);
    assert.deepEqual([0, 1, 2].map((i) => has(`doc[rows][${i}].rt`)), [["r0"], ["r0"], ["r2 Y"]]);
    assert.deepEqual(has("_bp_rt_drew[]").sort(), ["doc[rows][0].rt|r0", "doc[rows][1].rt|r1", "doc[rows][2].rt|r2"]);
  }
});

// The server cannot tell whether somebody else changed these too
// (`RejoinWords`), but the page can: sent alone, right after the title. With the
// whole form they carried the title as it was before the server's answer to it.
for (const [name, value] of [["doc[when]", "2026-02-02"], ["doc[lang].en", "l0 Y"]]) {
  await check(`${name}, which the server cannot tell about: kept and sent at once, alone, after the title`, async () => {
    const rows = [["plain1", "n1"]];
    const p = page(form({ rows }));
    p.drop();
    p.type(name, value);
    p.type("doc[title]", "T0 Y");
    p.el(ROW).focus();
    p.posts.length = 0;
    p.patch(form({ rows }));
    assert.equal(p.el(name).value, value);
    p.back();
    await null;
    assert.deepEqual(p.sent.map((s) => [s.name, s.only]), [["doc[title]", "1"], [name, "1"]]);
    assert.deepEqual(p.sent[1].form.filter(([key]) => key === name), [[name, value]]);
    await p.back();
    assert.deepEqual(p.posts, ["doc[title]", name], "each is posted once");
  });
}

await check("a language's rich text beside a title: each alone; a reference is drawn as stored", async () => {
  const p = page();
  p.drop();
  p.write("doc[ref]", "p2");
  p.write("doc[blurb].en", "r0 Y");
  p.type("doc[title]", "T0 Y");
  p.el(ROW).focus();
  p.posts.length = 0;
  p.patch(form());
  await p.back();
  const want = ["doc[title]", "doc[blurb].en"];
  // Without `_bp_only` it is a picker's own post flushed while the line is down.
  assert.deepEqual(p.sent.filter((s) => s.only).map((s) => s.name), want);
  assert.deepEqual(p.posts, want, "nothing is posted later");
  assert.equal(p.el("doc[ref]").value, "p1");
  assert.equal(p.el("doc[blurb].en").value, "r0 Y");
});

// Nor can the page tell which row it is, when the row has no key: it was sent to
// whatever row had come to that place.
await check("a string deep in a row that has no key: drawn as stored, only the title is sent", async () => {
  const rows = [["plain1", "n1"]];
  const p = page(form({ rows }));
  p.drop();
  p.type("doc[rows][0].in.deep", "d0 Y");
  p.type("doc[title]", "T0 Y");
  p.el(ROW).focus();
  p.posts.length = 0;
  p.patch(form({ rows }));
  await p.back();
  assert.equal(p.el("doc[rows][0].in.deep").value, "d0");
  assert.deepEqual(p.posts, ["doc[title]"]);
});

await check("a string deep in a row that has its key: sent alone", async () => {
  const p = page();
  p.drop();
  p.type("doc[rows][0].in.deep", "d0 Y");
  p.patch(form());
  await p.back();
  assert.deepEqual(p.names(), ["doc[rows][0].in.deep"]);
});

await check("a reference, a choice: never sent, and drawn over; a language's rich text: sent alone", async () => {
  const p = page();
  p.drop();
  p.write("doc[blurb].en", "r0 Y");
  p.write("doc[ref]", "p2");
  p.type("doc[kind]", "b");
  p.el(ROW).focus();
  p.posts.length = 0;
  p.patch(form({ kind: "c" }));
  await p.back();
  assert.equal(p.el("doc[kind]").value, "c");
  assert.equal(p.el("doc[ref]").value, "p1");
  assert.deepEqual(p.posts, ["doc[blurb].en"]);
});

await check("the line went and came back on a page with no form: the next drop counts", async () => {
  const p = page(`<div id="pane-form-holder"><p>A list</p></div>`);
  p.drop();
  // Each attempt that fails is announced again.
  p.drop();
  p.patch(`<div id="pane-form-holder"><p>A list</p></div>`);
  await p.back();
  p.patch(form());
  p.drop();
  p.type("doc[title]", "T0 Y");
  p.el(ROW).focus();
  p.patch(form());
  assert.equal(p.el("doc[title]").value, "T0 Y");
  await p.back();
  assert.deepEqual(p.names(), ["doc[title]"]);
});

await check("another load that ends while the line is down does not end the drop", async () => {
  const p = page();
  p.drop();
  p.type("doc[title]", "T0 Y");
  p.el(ROW).focus();
  p.window.dispatchEvent(new p.window.CustomEvent("phx:page-loading-stop", { detail: { kind: "element" } }));
  await null;
  p.patch(form());
  await p.back();
  assert.deepEqual(p.names(), ["doc[title]"]);
});

if (failures) {
  console.log(`\n${failures} failing`);
  process.exit(1);
}
console.log("ok desk rejoin words: what was typed while the socket was down stays, focused or not");
