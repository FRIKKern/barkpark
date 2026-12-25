// A number, a date, a slug, a link or a language's plain text written while the
// line was down is sent, alone, only when nobody else has changed the field since
// the page saw it (decided 25 December 2026, task-39a0fec32d005c71). If somebody
// has, theirs stays and is shown, and what was written is told. Before that it was
// written over theirs, without a word.
//
// In an object and in a list of plain values too, and in a row that has a `_key`.
// In a row that has none nobody can tell which row it is now: it is told.
//
// The shipped LiveView, its delays and its own patches, against a server that
// stores what it is posted and answers after a while.
//
// Run: node ../paper-editor-host-tests/__desk_rejoin_words_plain.test.mjs
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { JSDOM } from "./jsdom.mjs";

const read = (path) => readFileSync(new URL(path, import.meta.url), "utf8");
const phoenix = read("../../priv/static/assets/phoenix.js");
const liveView = read("../../priv/static/assets/phoenix_live_view.js");
const rejoin = read(process.env.REJOIN_WORDS || "../../priv/static/assets/bp-rejoin-words.js");
const layout = read("../../lib/barkpark_web/layouts/root.html.heex");
const callback = layout.match(/onBeforeElUpdated: (\(fromEl, toEl\) => \{[\s\S]*?\n        \}),/);
assert.ok(callback, "the layout defines the LiveSocket patch callback");

const wait = (ms) => new Promise((done) => setTimeout(done, ms));

// Name, type, delay as the views draw it (null: posted at once), stored, mine, theirs.
const FIELDS = {
  count: ["doc[count]", "text", 500, "5", "57", "8"],
  day: ["doc[day]", "date", 300, "2026-01-01", "2026-02-03", "2026-03-04"],
  slug: ["doc[slug]", "text", 500, "a-slug", "another-slug", "their-slug"],
  link: ["doc[link]", "url", 500, "https://x.example/", "https://y.example/", "https://z.example/"],
  lang: ["doc[lang].en", "area", null, "Text", "Text offline", "Their text"],
  inner: ["doc[meta].size", "text", null, "1", "12", "3"],
  word: ["doc[words][1]", "text", null, "w1", "w1 offline", "their w1"],
};
const at = (name, i) => FIELDS[name][i];

