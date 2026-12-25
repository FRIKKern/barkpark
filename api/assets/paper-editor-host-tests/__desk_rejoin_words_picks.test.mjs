// A reference or a picture picked, or a switch turned, while the line was down
// is not saved, and the field says so, as a choice in a list is
// (task-f52ddf06af07cceb). The page went on showing the pick, which no patch
// draws again (`phx-update="ignore"`), and nobody was told that it was not
// stored. Beside a title it was sent, and written over somebody else's.
//
// So is a language's rich text at the top. What was written is told in full, for
// the field shows the stored text.
//
// The shipped LiveView, its delays and its own patches, with the wrappers of
// `field_inputs.ex` and `composite_field.ex`. The widgets are stand-ins that show
// their value; the pick is what the field bridge does with theirs: the hidden
// input's value, and an `input` event. `__desk_rejoin_words` runs this file.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { JSDOM } from "./jsdom.mjs";

const read = (path) => readFileSync(new URL(path, import.meta.url), "utf8");
const ASSETS = "../../priv/static/assets/";
const scripts = ["phoenix.js", "phoenix_live_view.js", "bp-pending-switch.js"].map((name) => read(ASSETS + name));
scripts.push(read(process.env.REJOIN_WORDS || ASSETS + "bp-rejoin-words.js"));
const layout = read("../../lib/barkpark_web/layouts/root.html.heex");
const callback = layout.match(/onBeforeElUpdated: (\(fromEl, toEl\) => \{[\s\S]*?\n        \}),/);
assert.ok(callback, "the layout defines the LiveSocket patch callback");

const image = (id) => JSON.stringify({ alt: "", assetId: id });
const LONG = "word ".repeat(100).trim();
const START = { title: "Title", ref: "p1", image: image("i1"), on: "false", row: "r1", blurb: "<p>First</p>" };
const MINE = { title: "Title offline", ref: "p2", image: image("i2"), row: "r2", blurb: `<p>First</p><p>${LONG}</p>` };
const THEIRS = { ref: "p3", image: image("i3"), on: "true", row: "r3", blurb: "<p>Theirs</p>" };
const NAMES = {
  title: "doc[title]",
  ref: "doc[ref]",
  image: "doc[image]",
  on: "doc[on]",
  row: "doc[rows][0].ref",
  blurb: "doc[blurb].en",
};
const WIDGETS = {
  ref: "bp-reference-picker",
  image: "bp-media-picker",
  row: "bp-reference-picker",
  blurb: "bp-rich-text-editor",
};
const wait = (ms) => new Promise((done) => setTimeout(done, ms));
const quoted = (value) => value.replace(/</g, "&lt;").replace(/"/g, "&quot;");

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
  for (const script of scripts) window.eval(script);

  const stored = { ...START };
  // One in a row is drawn under an id that has its value.
  const widget = (name) =>
    `<div id="wrap-${name}${name === "row" ? `-${stored.row}` : ""}" phx-update="ignore">` +
    `<input type="hidden" id="hidden-${name}" name="${NAMES[name]}" value="${quoted(stored[name])}" phx-debounce="500">` +
    `<input type="hidden" name="_bp_drawn[${name}]" value="${quoted(stored[name])}">` +
    `<${WIDGETS[name]} value="${quoted(stored[name])}">${quoted(stored[name])}</${WIDGETS[name]}></div>`;
  const on = () =>
    `<label class="form-switch"><input type="hidden" name="doc[on]" value="false">` +
    `<input id="f-on" type="checkbox" name="doc[on]" value="true"${stored.on === "true" ? " checked" : ""} phx-debounce="100" data-switch-value="${stored.on}" data-switch-doc="d1">` +
    `<span class="form-switch-state"><span class="form-switch-state-off">Off</span><span class="form-switch-state-on">On</span></span></label>`;
  const render = () =>
    `<form id="editor-form" phx-auto-recover="ignore" phx-change="autosave" phx-value-_bp_doc="d1" data-bp-words='["doc[title]"]'>` +
    `<input type="hidden" name="_bp_seen" id="bp-seen-d1" value="{}" phx-update="ignore">` +
    `<input type="text" id="f-title" name="doc[title]" value="${stored.title}" phx-debounce="300">` +
    widget("ref") + widget("image") + widget("blurb") + on() +
    `<input type="hidden" name="doc[rows][0]._key" value="k1">` + widget("row") +
    `</form><button id="elsewhere">x</button>`;

  const socket = new window.LiveView.LiveSocket("/live", window.Phoenix.Socket, {
    dom: { onBeforeElUpdated: window.eval(`(${callback[1]})`) },
  });
  window.BarkparkTrackSwitchDebounce(socket);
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
      for (const [name, key] of tell ? [] : Object.entries(NAMES)) {
        if (params.has(key) && (!only || key === target)) stored[name] = params.getAll(key).at(-1);
      }
      callbacks.ok({ diff: { 0: render() } });
    }, 40);
    const push = { receive: (status, fn) => ((callbacks[status] = fn), push) };
    return push;
  };

  const event = (name, kind) =>
    window.dispatchEvent(new window.CustomEvent(`phx:page-loading-${name}`, { detail: { kind, to: "http://localhost/" } }));
  const $ = (id) => window.document.getElementById(id);
  return {
    stored,
    posts,
    tells,
    // What the widget shows, and what the form would post of it.
    shows: (name) => {
      if (name === "on") return [String($("f-on").checked), String($("f-on").checked)];
      const hidden = $(`hidden-${name}`);
      return [hidden.parentNode.querySelector(WIDGETS[name]).textContent, hidden.value];
    },
    dies() {
      silent = true;
    },
    down() {
      up = silent = false;
      event("start", "error");
    },
    change(name) {
      if (name === "on") return $("f-on").click();
      const el = $(name === "title" ? "f-title" : `hidden-${name}`);
      if (name === "title") el.focus();
      else el.parentNode.querySelector(WIDGETS[name]).textContent = MINE[name];
      el.value = MINE[name];
      el.dispatchEvent(new window.Event("input", { bubbles: true }));
    },
    // Through LiveView's own rejoin.
    back() {
      up = true;
      view.joinCount = 2;
      join();
      event("stop", "initial");
    },
  };
}

