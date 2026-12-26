// A reference or a picture picked, or a switch turned, while the line was down
// is not saved, and the field says so, as a choice in a list is
// (task-f52ddf06af07cceb). The page went on showing the pick, which no patch
// draws again (`phx-update="ignore"`), and nobody was told that it was not
// stored. Beside a title it was sent, and written over somebody else's.
//
// A language's rich text at the top is words: it is sent, alone, when the server
// still holds the text it was written on. If somebody else has written there, theirs
// stays and is shown, and what was written is told in full. The text is not
// taken from under the caret: it stays until the focus leaves it. The same in an
// object and in a row, which can have moved meanwhile. In a row with no `_key` it is
// always told.
//
// The shipped LiveView, its delays and its own patches, with the wrappers of
// `field_inputs.ex` and `composite_field.ex`. The widgets are stand-ins that show
// their value; the pick is what the field bridge does with theirs: the hidden
// input's value, and an `input` event.
//
// Run: node ../paper-editor-host-tests/__desk_rejoin_words_picks.test.mjs
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { JSDOM } from "./jsdom.mjs";

const read = (path) => readFileSync(new URL(path, import.meta.url), "utf8");
const ASSETS = "../../priv/static/assets/";
const scripts = ["phoenix.js", "phoenix_live_view.js", "bp-pending-switch.js"].map((name) => read(ASSETS + name));
scripts.push(read(process.env.REJOIN_WORDS || ASSETS + "bp-rejoin-words.js"), read(ASSETS + "bp-rt-rename.js"));
const layout = read("../../lib/barkpark_web/layouts/root.html.heex");
const callback = layout.match(/onBeforeElUpdated: (\(fromEl, toEl\) => \{[\s\S]*?\n        \}),/);
assert.ok(callback, "the layout defines the LiveSocket patch callback");