function page(t) {
  const { window } = new JSDOM('<div id="root" data-phx-session="session"></div>', {
    runScripts: "outside-only",
    url: "http://localhost/",
    pretendToBeVisual: true,
  });
  t.after(() => window.close());
  window.BarkparkPreviewDay = { day() {} };
  // LiveView reads the form's id with it as it joins again; jsdom has none.
  window.CSS = { escape: String };
  for (const script of [phoenix, liveView, rejoin]) window.eval(script);

  const stored = Object.fromEntries(Object.keys(FIELDS).map((name) => [name, at(name, 3)]));
  stored.title = "Title";
  // Each row its key, or none, and a number. Its input is named by its place.
  stored.rows = [["k1", "1"], ["k2", "2"]];
  stored.loose = [[null, "1"]];
  // The document's revision: another one after each save.
  let revision = 0;
  let saved;
  const rev = () => {
    const now = JSON.stringify(stored);
    if (now !== saved) revision += 1;
    saved = now;
    return revision;
  };
  const delay = (ms) => (ms === null ? "" : ` phx-debounce="${ms}"`);
  const box = (id, [name, type, ms], value) =>
    type === "area"
      ? `<textarea id="f-${id}" name="${name}"${delay(ms)}>${value}</textarea>`
      : `<input type="${type}" id="f-${id}" name="${name}" value="${value}"${delay(ms)}>`;
  const rows = (list) =>
    stored[list].map(([key, n], i) =>
      `<div>${key ? `<input type="hidden" name="doc[${list}][${i}]._key" value="${key}">` : ""}` +
      `${box(`${list}-${i}`, [`doc[${list}][${i}].n`, "text", null], n)}</div>`).join("");
  const render = () =>
    `<form id="editor-form" phx-auto-recover="ignore" phx-change="autosave" phx-value-_bp_doc="d1" data-bp-rev="${rev()}" data-bp-words='["doc[title]"]'>` +
    `<input type="hidden" name="_bp_seen" id="bp-seen-d1" value="{}" phx-update="ignore">` +
    box("title", ["doc[title]", "text", 300], stored.title) +
    Object.keys(FIELDS).map((name) => box(name, FIELDS[name], stored[name])).join("") +
    rows("rows") + rows("loose") +
    `</form><button id="elsewhere">x</button>`;

  const socket = new window.LiveView.LiveSocket("/live", window.Phoenix.Socket, {
    dom: { onBeforeElUpdated: window.eval(`(${callback[1]})`) },
  });
  const view = socket.newRootView(window.document.getElementById("root"));
  const join = () => view.onJoin({ rendered: { s: ["", ""], 0: render() }, liveview_version: socket.version() });
  join();
  let up = true;
  let silent = false;
  view.channel.canPush = () => up;
  socket.bindForms();

  const posts = [];
  const tells = [];
  view.channel.push = (_kind, payload) => {
    if (silent) return { receive() { return this; } };
    const params = new URLSearchParams(payload.value);
    const target = payload.meta._target;
    const only = "_bp_only" in payload.meta;
    const tell = payload.meta._bp_told;
    if (tell) tells.push(...JSON.parse(tell));
    else posts.push([target, only]);
    const callbacks = {};
    setTimeout(() => {
      const take = (key, put) => {
        if (!tell && params.has(key) && (!only || key === target)) put(params.get(key));
      };
      take("doc[title]", (value) => { stored.title = value; });
      for (const name of Object.keys(FIELDS)) take(at(name, 0), (value) => { stored[name] = value; });
      for (const list of ["rows", "loose"])
        stored[list].forEach((row, i) => take(`doc[${list}][${i}].n`, (value) => { row[1] = value; }));
      callbacks.ok({ diff: { 0: render() } });
    }, 40);
    const push = { receive: (status, fn) => ((callbacks[status] = fn), push) };
    return push;
  };

  const event = (name, kind) =>
    window.dispatchEvent(new window.CustomEvent(`phx:page-loading-${name}`, { detail: { kind, to: "http://localhost/" } }));
  const el = (id) => window.document.getElementById(`f-${id}`);
  return {
    stored,
    posts,
    tells,
    // Stored without the page being drawn: a post whose answer was lost, or
    // somebody else's.
    saves(name, value) {
      stored[name] = value;
      rev();
    },
    shows: (id) => el(id).value,
    focused: () => window.document.activeElement.id,
    dies() {
      silent = true;
    },
    down() {
      up = silent = false;
      event("start", "error");
    },
    type(id, value) {
      el(id).focus();
      el(id).value = value;
      el(id).dispatchEvent(new window.Event("input", { bubbles: true }));
    },
    leave: () => window.document.getElementById("elsewhere").focus(),
    // Through LiveView's own rejoin.
    back() {
      up = true;
      view.joinCount = 2;
      join();
      event("stop", "initial");
    },
    draw: () => view.update({ 0: render() }, []),
  };
}

const line = (name, words) => ({ name, mine: words, ...(name === at("lang", 0) ? { wrote: true } : {}) });

for (const name of Object.keys(FIELDS)) {
  const [input, , , , mine, theirs] = FIELDS[name];
  for (const beside of [false, true]) {
    for (const left of [true, false]) {
      const how = `${name}${beside ? " beside a title" : ""}, ${left ? "left" : "the focus still in it"}`;

      test(`${how}, nobody else there: sent alone, and stays`, async (t) => {
        const p = page(t);
        p.down();
        if (beside) p.type("title", "Title offline");
        p.type(name, mine);
        if (left) p.leave();
        await wait(20);
        p.back();
        await wait(800);
        assert.deepEqual([p.stored[name], p.shows(name)], [mine, mine]);
        assert.equal(p.stored.title, beside ? "Title offline" : "Title");
        assert.deepEqual(p.posts, [...(beside ? [["doc[title]", true]] : []), [input, true]]);
        assert.deepEqual(p.tells, []);
      });

      test(`${how}, and somebody else there: theirs stays and is shown, mine is told`, async (t) => {
        const p = page(t);
        p.down();
        if (beside) p.type("title", "Title offline");
        p.type(name, mine);
        if (left) p.leave();
        p.stored[name] = theirs;
        await wait(20);
        p.back();
        await wait(800);
        assert.deepEqual([p.stored[name], p.shows(name)], [theirs, theirs]);
        assert.deepEqual(p.posts, beside ? [["doc[title]", true]] : []);
        assert.deepEqual(p.tells, [line(input, mine)]);
        // What is typed next would be typed into theirs.
        if (!left) assert.notEqual(p.focused(), `f-${name}`, "the focus is let go of");
        p.type(name, mine);
        await wait(700);
        assert.equal(p.stored[name], mine, "written again, it is saved");
      });
    }
  }
}

