// A date with a time, or a colour, set while the line was down
// (task-39a0fec32d005c71). Its hidden input is put back by its own hook
// (bp-datetime-field.js, `BarkparkColorField`), so the page went on showing
// mine, but it was stored only because the title's post carried the whole form.
// The title is sent alone now (bp-rejoin-words.js): the date was lost, and
// nothing said so.
//
// It is sent alone. Did somebody else set another one meanwhile, theirs stays
// and mine is told (`_bp_told`). So is one in a row, which its hook does not
// keep.
//
// The shipped LiveView, its delays and its own patches, both hooks and the
// markup of the desk and of the classic view (`desk_datetime.ex`,
// `field_inputs.ex`, `composite_field.ex`).
//
// Run: node ../paper-editor-host-tests/__desk_rejoin_words_instant.test.mjs
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { JSDOM } from "./jsdom.mjs";

const read = (path) => readFileSync(new URL(path, import.meta.url), "utf8");
const ASSETS = "../../priv/static/assets/";
const scripts = ["phoenix.js", "phoenix_live_view.js", "bp-datetime-field.js"].map((name) => read(ASSETS + name));
scripts.push(read(process.env.REJOIN_WORDS || ASSETS + "bp-rejoin-words.js"));
const layout = read("../../lib/barkpark_web/layouts/root.html.heex");
const callback = layout.match(/onBeforeElUpdated: (\(fromEl, toEl\) => \{[\s\S]*?\n        \}),/);
assert.ok(callback, "the layout defines the LiveSocket patch callback");
const colorHook = layout.match(/Hooks\.BarkparkColorField = (\{[\s\S]*?\n    \});/);
assert.ok(colorHook, "the layout defines the colour field's hook");

const START = {
  title: "Title",
  count: "5",
  at: "2026-10-03T08:30:00Z",
  color: "#111111",
  row: "2026-10-04T08:30:00Z",
  objcolor: "#333333",
  rowcolor: "#444444",
};
const NAMES = {
  title: "doc[title]",
  count: "doc[count]",
  at: "doc[at]",
  color: "doc[color]",
  row: "doc[rows][0].at",
  objcolor: "doc[brand].color",
  rowcolor: "doc[rows][0].color",
};
const wait = (ms) => new Promise((done) => setTimeout(done, ms));
const same = (stored, local) => new Date(stored).getTime() === new Date(local).getTime();
const LOCAL = "2026-12-31T18:00";
const BOX = { desk: "2026-12-31 18:00", classic: LOCAL };
const COLOR = "#22aa44";

