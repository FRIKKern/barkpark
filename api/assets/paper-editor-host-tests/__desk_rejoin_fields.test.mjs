// A number, a date, a slug, a link or an address written while the line was down
// is stored when it is back, with a title written beside it
// (task-39a0fec32d005c71). The title is sent alone first (bp-rejoin-words.js),
// and the server's answer to it draws the form again: before the other field was
// sent, that put its stored value back, and the next post saved it so.
//
// Somebody else changed the title meanwhile: the server puts the two together,
// and what is sent next may not carry the title as it was written here.
//
// The shipped LiveView, its delays and its own patches, against a server that
// stores what it is posted and answers after a while.
//
// Run: node ../paper-editor-host-tests/__desk_rejoin_fields.test.mjs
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

// Each field with its type and its delay in the classic view (`field_inputs.ex`).
const FIELDS = {
  title: ["text", 300, "Title", "Title offline"],
  count: ["text", 500, "5", "57"],
  day: ["date", 300, "2026-01-01", "2026-02-03"],
  slug: ["text", 500, "a-slug", "another-slug"],
  link: ["url", 500, "https://x.example/", "https://y.example/"],
  mail: ["email", 500, "a@x.example", "b@x.example"],
};
const THEIRS = "Theirs: ";
const wait = (ms) => new Promise((done) => setTimeout(done, ms));

function page(t, answersAfter) {
  const { window } = new JSDOM('<div id="root" data-phx-session="session"></div>', {
    runScripts: "outside-only",
    url: "http://localhost/",
    pretendToBeVisual: true,
  });
  t.after(() => window.close());
  window.BarkparkPreviewDay = { day() {} };
  for (const script of [phoenix, liveView, rejoin]) window.eval(script);

  const stored = Object.fromEntries(Object.entries(FIELDS).map(([name, field]) => [name, field[2]]));
  const render = () =>
    `<form id="editor-form" phx-change="autosave" phx-value-_bp_doc="d1" data-bp-words='["doc[title]"]'>` +
    Object.entries(FIELDS).map(([name, [type, delay]]) =>
      `<input type="${type}" id="f-${name}" name="doc[${name}]" value="${stored[name]}" phx-debounce="${delay}">`).join("") +
    `</form><button id="elsewhere">x</button>`;

  const socket = new window.LiveView.LiveSocket("/live", window.Phoenix.Socket, {
    dom: { onBeforeElUpdated: window.eval(`(${callback[1]})`) },
  });
  const view = socket.newRootView(window.document.getElementById("root"));
  view.onJoin({ rendered: { s: ["", ""], 0: render() }, liveview_version: socket.version() });
  let up = true;
  view.channel.canPush = () => up;
  socket.bindForms();

  const posts = [];
  view.channel.push = (_kind, payload) => {
    const params = new URLSearchParams(payload.value);
    const target = payload.meta._target;
    const only = "_bp_only" in payload.meta;
    posts.push([target, only]);
    const callbacks = {};
    setTimeout(() => {
      // Theirs in front of the title, mine at its end, as the server merges
      // them from the title's own post. In another field's post the title counts
      // as written, unless it is alone.
      const title = params.get("doc[title]");
      if (target === "doc[title]" && stored.title.startsWith(THEIRS) && !title.startsWith(THEIRS))
        params.set("doc[title]", THEIRS + title);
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
    down() {
      up = false;
      event("start", "error");
    },
    theirs() {
      stored.title = THEIRS + stored.title;
    },
    type(name) {
      el(name).focus();
      el(name).value = FIELDS[name][3];
      el(name).dispatchEvent(new window.Event("input", { bubbles: true }));
    },
    leave: () => window.document.getElementById("elsewhere").focus(),
    back() {
      up = true;
      view.update({ 0: render() }, []);
      event("stop", "initial");
    },
  };
}

// The answer comes before any field's delay is over, and after all of them.
for (const answersAfter of [40, 700]) {
  for (const name of Object.keys(FIELDS).filter((key) => key !== "title")) {
    for (const order of [["title", name], [name, "title"]]) {
      test(`${order.join(", then ")}, both left, answered after ${answersAfter} ms: both are stored`, async (t) => {
        const p = page(t, answersAfter);
        p.down();
        order.forEach(p.type);
        p.leave();
        await wait(20);
        p.back();
        await wait(answersAfter * 3 + 700);
        const said = `posted ${JSON.stringify(p.posts)}`;
        assert.deepEqual([p.stored.title, p.stored[name]], [FIELDS.title[3], FIELDS[name][3]], said);
        assert.deepEqual([p.shows("title"), p.shows(name)], [FIELDS.title[3], FIELDS[name][3]], said);
        for (const other of Object.keys(FIELDS).filter((key) => !order.includes(key)))
          assert.equal(p.stored[other], FIELDS[other][2]);
      });
    }
  }
}

for (const answersAfter of [40, 700]) {
  for (const name of Object.keys(FIELDS).filter((key) => key !== "title")) {
    test(`title and ${name}, theirs in the title, answered after ${answersAfter} ms: all three are stored`, async (t) => {
      const p = page(t, answersAfter);
      p.down();
      p.type("title");
      p.type(name);
      p.leave();
      p.theirs();
      await wait(20);
      p.back();
      await wait(answersAfter * 3 + 700);
      assert.deepEqual([p.stored.title, p.stored[name]], [THEIRS + FIELDS.title[3], FIELDS[name][3]],
        `posted ${JSON.stringify(p.posts)}`);
      assert.deepEqual(p.posts, [["doc[title]", true], [`doc[${name}]`, true]]);
    });
  }
}