test("a language's plain text emptied: sent empty; not over somebody else's", async (t) => {
  for (const theirs of [null, "Their text"]) {
    const p = page(t);
    p.down();
    p.type("lang", "");
    p.leave();
    if (theirs) p.stored.lang = theirs;
    await wait(20);
    p.back();
    await wait(300);
    assert.deepEqual([p.stored.lang, p.shows("lang")], [theirs || "", theirs || ""]);
    assert.deepEqual(p.posts, theirs ? [] : [["doc[lang].en", true]]);
    assert.deepEqual(p.tells, theirs ? [line("doc[lang].en", "")] : []);
  }
});

test("somebody else wrote the same: nothing to send or tell", async (t) => {
  const p = page(t);
  p.down();
  p.type("count", "57");
  p.stored.count = "57";
  p.back();
  await wait(300);
  assert.deepEqual([p.posts, p.tells, p.shows("count")], [[], [], "57"]);
});

test("a number of mine saved before the line went, and written on: sent; not when it was changed meanwhile", async (t) => {
  for (const theirs of [null, "8", "5"]) {
    const p = page(t);
    p.type("count", "57");
    await wait(700);
    assert.equal(p.stored.count, "57");
    p.down();
    p.type("count", "578");
    if (theirs) p.stored.count = theirs;
    await wait(20);
    p.back();
    await wait(300);
    assert.equal(p.stored.count, theirs || "578");
    assert.deepEqual(p.tells, theirs ? [line("doc[count]", "578")] : []);
  }
});

test("somebody else's number came while the focus was in the field, and the box never showed it: told", async (t) => {
  const p = page(t);
  p.type("title", "Title");
  await wait(400);
  p.posts.length = 0;
  p.type("count", "5");
  await wait(700);
  p.stored.count = "8";
  p.draw();
  assert.equal(p.shows("count"), "5", "LiveView leaves the box that has the focus");
  p.posts.length = 0;
  p.down();
  p.type("count", "57");
  await wait(20);
  p.back();
  await wait(300);
  assert.deepEqual([p.stored.count, p.posts, p.tells], ["8", [], [line("doc[count]", "57")]]);
});

test("somebody else's number was drawn before the line went: it is the one mine is written on", async (t) => {
  const p = page(t);
  p.type("count", "57");
  await wait(700);
  p.leave();
  p.stored.count = "8";
  p.draw();
  assert.equal(p.shows("count"), "8");
  p.down();
  p.type("count", "88");
  await wait(20);
  p.back();
  await wait(300);
  assert.deepEqual([p.stored.count, p.tells], ["88", []]);
});

test("a row with a key: sent; not over somebody else's", async (t) => {
  for (const theirs of [null, "9"]) {
    const p = page(t);
    p.down();
    p.type("rows-0", "12");
    if (theirs) p.stored.rows[0][1] = theirs;
    await wait(20);
    p.back();
    await wait(300);
    assert.deepEqual(p.stored.rows, [["k1", theirs || "12"], ["k2", "2"]]);
    assert.equal(p.shows("rows-0"), theirs || "12");
    assert.deepEqual(p.tells, theirs ? [line("doc[rows][0].n", "12")] : []);
  }
});