const SAID = { on: { mine: "On" }, blurb: { mine: `First ${LONG}`, wrote: true } };
const told = (name) => ({ name: NAMES[name], ...SAID[name] });
const PICKS = ["ref", "image", "row", "on", "blurb"];

for (const name of PICKS) {
  for (const order of [[name], ["title", name], [name, "title"]]) {
    for (const theirs of [false, true]) {
      // A switch has no third value: theirs is mine then.
      if (theirs && name === "on") continue;
      test(`${order.join(", then ")}${theirs ? ", and theirs meanwhile" : ""}: the pick is not sent, the field shows what is stored, and it is told`, async (t) => {
        const p = page(t);
        p.down();
        order.forEach((one) => p.change(one));
        await wait(600);
        const is = theirs ? THEIRS[name] : START[name];
        p.stored[name] = is;
        p.back();
        await wait(800);
        const said = `posted ${JSON.stringify(p.posts)}`;
        const beside = order.length > 1;
        assert.deepEqual(p.stored, { ...START, title: beside ? MINE.title : START.title, [name]: is }, said);
        assert.deepEqual(p.shows(name), [is, is], "drawn as stored");
        assert.deepEqual(p.posts, beside ? [["doc[title]", true]] : [], "only the words are sent");
        assert.deepEqual(p.tells, [told(name)]);
      });
    }
  }

  test(`${name}: the line is back before its own delay is over: not posted then either`, async (t) => {
    const p = page(t);
    p.down();
    p.change(name);
    await wait(20);
    p.back();
    await wait(900);
    assert.deepEqual([p.posts, p.tells, p.stored], [[], [told(name)], START]);
    assert.deepEqual(p.shows(name), [START[name], START[name]]);
  });

  test(`${name}, posted on a line that had died unnoticed: told`, async (t) => {
    const p = page(t);
    p.dies();
    p.change(name);
    await wait(1700);
    p.down();
    p.back();
    await wait(300);
    assert.deepEqual([p.posts, p.tells, p.stored], [[], [told(name)], START]);
    assert.deepEqual(p.shows(name), [START[name], START[name]]);
  });

  test(`${name}, saved before the line went: nothing to tell`, async (t) => {
    const p = page(t);
    p.change(name);
    await wait(800);
    const saved = { ...p.stored };
    assert.notEqual(saved[name], START[name], "it was saved");
    p.down();
    p.back();
    await wait(300);
    assert.deepEqual([p.tells, p.stored], [[], saved]);
    assert.deepEqual(p.shows(name), [saved[name], saved[name]]);
  });
}

// The server writes a picture's object in an order of its own.
test("somebody else picked the same: nothing to tell", async (t) => {
  const p = page(t);
  p.down();
  PICKS.forEach((name) => p.change(name));
  await wait(600);
  Object.assign(p.stored, { ref: MINE.ref, image: JSON.stringify({ assetId: "i2", alt: "" }), row: MINE.row, on: "true", blurb: MINE.blurb });
  p.back();
  await wait(300);
  assert.deepEqual([p.posts, p.tells], [[], []]);
});
