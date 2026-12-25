// A choice made in a drop-down while the line was down, beside a title or a
// number, is stored when the line is back (task-39a0fec32d005c71). The focus is
// still in the drop-down, as it is right after a choice, so LiveView leaves it
// showing the choice; the choice's own post is long gone. It was stored only
// because the title's post carried the whole form, and is sent alone now
// (bp-rejoin-words.js).
//
// The shipped LiveView, its delays and its own patches, against a server that
// stores what it is posted and answers after a while. `__desk_rejoin_words`
// runs this file.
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

// As the classic view draws them (`field_inputs.ex`): their delays with them.
const START = { title: "Title", count: "5", kind: "a", size: "s" };
const MINE = { title: "Title offline", count: "57", kind: "b", size: "m" };
const OPTIONS = { kind: ["a", "b", "c"], size: ["s", "m"] };
const wait = (ms) => new Promise((done) => setTimeout(done, ms));

function page(t, answersAfter) {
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

  const stored = { ...START };
  const text = (name, delay) =>
    `<input type="text" id="f-${name}" name="doc[${name}]" value="${stored[name]}" phx-debounce="${delay}">`;
  const select = (name) =>
    `<select id="f-${name}" name="doc[${name}]" phx-debounce="300">` +
    OPTIONS[name].map((v) => `<option value="${v}"${v === stored[name] ? " selected" : ""}>${v}</option>`).join("") +
    `</select>`;
  const render = () =>
    `<form id="editor-form" phx-auto-recover="ignore" phx-change="autosave" phx-value-_bp_doc="d1" data-bp-words='["doc[title]"]'>` +
    text("title", 300) + text("count", 500) + select("kind") + select("size") +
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
  view.channel.push = (_kind, payload) => {
    if (silent) return { receive() { return this; } };
    const params = new URLSearchParams(payload.value);
    const target = payload.meta._target;
    const only = "_bp_only" in payload.meta;
    posts.push([target, only]);
    const callbacks = {};
    setTimeout(() => {
      for (const name of Object.keys(stored)) {
        const key = `doc[${name}]`;
        if (params.has(key) && (!only || key === target)) stored[name] = params.get(key);
      }
      callbacks.ok({ diff: { 0: render() } });
    }, answersAfter);
    const push = { receive: (status, fn) => ((callbacks[status] = fn), push) };
    return push;
  };

  const event = (name, kind) =>
    window.dispatchEvent(new window.CustomEvent(`phx:page-loading-${name}`, { detail: { kind, to: "http://localhost/" } }));
  const el = (name) => window.document.getElementById(`f-${name}`);
  return {
    stored,
    posts,
    shows: (name) => el(name).value,
    // The line is dead and nobody has noticed: posts leave, no answer comes.
    dies() {
      silent = true;
    },
    down() {
      up = silent = false;
      event("start", "error");
    },
    change(name, value = MINE[name]) {
      el(name).focus();
      el(name).value = value;
      el(name).dispatchEvent(new window.Event("input", { bubbles: true }));
      if (OPTIONS[name]) el(name).dispatchEvent(new window.Event("change", { bubbles: true }));
    },
    focus: (name) => el(name).focus(),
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

// Longer than the choice's delay (300 ms), so its own post is gone.
const GONE = 400;

for (const answersAfter of [40, 700]) {
  for (const name of ["title", "count"]) {
    test(`${name}, then a choice, answered after ${answersAfter} ms: both are stored, and stay`, async (t) => {
      const p = page(t, answersAfter);
      p.down();
      p.change(name);
      p.change("kind");
      await wait(GONE);
      p.back();
      await wait(answersAfter * 3 + 700);
      const said = `posted ${JSON.stringify(p.posts)}`;
      assert.deepEqual(p.stored, { ...START, [name]: MINE[name], kind: MINE.kind }, said);
      p.leave();
      p.draw();
      assert.deepEqual([p.shows(name), p.shows("kind")], [MINE[name], MINE.kind], said);
      assert.deepEqual(p.posts, [[`doc[${name}]`, true], ["doc[kind]", true]], "each is sent once, alone");
    });
  }
}

// The server cannot tell that somebody else chose too: mine is stored over
// theirs, as a number both changed is, and as the whole form did.
test("somebody else chose in it meanwhile: what the page shows is what is stored", async (t) => {
  const p = page(t, 40);
  p.down();
  p.change("title");
  p.change("kind");
  p.stored.kind = "c";
  await wait(GONE);
  p.back();
  await wait(820);
  assert.deepEqual(p.stored, { ...START, title: MINE.title, kind: p.shows("kind") }, `posted ${JSON.stringify(p.posts)}`);
});

test("a choice the page no longer shows is not sent, and no other drop-down is", async (t) => {
  const p = page(t, 40);
  p.down();
  p.change("title");
  p.change("size");
  p.change("kind");
  await wait(GONE);
  p.back();
  await wait(820);
  assert.deepEqual(p.posts, [["doc[title]", true], ["doc[kind]", true]]);
  assert.deepEqual(p.stored, { ...START, title: MINE.title, kind: MINE.kind });
  assert.equal(p.shows("size"), "s");
});

test("chosen back to what was stored: stored as it was", async (t) => {
  const p = page(t, 40);
  p.down();
  p.change("title");
  p.change("kind");
  p.change("kind", START.kind);
  await wait(GONE);
  p.back();
  await wait(820);
  assert.deepEqual(p.stored, { ...START, title: MINE.title });
  assert.equal(p.shows("kind"), START.kind);
});

// Longer than `RECENT_MS`: the choice is remembered for its post, which got no answer.
const LONG = 1700;

test("both posted on a line that had died unnoticed: both are stored", async (t) => {
  const p = page(t, 40);
  p.dies();
  p.change("title");
  p.change("kind");
  await wait(LONG);
  p.down();
  p.back();
  await wait(820);
  assert.deepEqual(p.stored, { ...START, title: MINE.title, kind: MINE.kind }, `posted ${JSON.stringify(p.posts)}`);
});

test("a choice such a line never answered, a title after it, and back in the drop-down: both are stored", async (t) => {
  const p = page(t, 40);
  p.dies();
  p.change("kind");
  await wait(LONG);
  p.change("title");
  p.focus("kind");
  await wait(20);
  p.down();
  p.back();
  await wait(820);
  assert.deepEqual(p.stored, { ...START, title: MINE.title, kind: MINE.kind }, `posted ${JSON.stringify(p.posts)}`);
});

test("a choice such a line never answered, and somebody else's since: theirs stays", async (t) => {
  const p = page(t, 40);
  p.dies();
  p.change("title");
  p.change("kind");
  await wait(LONG);
  p.stored.kind = "c";
  p.down();
  p.back();
  await wait(820);
  assert.deepEqual(p.stored, { ...START, title: MINE.title, kind: "c" }, `posted ${JSON.stringify(p.posts)}`);
  p.leave();
  p.draw();
  assert.equal(p.shows("kind"), "c");
});