test("another row with the same number came in its place, or the row is gone: not sent, and told", async (t) => {
  for (const rows of [[["k0", "1"], ["k1", "1"], ["k2", "2"]], []]) {
    const p = page(t);
    p.down();
    p.type("rows-0", "12");
    p.stored.rows = rows.map((row) => [...row]);
    await wait(20);
    p.back();
    await wait(300);
    assert.deepEqual([p.stored.rows, p.posts], [rows, []]);
    if (rows.length) assert.equal(p.shows("rows-0"), "1");
    assert.deepEqual(p.tells, [{ ...line("doc[rows][0].n", "12"), gone: true }]);
  }
});

test("a row with no key: never sent, and told", async (t) => {
  const p = page(t);
  p.down();
  p.type("loose-0", "12");
  await wait(20);
  p.back();
  await wait(300);
  assert.deepEqual([p.stored.loose, p.posts, p.shows("loose-0")], [[[null, "1"]], [], "1"]);
  assert.deepEqual(p.tells, [line("doc[loose][0].n", "12")]);
});

test("posted on a line that had died unnoticed, heard or not, and written on: the last is stored", async (t) => {
  for (const heard of [false, true]) {
    const p = page(t);
    p.dies();
    p.type("count", "57");
    await wait(700);
    p.type("count", "578");
    await wait(1700);
    if (heard) p.stored.count = "57";
    p.down();
    p.back();
    await wait(300);
    assert.deepEqual([p.stored.count, p.tells], ["578", []]);
  }
});

// The page cannot tell a post that never arrived from one that was stored and then
// undone by somebody else: the field holds what mine was written on in both. The
// document's revision can.
test("a number of mine was stored with no answer, and somebody else put the old one back: theirs stays, mine is told", async (t) => {
  for (const on of [false, true]) {
    const p = page(t);
    p.dies();
    p.type("count", "57");
    await wait(700);
    p.saves("count", "57");
    p.saves("count", "5");
    if (on) p.type("count", "578");
    p.down();
    await wait(20);
    p.back();
    await wait(300);
    assert.deepEqual([p.stored.count, p.shows("count"), p.posts], ["5", "5", []]);
    assert.deepEqual(p.tells, [line("doc[count]", on ? "578" : "57")]);
  }
});

test("a number of mine that never arrived, and nothing was saved since: sent", async (t) => {
  const p = page(t);
  p.dies();
  p.type("count", "57");
  await wait(700);
  p.down();
  p.back();
  await wait(300);
  assert.deepEqual([p.stored.count, p.posts, p.tells], ["57", [["doc[count]", true]], []]);
});

// Its delay ran out after the line had dropped: no post of it went out, and what the
// field holds is nobody else's.
test("a number begun just before the line went, and written on a second later, and somebody else saved another field: sent", async (t) => {
  const p = page(t);
  p.type("count", "57");
  await wait(200);
  p.down();
  await wait(1000);
  p.type("count", "578");
  p.saves("slug", "their-slug");
  await wait(20);
  p.back();
  await wait(300);
  assert.deepEqual([p.stored.count, p.stored.slug, p.shows("count")], ["578", "their-slug", "578"]);
  assert.deepEqual([p.posts, p.tells], [[["doc[count]", true]], []]);
});

test("a number posted with no answer, and written on after the line went; somebody else put the old one back: told", async (t) => {
  const p = page(t);
  p.dies();
  p.type("count", "57");
  await wait(700);
  p.saves("count", "57");
  p.saves("count", "5");
  p.down();
  p.type("count", "578");
  await wait(20);
  p.back();
  await wait(300);
  assert.deepEqual([p.stored.count, p.shows("count"), p.posts], ["5", "5", []]);
  assert.deepEqual(p.tells, [line("doc[count]", "578")]);
});

test("a number written while the line was down, and somebody else saved another field: sent", async (t) => {
  const p = page(t);
  p.down();
  p.type("count", "57");
  p.saves("slug", "their-slug");
  await wait(20);
  p.back();
  await wait(300);
  assert.deepEqual([p.stored.count, p.stored.slug, p.tells], ["57", "their-slug", []]);
});
