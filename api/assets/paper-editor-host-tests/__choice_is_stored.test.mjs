// __choice_is_stored.test.mjs: what a person chooses is what the page posts, also
// when the answer to an earlier save is drawn just after the choice.
//
// The page's own phoenix.js and LiveView, and the guards of the layout. The waits
// (`phx-debounce`) are read from the templates that draw the fields. No browser.
//
// Run: node --test ../paper-editor-host-tests/__choice_is_stored.test.mjs
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { JSDOM, VirtualConsole } from "./jsdom.mjs";

const read = (path) => readFileSync(new URL(path, import.meta.url), "utf8");
const asset = (name) => read(`../../priv/static/assets/${name}`);
const template = read("../../lib/barkpark_web/components/field_inputs.ex");
const layout = read("../../lib/barkpark_web/layouts/root.html.heex");
const patchHook = layout.match(/onBeforeElUpdated: (\(fromEl, toEl\) => \{[\s\S]*?\n        \}),/)[1];
const rest = (ms) => new Promise((done) => setTimeout(done, ms));

// The wait of the control that `start` begins, as its template has it.
function waits(start) {
  const [tag] = template.match(new RegExp(`${start}[^\\n]*`)) || assert.fail(`not drawn: ${start}`);
  return (tag.match(/phx-debounce="[^"]*"/) || [""])[0];
}

const fields = {
  radio: {
    old: "a", pick: "b", third: "c",
    draw: (v) => ["a", "b", "c"].map((o) => `<input type="radio" name="doc[pick]" value="${o}"${o === v ? " checked" : ""} ${waits('<input type="radio" name=\\{"doc\\[')}>`).join(""),
    el: (d, v) => d.querySelector(`[name="doc[pick]"][value="${v}"]`),
    choose: (el) => el.click(),
  },
  menu: {
    old: "a", pick: "b", third: "c",
    // The placeholder is there until something is stored.
    draw: (v) => `<select name="doc[pick]" ${waits('<select :if=\\{not @radio\\}')}>${v ? "" : '<option value="" selected>Select…</option>'}${["a", "b", "c"].map((o) => `<option value="${o}"${o === v ? " selected" : ""}>${o}</option>`).join("")}</select>`,
    el: (d) => d.querySelector('[name="doc[pick]"]'),
    choose: set,
  },
  switch: {
    old: "false", pick: "true", third: "false",
    draw: (v) => `<input type="hidden" name="doc[pick]" value="false"><input type="checkbox" name="doc[pick]" value="true"${v === "true" ? " checked" : ""} data-switch-value="${v}" data-switch-doc="d1" ${waits('<input id=\\{field_id\\(@id_prefix, @n\\)\\} type="checkbox"')}>`,
    el: (d) => d.querySelector('[type="checkbox"]'),
    choose: (el) => el.click(),
  },
  date: {
    old: "2026-01-01", pick: "2026-02-02", third: "2026-03-03",
    draw: (v) => `<input type="date" name="doc[pick]" value="${v}" ${waits('<input id=\\{field_id\\(@id_prefix, @n\\)\\} type="date"')}>`,
    el: (d) => d.querySelector('[name="doc[pick]"]'),
    choose: set,
  },
};

function set(el, value) {
  el.value = value;
  for (const type of ["input", "change"]) el.dispatchEvent(new el.ownerDocument.defaultView.Event(type, { bubbles: true }));
}

// What a script does and a person does not: a menu or a date is used with the focus
// in it. Without it, LiveView draws over a choice that waits.
const scriptOnly = ["menu", "date"];

function page(t, field, stored = field.old) {
  const { window } = new JSDOM('<div id="root" data-phx-session="session"></div>', {
    runScripts: "outside-only", url: "http://localhost/", virtualConsole: new VirtualConsole(), pretendToBeVisual: true,
  });
  t.after(() => window.close());
  window.CSS = { escape: (value) => value };
  for (const name of ["phoenix.js", "phoenix_live_view.js", "bp-pending-switch.js"]) window.eval(asset(name));
  const socket = new window.LiveView.LiveSocket("/live", window.Phoenix.Socket, {
    dom: { onBeforeElUpdated: window.eval(`(${patchHook})`) },
  });
  window.BarkparkTrackSwitchDebounce(socket);
  const view = socket.newRootView(window.document.getElementById("root"));
  const store = { title: "T", pick: stored };
  const draw = () => `<form id="editor-form" phx-change="autosave" phx-auto-recover="ignore">
    <input type="text" name="doc[title]" value="${store.title}" phx-debounce="500">${field.draw(store.pick)}</form>`;
  view.onJoin({ rendered: { s: ["", ""], 0: draw() }, liveview_version: socket.version() });
  view.channel.canPush = () => true;
  socket.bindForms();
  const posts = [];
  view.channel.push = (_kind, payload) => {
    const values = new URLSearchParams(payload.value);
    const sent = { title: values.get("doc[title]"), pick: values.getAll("doc[pick]").at(-1) };
    const on = {};
    posts.push({
      ...sent,
      // The server stores what came, and draws it.
      answer: () => {
        Object.assign(store, sent);
        on.ok({ diff: { 0: draw() } });
      },
    });
    const push = { receive: (status, callback) => ((on[status] = callback), push) };
    return push;
  };
  const document = window.document;
  const word = () => {
    const title = document.querySelector('[name="doc[title]"]');
    title.focus();
    title.value = "Tx";
    title.dispatchEvent(new window.Event("input", { bubbles: true }));
    title.blur(); // the click on the choice takes the focus: the word goes out
    assert.equal(posts.length, 1);
  };
  return {
    posts, store, word,
    choose: (value, focus) => {
      const el = field.el(document, value);
      if (focus) el.focus();
      field.choose(el, value);
    },
    theirs: (pick) => {
      store.pick = pick;
      view.update({ 0: draw() }, []);
    },
    shown: () => new URLSearchParams(new window.FormData(document.getElementById("editor-form"))).getAll("doc[pick]").at(-1),
    async settle() {
      for (let i = 0; i < 3; i++) {
        await rest(350);
        for (const post of posts.splice(0)) post.answer();
      }
    },
  };
}

for (const [name, field] of Object.entries(fields))
  // Safari gives a radio and a tick no focus when they are clicked.
  for (const focus of [true, false]) {
    const how = `${name}, ${focus ? "with" : "without"} the focus`;
    const skip = !focus && scriptOnly.includes(name) && "a person has the focus there";

    test(`${how}: chosen right after a word, whose answer is drawn at once`, { skip }, async (t) => {
      const p = page(t, field);
      p.word();
      p.choose(field.pick, focus);
      p.posts.shift().answer();
      assert.equal(p.shown(), field.pick, "the page shows the choice");
      await p.settle();
      assert.deepEqual(p.store, { title: "Tx", pick: field.pick });
      assert.equal(p.shown(), field.pick);
    });

    test(`${how}: chosen again before the first choice is answered`, { skip }, async (t) => {
      const p = page(t, field);
      p.choose(field.pick, focus);
      await rest(320);
      const [first] = p.posts.splice(0);
      p.choose(field.third, focus);
      first.answer();
      await p.settle();
      assert.equal(p.store.pick, field.third);
      assert.equal(p.shown(), field.third);
    });

    // LiveView leaves a menu and a date that have the focus as they are.
    const kept = scriptOnly.includes(name) && "with the focus in it, it is not drawn";
    test(`${how}: another editor's choice is drawn when nothing is waiting`, { skip: skip || kept }, async (t) => {
      const p = page(t, field);
      p.choose(field.pick, focus);
      await p.settle();
      p.theirs(field.old);
      assert.equal(p.shown(), field.old);
    });
  }

// The first save takes the placeholder out. The menu has another number of options
// then, and LiveView draws it, also with the focus in it. So it waits.
test("an empty menu: two steps with the arrow keys, 100 ms apart, are one save", async (t) => {
  const p = page(t, fields.menu, "");
  p.choose("b", true);
  await rest(100);
  p.choose("c", true);
  await rest(320);
  assert.deepEqual(p.posts.map((post) => post.pick), ["c"]);
  while (p.posts.length) p.posts.shift().answer();
  assert.equal(p.shown(), "c");
  p.word();
  await p.settle();
  assert.deepEqual(p.store, { title: "Tx", pick: "c" });
});
