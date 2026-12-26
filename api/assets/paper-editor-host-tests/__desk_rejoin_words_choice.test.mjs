// A choice made in a list while the line was down is not saved, and the field
// says so (decided 25 December 2026, task-f52ddf06af07cceb). The page shows the
// stored choice, also in a drop-down that still has the focus, which LiveView
// leaves showing mine. The choice is never posted, neither alone nor beside a
// title or a number; what had been chosen is told in one post that writes
// nothing (`_bp_told`, bp-rejoin-words.js). Nobody else's choice is written over.
//
// Before that a choice beside a title was stored.
//
// The shipped LiveView, its delays and its own patches, against a server that
// stores what it is posted and answers after a while.
//
// Run: node ../paper-editor-host-tests/__desk_rejoin_words_choice.test.mjs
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
const START = { title: "Title", count: "5", kind: "a", size: "s", tone: "x", tags: "", code: "A1" };
const MINE = { title: "Title offline", count: "57", kind: "b", size: "m", tone: "y", code: "B2" };
const OPTIONS = { kind: ["a", "b", "c"], size: ["s", "m"] };
const told = (name, mine) => ({ name: `doc[${name}]`, mine });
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
    OPTIONS[name].map((v) => `<option value="${v}"${v === stored[name] ? " selected" : ""}>Kind ${v}</option>`).join("") +
    `</select>`;
  // Radio buttons, tick boxes and a code with suggestions are lists too.
  const others = () =>
    ["x", "y", "z"].map((v) =>
      `<label><input type="radio" id="f-tone-${v}" name="doc[tone]" value="${v}"${v === stored.tone ? " checked" : ""} phx-debounce="100"><span>Tone ${v}</span></label>`).join("") +
    `<label><input type="checkbox" id="f-tags" name="doc[tags][]" value="t1"${stored.tags ? " checked" : ""}><span>T1</span></label>` +
    `<input type="text" id="f-code" name="doc[code]" value="${stored.code}" data-codelist-combobox="true">`;
  const render = () =>
    `<form id="editor-form" phx-auto-recover="ignore" phx-change="autosave" phx-value-_bp_doc="d1" data-bp-words='["doc[title]"]'>` +
    `<input type="hidden" name="_bp_seen" id="bp-seen-d1" value="{}" phx-update="ignore">` +
    text("title", 300) + text("count", 500) + select("kind") + select("size") + others() +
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
    // A server from before the message reads the post as a change of no field, and
    // writes nothing: it is marked as one field's too.
    if (tell) tells.push(...JSON.parse(tell).map((line) => (only ? line : { ...line, whole: true })));
    else posts.push([target, only]);
    const callbacks = {};
    setTimeout(() => {
      for (const name of tell ? [] : Object.keys(stored)) {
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
    tells,
    shows: (name) => el(name).value,
    ticked: (name) => el(name).checked,
    click: (name) => (el(name).focus(), el(name).click()),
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
    test(`${name}, then a choice, answered after ${answersAfter} ms: the choice is told, not stored`, async (t) => {
      const p = page(t, answersAfter);
      p.down();
      p.change(name);
      p.change("kind");
      await wait(GONE);
      p.back();
      await wait(answersAfter * 3 + 700);
      const said = `posted ${JSON.stringify(p.posts)}`;
      assert.deepEqual(p.stored, { ...START, [name]: MINE[name] }, said);
      assert.equal(p.shows("kind"), START.kind, "the field shows what is stored, with the focus in it");
      assert.deepEqual(p.tells, [told("kind", "Kind b")]);
      p.leave();
      p.draw();
      assert.deepEqual([p.shows(name), p.shows("kind")], [MINE[name], START.kind], said);
      assert.deepEqual(p.posts, [[`doc[${name}]`, true]], "only the words are sent, once and alone");
    });
  }
}

for (const left of [false, true]) {
  test(`a choice alone, ${left ? "left" : "the focus still in it"}: told, never posted`, async (t) => {
    const p = page(t, 40);
    p.down();
    p.change("kind");
    if (left) p.leave();
    await wait(GONE);
    p.back();
    await wait(820);
    assert.deepEqual([p.posts, p.tells], [[], [told("kind", "Kind b")]]);
    assert.deepEqual(p.stored, START);
    assert.equal(p.shows("kind"), START.kind);
  });
}

test("the line is back before the choice's own delay is over: it is not posted then either", async (t) => {
  const p = page(t, 40);
  p.down();
  p.change("title");
  p.change("kind");
  await wait(20);
  p.back();
  await wait(820);
  assert.deepEqual([p.posts, p.tells], [[["doc[title]", true]], [told("kind", "Kind b")]]);
  assert.deepEqual(p.stored, { ...START, title: MINE.title });
});

test("chosen in the moment before the line went, its post never left: told", async (t) => {
  const p = page(t, 40);
  p.change("kind");
  p.down();
  await wait(GONE);
  p.back();
  await wait(820);
  assert.deepEqual([p.posts, p.tells, p.shows("kind")], [[], [told("kind", "Kind b")], START.kind]);
});

test("somebody else chose in it meanwhile: theirs stays stored and is shown", async (t) => {
  const p = page(t, 40);
  p.down();
  p.change("title");
  p.change("kind");
  p.stored.kind = "c";
  await wait(GONE);
  p.back();
  await wait(820);
  assert.deepEqual(p.stored, { ...START, title: MINE.title, kind: "c" }, `posted ${JSON.stringify(p.posts)}`);
  assert.equal(p.shows("kind"), "c");
  assert.deepEqual(p.tells, [told("kind", "Kind b")]);
});

test("two choices, one of them left: both are told, neither is sent", async (t) => {
  const p = page(t, 40);
  p.down();
  p.change("title");
  p.change("size");
  p.change("kind");
  await wait(GONE);
  p.back();
  await wait(820);
  assert.deepEqual(p.posts, [["doc[title]", true]]);
  assert.deepEqual(p.stored, { ...START, title: MINE.title });
  assert.deepEqual([p.shows("size"), p.shows("kind")], [START.size, START.kind]);
  assert.deepEqual(p.tells, [told("size", "Kind m"), told("kind", "Kind b")]);
});

test("chosen back to what was stored, or somebody else chose the same: nothing to tell", async (t) => {
  const p = page(t, 40);
  p.down();
  p.change("title");
  p.change("kind");
  p.change("kind", START.kind);
  p.change("size");
  p.stored.size = MINE.size;
  await wait(GONE);
  p.back();
  await wait(820);
  assert.deepEqual(p.stored, { ...START, title: MINE.title, size: MINE.size });
  assert.deepEqual([p.shows("kind"), p.shows("size")], [START.kind, MINE.size]);
  assert.deepEqual(p.tells, []);
});

test("radio buttons, a tick in a list and a code with suggestions: told, not sent, drawn as stored", async (t) => {
  const p = page(t, 40);
  p.down();
  p.change("title");
  // Chosen twice: the last one is told.
  p.click("tone-z");
  p.click("tone-y");
  p.click("tags");
  p.change("code");
  await wait(GONE);
  p.back();
  await wait(820);
  assert.deepEqual(p.posts, [["doc[title]", true]]);
  assert.deepEqual(p.stored, { ...START, title: MINE.title });
  assert.deepEqual([p.ticked("tone-x"), p.ticked("tone-y"), p.ticked("tone-z")], [true, false, false]);
  assert.deepEqual([p.ticked("tags"), p.shows("code")], [false, START.code]);
  // A tick has no words of its own.
  assert.deepEqual(p.tells, [told("tone", "Tone y"), { name: "doc[tags][]" }, told("code", MINE.code)]);
});

// Longer than `RECENT_MS`: the choice is remembered for its post, which got no answer.
const LONG = 1700;

test("both posted on a line that had died unnoticed: the title is stored, the choice told", async (t) => {
  const p = page(t, 40);
  p.dies();
  p.change("title");
  p.change("kind");
  await wait(LONG);
  p.down();
  p.back();
  await wait(820);
  assert.deepEqual(p.stored, { ...START, title: MINE.title }, `posted ${JSON.stringify(p.posts)}`);
  assert.deepEqual([p.shows("kind"), p.tells], [START.kind, [told("kind", "Kind b")]]);
});

test("a choice such a line never answered, a title after it, and back in the drop-down: the same", async (t) => {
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
  assert.deepEqual(p.stored, { ...START, title: MINE.title }, `posted ${JSON.stringify(p.posts)}`);
  assert.deepEqual([p.shows("kind"), p.tells], [START.kind, [told("kind", "Kind b")]]);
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
  assert.deepEqual(p.tells, [told("kind", "Kind b")]);
});

test("a number such a line never answered, a title after it, and back in the number: both are stored", async (t) => {
  const p = page(t, 40);
  p.dies();
  p.change("count");
  // Its delay is 500 ms.
  await wait(LONG + 200);
  p.change("title");
  p.focus("count");
  await wait(20);
  p.down();
  p.back();
  await wait(820);
  assert.deepEqual(p.stored, { ...START, title: MINE.title, count: MINE.count }, `posted ${JSON.stringify(p.posts)}`);
  assert.deepEqual(p.tells, []);
});

test("the same, and somebody else's number since: theirs stays, mine is told", async (t) => {
  const p = page(t, 40);
  p.dies();
  p.change("count");
  await wait(LONG + 200);
  p.stored.count = "8";
  p.down();
  p.back();
  await wait(820);
  assert.deepEqual([p.stored, p.posts], [{ ...START, count: "8" }, []]);
  assert.deepEqual([p.shows("count"), p.tells], ["8", [told("count", MINE.count)]]);
});