const image = (id) => JSON.stringify({ alt: "", assetId: id });
const LONG = "word ".repeat(100).trim();
const FIRST = "<p>First</p>";
const START = {
  title: "Title", ref: "p1", image: image("i1"), on: "false", row: "r1", item: "s1",
  blurb: FIRST, inner: FIRST, para: FIRST, loose: FIRST,
};
const MINE = { title: "Title offline", ref: "p2", image: image("i2"), row: "r2", item: "s2", blurb: `<p>First</p><p>${LONG}</p>` };
const THEIRS = { ref: "p3", image: image("i3"), on: "true", row: "r3", blurb: "<p>Theirs</p>" };
const NAMES = {
  title: "doc[title]",
  ref: "doc[ref]",
  image: "doc[image]",
  on: "doc[on]",
  row: "doc[rows][0].ref",
  // The first of a list of references in that row.
  item: "doc[rows][0].links[0]",
  blurb: "doc[blurb].en",
  // A language's text in an object, in a row, and in a row that has no key.
  inner: "doc[meta].blurb.en",
  para: "doc[paras][0].blurb.en",
  loose: "doc[loose][0].blurb.en",
};
const WIDGETS = {
  ref: "bp-reference-picker",
  image: "bp-media-picker",
  row: "bp-reference-picker",
  item: "bp-reference-picker",
  blurb: "bp-rich-text-editor",
  inner: "bp-rich-text-editor",
  para: "bp-rich-text-editor",
  loose: "bp-rich-text-editor",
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
  // The `_key` of the row at the reference's place.
  let key = "k1";
  // The `_key` of the row the text `para` is in, and whether somebody else has put
  // another row in front of it.
  let paraKey = "k1";
  let front = false;
  // How many times these texts' editors were drawn anew (`LanguageRows.suffix/2`).
  let mounts = 0;
  const nameOf = (name) => (name === "para" && front ? "doc[paras][1].blurb.en" : NAMES[name]);
  // The document's revision: another one after each save.
  let revision = 0;
  let saved;
  const rev = () => {
    const now = JSON.stringify([key, paraKey, front, stored]);
    if (now !== saved) revision += 1;
    saved = now;
    return revision;
  };
  // One in a row is drawn under an id that has its value. Its input keeps its own id
  // then (`composite_field.ex`), but in a list it is named after the wrapper
  // (`array_field.ex`).
  const wrapId = (name) => `wrap-${name}${name === "row" || name === "item" ? `-${stored[name]}` : ""}`;
  const hiddenId = (name) => (name === "item" ? `${wrapId(name)}-h` : `hidden-${name}`);
  const widget = (name) =>
    `<div id="${wrapId(name)}" phx-update="ignore">` +
    `<input type="hidden" id="${hiddenId(name)}" name="${NAMES[name]}" value="${quoted(stored[name])}" phx-debounce="500">` +
    `<input type="hidden" name="_bp_drawn[${name}]" value="${quoted(stored[name])}">` +
    `<${WIDGETS[name]} tabindex="0" value="${quoted(stored[name])}">${quoted(stored[name])}</${WIDGETS[name]}></div>`;
  // A language's text in an object or a row (`LocalizedTextField.lang_control/1`):
  // its wrapper is named by its row, and says which place that has now.
  const text = (id, name, value) =>
    `<div id="bp-rt-lang-${id}-en-m${mounts}" phx-update="ignore" data-pt-subfield="${name}">` +
    `<input type="hidden" id="bp-rt-hidden-lang-${id}-en" name="${name}" value="${quoted(value)}" phx-debounce="500" data-lang="en">` +
    `<input type="hidden" name="_bp_rt_owner[]" value="${quoted(JSON.stringify([name, null, "", [], "language"]))}">` +
    `<bp-rich-text-editor tabindex="0" value="${quoted(value)}">${quoted(value)}</bp-rich-text-editor></div>`;
  const texts = () =>
    text("inner", NAMES.inner, stored.inner) + text("loose", NAMES.loose, stored.loose) +
    [...(front ? [["k0", "<p>Zero</p>"]] : []), [paraKey, stored.para]].map(([k, value], i) =>
      `<input type="hidden" id="key-${k}" name="doc[paras][${i}]._key" value="${k}">` +
      text(`para-${k}`, `doc[paras][${i}].blurb.en`, value)).join("");
  const on = () =>
    `<label class="form-switch"><input type="hidden" name="doc[on]" value="false">` +
    `<input id="f-on" type="checkbox" name="doc[on]" value="true"${stored.on === "true" ? " checked" : ""} phx-debounce="100" data-switch-value="${stored.on}" data-switch-doc="d1">` +
    `<span class="form-switch-state"><span class="form-switch-state-off">Off</span><span class="form-switch-state-on">On</span></span></label>`;
  const render = () =>
    `<form id="editor-form" phx-auto-recover="ignore" phx-change="autosave" phx-value-_bp_doc="d1" data-bp-rev="${rev()}" data-bp-words='["doc[title]"]'>` +
    `<input type="hidden" name="_bp_seen" id="bp-seen-d1" value="{}" phx-update="ignore">` +
    `<input type="text" id="f-title" name="doc[title]" value="${stored.title}" phx-debounce="300">` +
    widget("ref") + widget("image") + widget("blurb") + on() +
    `<input type="hidden" name="doc[rows][0]._key" value="${key}">` + widget("row") + widget("item") + texts() +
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
      for (const name of tell ? [] : Object.keys(NAMES)) {
        const key = nameOf(name);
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
  const input = (name) => window.document.querySelector(`input[name="${nameOf(name)}"]`);
  // The field bridge: a widget's `bp-change` to its hidden input.
  window.document.addEventListener("bp-change", (e) => {
    const hidden = e.target.parentNode.querySelector('input[name^="doc["]');
    hidden.value = e.detail.value;
    hidden.dispatchEvent(new window.Event("input", { bubbles: true }));
  });
  // As an editor does: the text it shows, and then it says so.
  const pick = (name, value) => {
    const widget = input(name).parentNode.querySelector(WIDGETS[name]);
    widget.textContent = value;
    widget.dispatchEvent(new window.CustomEvent("bp-change", { bubbles: true, detail: { value } }));
  };
  return {
    stored,
    posts,
    tells,
    // What the widget shows, and what the form would post of it.
    shows: (name) => {
      if (name === "on") return [String($("f-on").checked), String($("f-on").checked)];
      const hidden = input(name);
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
      if (name !== "title") return pick(name, MINE[name]);
      $("f-title").focus();
      $("f-title").value = MINE.title;
      $("f-title").dispatchEvent(new window.Event("input", { bubbles: true }));
    },
    // In the language's text, with the caret in it.
    write(value, name = "blurb") {
      input(name).parentNode.querySelector(WIDGETS[name]).focus();
      pick(name, value);
    },
    // Stored without the page being drawn: a post whose answer was lost, or
    // somebody else's.
    saves(name, value) {
      stored[name] = value;
      rev();
    },
    // Somebody else took the row out, and another came in its place.
    otherRow(ref, name = "row") {
      key = "k2";
      stored[name] = ref;
    },
    otherPara(value) {
      paraKey = "k2";
      stored.para = value;
    },
    // Somebody else put a row in front of the text's.
    rowInFront() {
      front = true;
    },
    // The link row in the editor: the document's picker says which one, and the editor
    // then puts the link in its text (bp-rich-text-editor.js).
    link(id, value) {
      const editor = $("hidden-blurb").parentNode.querySelector(WIDGETS.blurb);
      const row = window.document.createElement("div");
      const picker = window.document.createElement("bp-reference-picker");
      row.append(picker);
      editor.append(row);
      row.addEventListener("bp-change", (e) => e.stopPropagation());
      picker.addEventListener("bp-change", () => pick("blurb", value));
      picker.dispatchEvent(new window.CustomEvent("bp-change", { bubbles: true, detail: { value: id } }));
    },
    leave: () => $("elsewhere").focus(),
    draw: () => view.update({ 0: render() }, []),
    // Somebody else's save of a text in an object or a row takes its editor away and
    // draws another (`RowMounts.languages/3`). The layout says when a patch is done.
    drawAnew() {
      mounts += 1;
      view.update({ 0: render() }, []);
      window.dispatchEvent(new window.CustomEvent("bp:patch-end"));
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

const told = (name) => (name === "on" ? { name: NAMES.on, mine: "On" } : { name: NAMES[name] });
const PICKS = ["ref", "image", "row", "on"];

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
  [...PICKS, "blurb"].forEach((name) => p.change(name));
  await wait(600);
  Object.assign(p.stored, { ref: MINE.ref, image: JSON.stringify({ assetId: "i2", alt: "" }), row: MINE.row, on: "true", blurb: MINE.blurb });
  p.back();
  await wait(300);
  assert.deepEqual([p.posts, p.tells], [[], []]);
});

test("the row is gone, and the one in its place has what was picked, or what was there: told", async (t) => {
  for (const ref of [MINE.row, START.row, THEIRS.row]) {
    const p = page(t);
    p.down();
    p.change("row");
    await wait(600);
    p.otherRow(ref);
    p.back();
    await wait(300);
    assert.deepEqual([p.posts, p.tells, p.stored.row], [[], [told("row")], ref]);
    assert.deepEqual(p.shows("row"), [ref, ref]);
  }
});

// Its input leaves the page with its wrapper, so what is stored is read by its name:
// another row's has the same.
test("a reference in a list in a row, and the same is stored there now: told when the row is another one, not in its own", async (t) => {
  for (const gone of [true, false]) {
    const p = page(t);
    p.down();
    p.change("item");
    await wait(600);
    if (gone) p.otherRow(MINE.item, "item");
    else p.saves("item", MINE.item);
    p.back();
    await wait(300);
    assert.deepEqual([p.posts, p.tells], [[], gone ? [told("item")] : []]);
    assert.deepEqual(p.shows("item"), [MINE.item, MINE.item]);
  }
});

const SENT = [NAMES.blurb, true];
const wrote = (words, name = "blurb") => ({ name: NAMES[name], mine: words, wrote: true });

for (const beside of [false, true]) {
  for (const left of [true, false]) {
    test(`a language's text${beside ? " beside a title" : ""}, ${left ? "left" : "the caret still in it"}, nobody else there: sent alone, and stays on the page`, async (t) => {
      const p = page(t);
      p.down();
      if (beside) p.change("title");
      p.write(MINE.blurb);
      if (left) p.leave();
      await wait(600);
      p.back();
      assert.equal(p.shows("blurb")[0], MINE.blurb, "not taken from the page");
      await wait(800);
      assert.deepEqual(p.stored, { ...START, title: beside ? MINE.title : START.title, blurb: MINE.blurb });
      assert.deepEqual(p.shows("blurb"), [MINE.blurb, MINE.blurb]);
      assert.deepEqual(p.posts, beside ? [["doc[title]", true], SENT] : [SENT]);
      assert.deepEqual(p.tells, []);
    });

    test(`the same, ${beside ? "beside a title, " : ""}${left ? "left" : "the caret still in it"}, and somebody else wrote there: theirs stays, mine is told in full`, async (t) => {
      const p = page(t);
      p.down();
      if (beside) p.change("title");
      p.write(MINE.blurb);
      if (left) p.leave();
      p.stored.blurb = THEIRS.blurb;
      await wait(600);
      p.back();
      await wait(800);
      assert.equal(p.stored.blurb, THEIRS.blurb);
      assert.deepEqual(p.shows("blurb"), [left ? THEIRS.blurb : MINE.blurb, THEIRS.blurb], "a post of the form carries theirs");
      assert.deepEqual(p.posts, beside ? [["doc[title]", true]] : []);
      assert.deepEqual(p.tells, [wrote(`First ${LONG}`)]);
    });
  }
}

test("writing on as the line comes back, and somebody else wrote there: nothing is lost, and theirs is not written in", async (t) => {
  const p = page(t);
  p.down();
  p.write("<p>First offline</p>");
  p.stored.blurb = THEIRS.blurb;
  await wait(600);
  p.back();
  await wait(100);
  p.write("<p>First offline and on</p>");
  await wait(700);
  assert.deepEqual(p.shows("blurb"), ["<p>First offline and on</p>", THEIRS.blurb], "the text under the caret stays");
  assert.deepEqual([p.posts, p.stored.blurb], [[], THEIRS.blurb]);
  // They write again meanwhile: the newest is shown.
  p.stored.blurb = "<p>Theirs again</p>";
  p.draw();
  p.leave();
  await wait(200);
  assert.deepEqual(p.shows("blurb"), ["<p>Theirs again</p>", "<p>Theirs again</p>"]);
  assert.deepEqual(p.tells, [wrote("First offline"), wrote("First offline and on")]);
  assert.deepEqual([p.posts, p.stored.blurb], [[], "<p>Theirs again</p>"]);
});

test("a link to a document put in the text that waits under the caret: it is in the text, and the text is told, not the document's id", async (t) => {
  const p = page(t);
  p.down();
  p.write("<p>First offline</p>");
  p.stored.blurb = THEIRS.blurb;
  await wait(600);
  p.back();
  await wait(100);
  const linked = '<p>First offline <a href="#internal:p9">linked</a></p>';
  p.link("p9", linked);
  assert.equal(p.shows("blurb")[0], linked, "the editor heard its picker");
  p.leave();
  await wait(200);
  assert.deepEqual(p.tells, [wrote("First offline"), wrote("First offline linked")]);
  assert.deepEqual([p.posts, p.stored.blurb], [[], THEIRS.blurb]);
});

test("a link to a document put in the text while the line is down: sent with the text", async (t) => {
  const p = page(t);
  const linked = '<p>First <a href="#internal:p9">linked</a></p>';
  p.down();
  p.write("<p>First linked</p>");
  p.link("p9", linked);
  p.leave();
  await wait(600);
  p.back();
  await wait(300);
  assert.deepEqual([p.stored.blurb, p.posts, p.tells], [linked, [SENT], []]);
});

test("a language's text emptied while the line was down: sent empty; not over somebody else's", async (t) => {
  for (const theirs of [null, THEIRS.blurb]) {
    const p = page(t);
    p.down();
    p.write("");
    p.leave();
    if (theirs) p.stored.blurb = theirs;
    await wait(600);
    p.back();
    await wait(300);
    assert.deepEqual([p.stored.blurb, p.posts], [theirs || "", theirs ? [] : [SENT]]);
    assert.deepEqual(p.tells, theirs ? [wrote("")] : []);
  }
});

test("written on a text of mine saved before the line went: sent; not when that was undone meanwhile", async (t) => {
  for (const undone of [false, true]) {
    const p = page(t);
    p.write("<p>Mine</p>");
    await wait(800);
    assert.equal(p.stored.blurb, "<p>Mine</p>");
    p.down();
    p.write("<p>Mine offline</p>");
    p.leave();
    if (undone) p.stored.blurb = START.blurb;
    await wait(600);
    p.back();
    await wait(300);
    assert.equal(p.stored.blurb, undone ? START.blurb : "<p>Mine offline</p>");
    assert.deepEqual(p.tells, undone ? [wrote("Mine offline")] : []);
  }
});

test("a text of mine was stored with no answer, and somebody else put the old one back: theirs stays, mine is told", async (t) => {
  for (const on of [false, true]) {
    const p = page(t);
    p.dies();
    p.write("<p>One</p>");
    await wait(700);
    p.saves("blurb", "<p>One</p>");
    p.saves("blurb", START.blurb);
    if (on) p.write("<p>One two</p>");
    p.leave();
    p.down();
    await wait(20);
    p.back();
    await wait(300);
    assert.deepEqual([p.stored.blurb, p.posts], [START.blurb, []]);
    assert.deepEqual(p.tells, [wrote(on ? "One two" : "One")]);
  }
});

test("somebody else wrote there before the line went, and the page never drew it: told, theirs stays", async (t) => {
  const p = page(t);
  p.stored.blurb = THEIRS.blurb;
  p.draw();
  assert.equal(p.shows("blurb")[0], START.blurb, "the editor is not drawn again");
  p.down();
  p.write(MINE.blurb);
  p.leave();
  await wait(600);
  p.back();
  await wait(300);
  assert.deepEqual([p.posts, p.stored.blurb], [[], THEIRS.blurb]);
  assert.deepEqual(p.tells, [wrote(`First ${LONG}`)]);
});

test("posted on a line that had died unnoticed, heard or not, and written on: the last is stored", async (t) => {
  for (const heard of [false, true]) {
    const p = page(t);
    p.dies();
    p.write("<p>One</p>");
    await wait(700);
    p.write("<p>One two</p>");
    p.leave();
    await wait(700);
    if (heard) p.stored.blurb = "<p>One</p>";
    p.down();
    p.back();
    await wait(300);
    assert.deepEqual([p.stored.blurb, p.posts, p.tells], ["<p>One two</p>", [SENT], []]);
  }
});

// The server cannot tell who changed a language's text in an object or a row
// either (`LanguageRows.split/1` takes its marks out of the post). It was sent
// over somebody else's, without a word, and an emptied one took theirs away.
for (const [name, where] of [["inner", "an object"], ["para", "a row"]]) {
  for (const mine of [MINE.blurb, ""]) {
    for (const left of [true, false]) {
      const how = `a language's text in ${where} ${mine ? "written" : "emptied"}, ${left ? "left" : "the caret still in it"}`;

      test(`${how}, nobody else there: sent alone, and stays on the page`, async (t) => {
        const p = page(t);
        p.down();
        p.write(mine, name);
        if (left) p.leave();
        await wait(600);
        p.back();
        await wait(800);
        assert.deepEqual(p.stored, { ...START, [name]: mine });
        assert.deepEqual(p.shows(name), [mine, mine]);
        assert.deepEqual([p.posts, p.tells], [[[NAMES[name], true]], []]);
      });

      test(`${how}, and somebody else wrote there: theirs stays, mine is told in full`, async (t) => {
        const p = page(t);
        p.down();
        p.write(mine, name);
        if (left) p.leave();
        p.stored[name] = THEIRS.blurb;
        await wait(600);
        p.back();
        await wait(800);
        assert.deepEqual(p.stored, { ...START, [name]: THEIRS.blurb });
        assert.deepEqual(p.shows(name), [left ? THEIRS.blurb : mine, THEIRS.blurb], "a post of the form carries theirs");
        assert.deepEqual([p.posts, p.tells], [[], [wrote(mine && `First ${LONG}`, name)]]);
      });
    }
  }

  test(`a language's text in ${where} that waits under the caret, and its editor is drawn anew: what was written on is told`, async (t) => {
    const p = page(t);
    p.down();
    p.write("<p>First offline</p>", name);
    p.stored[name] = THEIRS.blurb;
    await wait(600);
    p.back();
    await wait(100);
    p.write("<p>First offline and on</p>", name);
    p.stored[name] = "<p>Theirs again</p>";
    p.drawAnew();
    await wait(300);
    assert.deepEqual(p.shows(name), ["<p>Theirs again</p>", "<p>Theirs again</p>"]);
    assert.deepEqual(p.tells, [wrote("First offline", name), wrote("First offline and on", name)]);
    assert.deepEqual([p.posts, p.stored[name]], [[], "<p>Theirs again</p>"]);
  });
}

test("a language's text in a row that has moved: sent to its new place; not over somebody else's", async (t) => {
  for (const theirs of [null, THEIRS.blurb]) {
    const p = page(t);
    p.down();
    p.write(MINE.blurb, "para");
    p.leave();
    p.rowInFront();
    if (theirs) p.stored.para = theirs;
    await wait(600);
    p.back();
    await wait(300);
    assert.deepEqual([p.stored.para, p.shows("para")[0]], [theirs || MINE.blurb, theirs || MINE.blurb]);
    assert.deepEqual(p.posts, theirs ? [] : [["doc[paras][1].blurb.en", true]]);
    assert.deepEqual(p.tells, theirs ? [wrote(`First ${LONG}`, "para")] : []);
  }
});

test("the row a language's text was written in is gone, and the one in its place has the same text, or mine: told", async (t) => {
  for (const value of [START.para, MINE.blurb]) {
    const p = page(t);
    p.down();
    p.write(MINE.blurb, "para");
    p.leave();
    p.otherPara(value);
    await wait(600);
    p.back();
    await wait(300);
    assert.deepEqual([p.posts, p.stored.para, p.shows("para")], [[], value, [value, value]]);
    assert.deepEqual(p.tells, [wrote(`First ${LONG}`, "para")]);
  }
});

test("a language's text in a row with no key: never sent, and told", async (t) => {
  for (const theirs of [null, THEIRS.blurb]) {
    const p = page(t);
    p.down();
    p.write(MINE.blurb, "loose");
    p.leave();
    if (theirs) p.stored.loose = theirs;
    await wait(600);
    p.back();
    await wait(300);
    const is = theirs || START.loose;
    assert.deepEqual([p.posts, p.stored.loose, p.shows("loose")], [[], is, [is, is]]);
    assert.deepEqual(p.tells, [wrote(`First ${LONG}`, "loose")]);
  }
});