function page(t, view_) {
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
  const hidden = (name, mark) =>
    `<input type="hidden" name="${NAMES[name]}" value="${stored[name]}" ${mark} phx-debounce="300">`;
  // In an object or a row a colour is one plain box, with no hook.
  const plainColor = (name) =>
    `<input type="color" id="f-${name}" name="${NAMES[name]}" value="${stored[name]}" phx-debounce="300">`;
  const box = view_ === "desk"
    ? `<div id="dt-pick" phx-update="ignore"><input type="text" id="f-at" data-datetime-text></div>`
    : `<span id="dt-pick" phx-update="ignore"><input type="datetime-local" id="f-at"></span>`;
  const render = () =>
    `<form id="editor-form" phx-auto-recover="ignore" phx-change="autosave" phx-value-_bp_doc="d1" data-bp-words='["doc[title]"]'>` +
    `<input type="hidden" name="_bp_seen" id="bp-seen-d1" value="{}" phx-update="ignore">` +
    `<input type="text" id="f-title" name="doc[title]" value="${stored.title}" phx-debounce="300">` +
    `<input type="text" id="f-count" name="doc[count]" value="${stored.count}" phx-debounce="500">` +
    `<div id="dt-wrap" phx-hook="BarkparkDatetimeField" class="bp-datetime-field" data-value="${stored.at}" data-doc="d1" data-strings="{}">` +
    hidden("at", "data-datetime-value") + box + `</div>` +
    `<div id="color-wrap" phx-hook="BarkparkColorField" data-value="${stored.color}" data-doc="d1">` +
    hidden("color", "data-color-value") + `<input id="f-color" type="color" value="${stored.color}"></div>` +
    // In a row it does not name its document.
    `<input type="hidden" name="doc[rows][0]._key" value="r1">` +
    `<span id="row-dt" phx-hook="BarkparkDatetimeField" class="bp-datetime-field" data-value="${stored.row}">` +
    hidden("row", "data-datetime-value") +
    `<span id="row-pick" phx-update="ignore"><input type="datetime-local" id="f-row"></span></span>` +
    plainColor("objcolor") + plainColor("rowcolor") +
    `</form><button id="elsewhere">x</button>`;

  const socket = new window.LiveView.LiveSocket("/live", window.Phoenix.Socket, {
    hooks: {
      BarkparkDatetimeField: window.BarkparkDatetimeFieldHook,
      BarkparkColorField: window.eval(`(${colorHook[1]})`),
    },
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
      for (const [name, key] of tell ? [] : Object.entries(NAMES)) {
        if (params.has(key) && (!only || key === target)) stored[name] = params.get(key);
      }
      callbacks.ok({ diff: { 0: render() } });
    }, 40);
    const push = { receive: (status, fn) => ((callbacks[status] = fn), push) };
    return push;
  };

  const event = (name, kind) =>
    window.dispatchEvent(new window.CustomEvent(`phx:page-loading-${name}`, { detail: { kind, to: "http://localhost/" } }));
  const el = (name) => window.document.getElementById(`f-${name}`);
  const values = { title: "Title offline", count: "57", at: BOX[view_], color: COLOR, row: LOCAL, objcolor: COLOR, rowcolor: COLOR };
  return {
    stored,
    posts,
    tells,
    // What the form would post of it.
    holds: (name) => window.document.querySelector(`[name="${NAMES[name]}"]`).value,
    // What the person sees in the box, and how it shows a value.
    box: (name) => el(name).value.replace("T", " "),
    shown: (name, value) => (name === "color" ? value : window.BarkparkDatetime.toText(value)),
    dies() {
      silent = true;
    },
    down() {
      up = silent = false;
      event("start", "error");
    },
    change(name) {
      el(name).focus();
      el(name).value = values[name];
      el(name).dispatchEvent(new window.Event("input", { bubbles: true }));
      if (name === "title" || name === "count") return;
      el(name).dispatchEvent(new window.Event("change", { bubbles: true }));
      // The desk's text box is read on Enter.
      if (name === "at" && view_ === "desk")
        el(name).dispatchEvent(new window.KeyboardEvent("keydown", { key: "Enter", bubbles: true, cancelable: true }));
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

const isMine = (name, value) => (name === "color" ? value === COLOR : same(value, LOCAL));

for (const view of ["desk", "classic"]) {
  for (const name of ["at", "color"]) {
    for (const beside of [[], ["title"], ["count"]]) {
      for (const order of beside.length ? [[...beside, name], [name, ...beside]] : [[name]]) {
        for (const left of [false, true]) {
          test(`${view}: ${order.join(", then ")}, ${left ? "left" : "the focus in the last one"}: stored, and stays`, async (t) => {
            const p = page(t, view);
            p.down();
            order.forEach((one) => p.change(one));
            if (left) p.leave();
            await wait(400);
            p.back();
            await wait(900);
            const said = `posted ${JSON.stringify(p.posts)}`;
            assert.ok(isMine(name, p.stored[name]), `${p.stored[name]} is stored, ${said}`);
            for (const one of beside) assert.notEqual(p.stored[one], START[one], said);
            p.leave();
            p.draw();
            assert.ok(isMine(name, p.holds(name)), `the page holds ${p.holds(name)}`);
            assert.deepEqual([...p.posts].sort(), order.map((one) => [NAMES[one], true]).sort(), "each is sent once, alone");
            assert.deepEqual(p.tells, []);
          });
        }
      }
    }

    test(`${view}: somebody else set another ${name} meanwhile: theirs stays, nothing is sent of mine, and it is told`, async (t) => {
      const p = page(t, view);
      p.down();
      p.change("title");
      p.change(name);
      const theirs = name === "color" ? "#abcdef" : "2027-01-01T10:00:00Z";
      p.stored[name] = theirs;
      await wait(400);
      p.back();
      await wait(900);
      assert.equal(p.stored[name], theirs);
      assert.equal(p.holds(name), theirs);
      assert.deepEqual(p.posts, [["doc[title]", true]]);
      assert.deepEqual(p.tells, [{ name: NAMES[name], mine: name === "color" ? COLOR : "2026-12-31 18:00" }]);
      // The focus is still in the box.
      assert.equal(p.box(name), p.shown(name, theirs), "the box shows what is stored");
      p.change(name);
      await wait(500);
      assert.ok(isMine(name, p.stored[name]), `chosen again, ${p.stored[name]} is stored`);
    });

    test(`${view}: ${name} on a line that had died unnoticed: stored; not over somebody else's`, async (t) => {
      for (const theirs of [null, name === "color" ? "#abcdef" : "2027-01-01T10:00:00Z"]) {
        const p = page(t, view);
        p.dies();
        p.change(name);
        await wait(1700);
        if (theirs) p.stored[name] = theirs;
        p.down();
        p.back();
        await wait(900);
        if (theirs) assert.equal(p.stored[name], theirs);
        else assert.ok(isMine(name, p.stored[name]), `${p.stored[name]} is stored`);
        assert.equal(p.tells.length, theirs ? 1 : 0);
      }
    });
  }

  for (const left of [true, false]) {
    test(`${view}: a date with a time in a row, ${left ? "left" : "the focus still in it"}: not sent, told, and saved when chosen again`, async (t) => {
      const p = page(t, view);
      p.down();
      p.change("title");
      p.change("row");
      if (left) p.leave();
      await wait(400);
      p.back();
      await wait(900);
      assert.deepEqual(p.stored, { ...START, title: "Title offline" });
      assert.equal(p.holds("row"), START.row);
      assert.equal(p.box("row"), p.shown("row", START.row), "the box shows what is stored");
      assert.deepEqual(p.posts, [["doc[title]", true]]);
      assert.deepEqual(p.tells, [{ name: NAMES.row, mine: "2026-12-31 18:00" }]);
      p.change("row");
      await wait(500);
      assert.ok(isMine("row", p.stored.row), `chosen again, ${p.stored.row} is stored`);
    });

    for (const name of ["objcolor", "rowcolor"]) {
      test(`${view}: a colour in ${name === "objcolor" ? "an object" : "a row"}, ${left ? "left" : "the focus still in it"}: not sent, told, and saved when chosen again`, async (t) => {
        const p = page(t, view);
        p.down();
        p.change("title");
        p.change(name);
        if (left) p.leave();
        await wait(400);
        p.back();
        await wait(900);
        assert.deepEqual(p.stored, { ...START, title: "Title offline" });
        assert.equal(p.box(name), START[name], "the box shows what is stored");
        assert.deepEqual(p.posts, [["doc[title]", true]]);
        assert.deepEqual(p.tells, [{ name: NAMES[name], mine: COLOR }]);
        p.change(name);
        await wait(500);
        assert.equal(p.stored[name], COLOR, "chosen again, it is stored");
      });
    }
  }
}
