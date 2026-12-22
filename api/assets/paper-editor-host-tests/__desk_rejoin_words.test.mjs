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
const form = ({ doc = "d1", title = "T0", note = "n1", rows = [["r1", note]], rt = "g0", kind = "a", on = false, when = "2026-01-01", lang = "l0", size = "" } = {}) =>
  `<div id="pane-form-holder"><form id="editor-form" phx-value-_bp_doc="${doc}" data-bp-words="${quoted(JSON.stringify(WORDS))}">` +
  `<input type="text" id="f-title" name="doc[title]" value="${title}">` +
  rows.map(drawn).join("") +
  `<textarea id="f-body" name="doc[body]">b0</textarea>` +
  `<input type="date" id="f-when" name="doc[when]" value="${when}">` +
  `<textarea id="f-lang" name="doc[lang].en">${lang}</textarea>` +
  `<label class="form-switch"><input type="hidden" name="doc[on]" value="false"><input id="f-on" type="checkbox" name="doc[on]" value="true"${on ? " checked" : ""} phx-debounce="100" data-switch-value="${on}" data-switch-doc="x">` +
  `<span class="form-switch-state"><span class="form-switch-state-off">Off</span><span class="form-switch-state-on">On</span></span></label>` +
  `<div role="radiogroup">${["s", "m", "l"].map((v) => `<label class="form-radio"><input type="radio" name="doc[size]" value="${v}"${v === size ? " checked" : ""}><span>Size ${v}</span></label>`).join("")}</div>` +
  `<select id="f-kind" name="doc[kind]">${["a", "b", "c"].map((v) => `<option value="${v}"${v === kind ? " selected" : ""}>Kind ${v}</option>`).join("")}</select>` +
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
    sent.push({ name: e.target.name, only: f.getAttribute("phx-value-_bp_only"), told: JSON.parse(f.getAttribute("phx-value-_bp_told")), form: [...new window.FormData(f)] });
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

// A choice, a date and the like: the page tells itself whether somebody else
// changed it meanwhile (task-f52ddf06af07cceb).
const pick = {
  on: { css: "#f-on", to: "true", was: { on: false }, theirs: null, words: [] },
  kind: { css: "#f-kind", to: "b", was: { kind: "a" }, theirs: { kind: "c" }, words: ["Kind b", "Kind c"] },
  size: { css: '[name="doc[size]"][value="m"]', to: "m", was: { size: "s" }, theirs: { size: "l" }, words: ["Size m", "Size l"] },
  when: { css: "#f-when", to: "2026-02-02", was: {}, theirs: { when: "2026-03-03" }, words: ["2026-02-02", "2026-03-03"] },
  lang: { css: "#f-lang", to: "l0 Y", was: {}, theirs: { lang: "their words" }, words: ["l0 Y", "their words"] },
  deep: { css: "#f-plain1-deep", to: "d0 Y", was: { rows: [["plain1", "n1"]] }, theirs: null, words: [] },
};
const change = (p, { css, to }) => {
  const el = p.document.querySelector(css);
  el.focus();
  if (el.type === "checkbox" || el.type === "radio") el.checked = el.type === "radio" || to === "true";
  else el.value = to;
  el.dispatchEvent(new p.window.Event("input", { bubbles: true }));
  return el;
};
const state = (p, { css }) => {
  const el = p.document.querySelector(css);
  if (el.type === "radio") return p.document.querySelector('[name="doc[size]"]:checked')?.value ?? "";
  return el.type === "checkbox" ? String(el.checked) : el.value;
};

for (const [what, it] of Object.entries(pick)) {
  for (const focused of [true, false]) {
    const p = page(form(it.was));
    p.drop();
    const el = change(p, it);
    if (!focused) p.el("doc[title]").focus();
    p.patch(form(it.was));
    p.patch(form(it.was));
    await p.back();
    await check(`${what}, ${focused ? "still in it" : "left"}: nobody else changed it, so it is put back and sent alone`, async () => {
      assert.equal(state(p, it), it.to);
      assert.deepEqual(p.sent.map((s) => [s.name, s.only, s.told]), [[el.name, "1", null]]);
      assert.ok(p.sent[0].form.some(([k, v]) => k === el.name && v === it.to));
    });

    if (!it.theirs) continue;
    const q = page(form(it.was));
    q.drop();
    change(q, it);
    if (!focused) q.el("doc[title]").focus();
    q.patch(form(it.theirs));
    await q.back();
    await check(`${what}, ${focused ? "still in it" : "left"}: another editor changed it: theirs is shown, and the person is told`, async () => {
      assert.equal(state(q, it), Object.values(it.theirs)[0]);
      assert.deepEqual(q.sent.map((s) => [s.name, s.only, s.told]), [[el.name, null, { mine: it.words[0], stored: it.words[1] }]]);
    });
  }
}

