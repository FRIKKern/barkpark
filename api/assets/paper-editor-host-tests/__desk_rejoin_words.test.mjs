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
  `<label class="form-switch"><input type="hidden" name="doc[rows][${i}].on" value="false"><input id="f-${key}-on" type="checkbox" name="doc[rows][${i}].on" value="true" data-switch-value="false"><span class="form-switch-state-off">Off</span><span class="form-switch-state-on">On</span></label>` +
  // Its id is by place, as a code list's is.
  `<select id="f-rows-${i}-code" name="doc[rows][${i}].code"><option value="A" selected>A</option><option value="B">B</option></select>` +
  `<label><input type="radio" name="doc[rows][${i}].size" value="s" checked>s</label><label><input type="radio" name="doc[rows][${i}].size" value="m">m</label>` +
  `<input type="text" id="f-${key}-deep" name="doc[rows][${i}].in.deep" value="d0">` +
  editor(`rt-${key}`, ` data-pt-subfield="doc[rows][${i}].rt"`, `doc[rows][${i}].rt`,
    `<input type="hidden" name="_bp_rt_drew[]" data-bp-rt-drew value="doc[rows][${i}].rt|${key}">`) +
  `</div>`;

// The editor form as the server draws it. `data-bp-words` names the fields the
// server can tell about (`RejoinWords.attr/1`).
const form = ({ doc = "d1", title = "T0", note = "n1", rows = [["r1", note]], rt = "g0", kind = "a", on = false, when = "2026-01-01", lang = "l0", size = "" } = {}) =>
  `<div id="pane-form-holder"><form id="editor-form" phx-value-_bp_doc="${doc}" data-bp-words="${quoted(JSON.stringify(WORDS))}">` +
  `<input type="hidden" name="_bp_seen" id="seen" value="{}">` +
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
  const flushed = [];
  let down = false;
  document.addEventListener("blur", (e) => {
    if (e.isTrusted) return;
    if (down) return flushed.push(e.target.name);
    const f = document.getElementById("editor-form");
    sent.push({ name: e.target.name, told: JSON.parse(f.getAttribute("phx-value-_bp_told")), only: f.getAttribute("phx-value-_bp_only"), form: [...new window.FormData(f)] });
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
  const drop = () => {
    down = true;
    window.dispatchEvent(new window.CustomEvent("phx:page-loading-start", { detail: { kind: "error", to: "http://localhost/" } }));
  };
  // A rich text editor, a picker: words or a choice written to a hidden input.
  const write = (name, text) => {
    el(name).value = text;
    el(name).dispatchEvent(new window.Event("input", { bubbles: true }));
  };
  // The main view has joined again; then what the page does in a moment.
  const back = () => {
    down = false;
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
  const told = () => sent.filter((s) => s.told).map((s) => [s.name, s.told]);
  return { window, document, el, patch, type, write, drop, back, longAgo, posts, sent, names, flushed, told };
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
  assert.deepEqual(anew.told(), [["_bp_seen", [{ name: "doc[main]", mine: "r0 Y" }]]]);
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

// Words the server cannot tell about (`RejoinWords`): as before this script sent
// anything, with the whole form and after the field's delay. The title is sent
// alone first.
for (const [name, value] of [["doc[lang].en", "l0 Y"], ["doc[rows][0].in.deep", "d0 Y"]]) {
  await check(`${name}, words the server cannot tell about: kept and posted with the whole form, the title alone first`, async () => {
    const rows = [["plain1", "n1"]];
    const p = page(form({ rows }));
    p.drop();
    p.type(name, value);
    p.type("doc[title]", "T0 Y");
    p.el(ROW).focus();
    p.posts.length = 0;
    p.patch(form({ rows }));
    assert.equal(p.el(name).value, value);
    await p.back();
    assert.deepEqual(p.sent.map((s) => [s.name, s.only]), [["doc[title]", "1"]]);
    assert.deepEqual(p.posts, ["doc[title]", name]);
  });
}

// What is picked is never sent (task-f52ddf06af07cceb): shown as stored, and told.
const pick = {
  on: { css: "#f-on", to: "true", was: "false", said: ["On", "Off"] },
  kind: { css: "#f-kind", to: "b", was: "a", said: ["Kind b", "Kind a"], theirs: { kind: "c" }, now: ["c", "Kind c"] },
  size: { css: '[name="doc[size]"][value="m"]', to: "m", was: "s", said: ["Size m", "Size s"], theirs: { size: "l" }, now: ["l", "Size l"] },
  when: { css: "#f-when", to: "2026-02-02", was: "2026-01-01", said: ["2026-02-02", "2026-01-01"], theirs: { when: "" }, now: ["", ""] },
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
  if (el.type === "radio") return p.document.querySelector(`[name="${el.name}"]:checked`)?.value ?? "";
  return el.type === "checkbox" ? String(el.checked) : el.value;
};
const drawing = { size: "s" };

for (const [what, it] of Object.entries(pick)) {
  for (const focused of [true, false]) {
    for (const [who, theirs, now, said] of [["nobody", {}, it.was, it.said[1]], ["somebody", it.theirs, ...(it.now || [])]]) {
      if (!theirs) continue;
      await check(`${what}, ${focused ? "still in it" : "left"}, ${who} else changed it: what is stored is shown, nothing is sent, and it is told`, async () => {
        const p = page(form(drawing));
        p.drop();
        const { name } = change(p, it);
        assert.ok(p.flushed.includes(name), "no post waits for the line");
        if (!focused) p.el("doc[title]").focus();
        p.posts.length = 0;
        p.patch(form({ ...drawing, ...theirs }));
        await p.back();
        assert.equal(state(p, it), now);
        assert.deepEqual(p.told(), [["_bp_seen", [{ name, mine: it.said[0], stored: said }]]]);
        assert.deepEqual(p.posts, ["_bp_seen"]);
        assert.equal(p.document.getElementById("editor-form").hasAttribute("phx-value-_bp_told"), false);
      });
    }
  }
}

await check("the same as what is stored now, or picked back: nothing is said", async () => {
  const p = page();
  p.drop();
  change(p, pick.on);
  change(p, pick.kind);
  change(p, { ...pick.kind, to: "a" });
  p.patch(form({ on: true }));
  await p.back();
  assert.deepEqual([state(p, pick.on), state(p, pick.kind)], ["true", "a"]);
  assert.deepEqual(p.sent, []);
});

await check("picked just before the line went: told if it did not arrive; long before: nothing", async () => {
  const p = page();
  change(p, pick.kind);
  p.drop();
  assert.deepEqual(p.flushed, ["doc[kind]"]);
  p.patch(form());
  await p.back();
  assert.deepEqual(p.told(), [["_bp_seen", [{ name: "doc[kind]", mine: "Kind b", stored: "Kind a" }]]]);

  const old = page();
  old.longAgo(() => change(old, pick.kind));
  old.drop();
  old.patch(form({ kind: "c" }));
  await old.back();
  assert.deepEqual(old.sent, []);
});

await check("picked in a row: shown as stored in its own row; told without the stored value when its place is not certain", async () => {
  const at = (key) => ({ on: `#f-${key}-on`, size: `#row-${key} input[value="m"]` });
  const rows = [["r1", "n1"], ["r2", "n2"]];
  const p = page(form({ rows }));
  p.drop();
  change(p, { css: at("r2").on, to: "true" });
  p.patch(form({ rows: [["r0", "n0"], ...rows] }));
  await p.back();
  assert.deepEqual(p.told(), [["_bp_seen", [{ name: "doc[rows][1].on", mine: "On", stored: "Off" }]]]);
  assert.equal(p.document.querySelector(at("r2").on).checked, false);

  // The id of a code list is by place: the page's own is another row's now.
  const q = page(form({ rows }));
  q.drop();
  change(q, { css: "#f-rows-1-code", to: "B" });
  q.patch(form({ rows: [["r0", "n0"], ...rows] }));
  await q.back();
  assert.deepEqual(q.told(), [["_bp_seen", [{ name: "doc[rows][1].code", mine: "B" }]]]);

  // The row is gone, and with it words that were written in it.
  const gone = page(form({ rows }));
  gone.drop();
  change(gone, { css: at("r2").size });
  gone.type("doc[rows][1].note", "n2 Y");
  gone.write("doc[rows][1].rt", "<p>r2 <b>Y</b></p>");
  gone.patch(form({ rows: rows.slice(0, 1) }));
  await gone.back();
  assert.deepEqual(gone.told(), [["_bp_seen", [
    { name: "doc[rows][1].size", mine: "m" }, { name: "doc[rows][1].note", mine: "n2 Y" }, { name: "doc[rows][1].rt", mine: "r2 Y" },
  ]]]);

  // No key: nobody can say which row it is.
  const plain = page(form({ rows: [["plain1", "n1"]] }));
  plain.drop();
  change(plain, { css: "#f-plain1-on", to: "true" });
  plain.patch(form({ rows: [["plain1", "n1"]] }));
  await plain.back();
  assert.deepEqual(plain.told(), [["_bp_seen", [{ name: "doc[rows][0].on", mine: "On" }]]]);
});

await check("a page of a former version: what was picked and written stays, and nothing is sent", async () => {
  const p = page();
  p.drop();
  change(p, pick.kind);
  change(p, pick.on);
  p.type("doc[lang].en", "l0 Y");
  p.type("doc[title]", "T0 Y");
  p.posts.length = 0;
  p.patch(form({ kind: "c" }).replace("<form", "<div data-old-page></div><form"));
  await p.back();
  assert.deepEqual([state(p, pick.kind), state(p, pick.on)], ["b", "true"]);
  assert.deepEqual([p.el("doc[lang].en").value, p.el("doc[title]").value], ["l0 Y", "T0 Y"]);
  assert.deepEqual([p.posts, p.sent], [[], []]);
});

await check("a string deep in a row that has its key: sent alone", async () => {
  const p = page();
  p.drop();
  p.type("doc[rows][0].in.deep", "d0 Y");
  p.patch(form());
  await p.back();
  assert.deepEqual(p.names(), ["doc[rows][0].in.deep"]);
});

await check("a widget no patch draws, a language's rich text, a reference: told, never sent", async () => {
  const p = page();
  p.drop();
  p.write("doc[blurb].en", "r0 Y");
  p.write("doc[ref]", "p2");
  p.type("doc[title]", "T0 Y");
  p.posts.length = 0;
  p.patch(form());
  await p.back();
  assert.deepEqual(p.told(), [["_bp_seen", [{ name: "doc[blurb].en" }, { name: "doc[ref]" }]]]);
  assert.deepEqual(p.posts, ["doc[title]", "_bp_seen"]);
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