await check("two editors made the same change: nothing to send, nothing to say", async () => {
  const p = page();
  p.drop();
  change(p, pick.on);
  change(p, pick.kind);
  p.patch(form({ on: true, kind: "b" }));
  await p.back();
  assert.deepEqual([state(p, pick.on), state(p, pick.kind)], ["true", "b"]);
  assert.deepEqual(p.sent, []);
});

await check("changed and changed back while down: what is stored, nothing said", async () => {
  const p = page();
  p.drop();
  change(p, pick.kind);
  change(p, { ...pick.kind, to: "a" });
  p.patch(form({ kind: "c" }));
  await p.back();
  assert.equal(state(p, pick.kind), "c");
  assert.deepEqual(p.names(), ["doc[kind]"]);
  assert.deepEqual(p.sent[0].told, { mine: "Kind a", stored: "Kind c" });
});

await check("a switch and a choice, then the line goes again before the answer: the first drawing still counts", async () => {
  const p = page();
  p.drop();
  change(p, pick.on);
  change(p, pick.kind);
  p.patch(form());
  await p.back();
  assert.deepEqual(p.names(), ["doc[on]", "doc[kind]"]);
  for (const css of ["#f-on", "#f-kind"]) p.document.querySelector(css).setAttribute("data-phx-ref-lock", "5");
  p.sent.length = 0;
  p.drop();
  p.patch(form());
  await p.back();
  assert.deepEqual([state(p, pick.on), state(p, pick.kind)], ["true", "b"]);
  assert.deepEqual(p.sent.map((s) => [s.name, s.only]), [["doc[on]", "1"], ["doc[kind]", "1"]]);

  for (const css of ["#f-on", "#f-kind"]) p.document.querySelector(css).setAttribute("data-phx-ref-lock", "6");
  p.sent.length = 0;
  p.drop();
  p.patch(form({ kind: "c" }));
  await p.back();
  assert.equal(state(p, pick.kind), "c");
  assert.deepEqual(p.sent.map((s) => [s.name, s.told]), [["doc[on]", null], ["doc[kind]", { mine: "Kind b", stored: "Kind c" }]]);
});

await check("a choice made just before the line went counts; one made and answered long before does not", async () => {
  const p = page();
  change(p, pick.kind);
  p.drop();
  p.patch(form());
  await p.back();
  assert.deepEqual(p.names(), ["doc[kind]"]);

  const old = page();
  old.longAgo(() => change(old, pick.kind));
  old.drop();
  old.patch(form({ kind: "c" }));
  await old.back();
  assert.deepEqual(old.names(), []);
});

await check("a field that can no longer be changed: what is stored, and the person is told", async () => {
  const p = page();
  p.drop();
  change(p, pick.kind);
  p.patch(form().replace('<select id="f-kind"', '<select disabled id="f-kind"'));
  await p.back();
  assert.equal(state(p, pick.kind), "a");
  assert.deepEqual(p.sent.map((s) => s.told), [{}]);
});

await check("a string deep in a row that has its key: sent alone", async () => {
  const p = page();
  p.drop();
  p.type("doc[rows][0].in.deep", "d0 Y");
  p.patch(form());
  await p.back();
  assert.deepEqual(p.names(), ["doc[rows][0].in.deep"]);
});

await check("a language's rich text and a reference: told as not saved, or along with the whole form when a text was written too", async () => {
  const p = page();
  p.drop();
  p.write("doc[blurb].en", "r0 Y");
  p.write("doc[ref]", "p2");
  p.patch(form());
  await p.back();
  assert.deepEqual(p.sent.map((s) => [s.name, s.only, s.told]), [["doc[blurb].en", null, {}], ["doc[ref]", null, {}]]);
  assert.equal(p.el("doc[ref]").value, "p2");

  const q = page();
  q.drop();
  q.write("doc[ref]", "p2");
  q.type("doc[title]", "T0 Y");
  q.posts.length = 0;
  q.patch(form());
  await q.back();
  assert.deepEqual(q.sent.map((s) => [s.name, s.only, s.told]), [["doc[title]", "1", null]]);
  assert.deepEqual(q.posts, ["doc[title]", "doc[title]"], "alone, then with the whole form as before");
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
