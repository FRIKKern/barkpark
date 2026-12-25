// A Studio form past LiveView's limit of 10,000 params is sent with its fields
// as one value, which the server decodes itself (`LeftPost`). Before that the
// page's process stopped at the decode, and what was typed was lost.
//
// Runs the shipped phoenix.js, phoenix_live_view.js and bp-large-form.js under
// jsdom, and reads the message the socket would send.
// Run: node ../paper-editor-host-tests/__large_form_saves.test.mjs
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { JSDOM } from "./jsdom.mjs";

const read = (path) => readFileSync(new URL(path, import.meta.url), "utf8");
const assets = [
  "phoenix.js",
  "phoenix_live_view.js",
  "bp-array-focus.js",
  "bp-rejoin-words.js",
  "bp-pending-switch.js",
  "bp-large-form.js",
  "bp-desk-tags.js",
].map((name) => read(`../../priv/static/assets/${name}`));
const layout = read("../../lib/barkpark_web/layouts/root.html.heex");

test("the layout loads the script, and packs before the socket connects", () => {
  const script = layout.indexOf('StaticAssets.path("bp-large-form.js")');
  const made = layout.indexOf("let liveSocket =");
  const packs = layout.indexOf("window.BarkparkPackLargeForm?.(liveSocket);");
  const connects = layout.indexOf("liveSocket.connect();", made);
  assert.ok(script > 0 && script < made && made < packs && packs < connects);
});

// Presses that change the document without posting the form, publish it without
// the words, take the form away, read the document again or copy what is stored.
// A list's Add, Remove, Move and Duplicate are all `array_op`; tags use it too.
const PRESSES = [
  "array_op",
  "slug-generate",
  "tree_node_select",
  "tree_node_clear",
  "desk-field-revert",
  "desk-schedule-open",
  "desk-schedule-publish",
  "bulk-publish",
  "desk-field-copy",
  "desk-doc-copy",
  "desk-item-copy",
  "toggle-diff",
  "toggle-content-preview",
  "select-view",
  "select-group",
  "editor-set-mode",
  "reload-remote-doc",
  "an-event-nobody-listed",
  "object-dialog-remove",
  "object-dialog-save",
  "confirm-restore-revision",
  "duplicate-doc",
];

// A joined page with an editor form, and the messages its socket is given to
// encode. The form posts `extra.fields` as well as the fields drawn: jsdom takes
// minutes to draw ten thousand.
function page(t, attrs = 'phx-value-_bp_doc="production|t|d1"') {
  const { window } = new JSDOM('<div id="root" data-phx-main data-phx-session="session"></div>', {
    runScripts: "outside-only",
    pretendToBeVisual: true,
    url: "http://localhost/",
  });
  t.after(() => window.close());
  for (const source of assets) window.eval(source);

  window.CSS = { escape: String };
  window.SVGAnimatedString = class {};
  // Node's own: jsdom's takes seconds to encode ten million characters.
  window.URLSearchParams = URLSearchParams;
  const liveSocket = new window.LiveView.LiveSocket("/live", window.Phoenix.Socket, {
    dom: {
      onBeforeElUpdated: (from, to) => {
        window.BarkparkRejoinWords(from, to);
        window.BarkparkKeepPendingSwitch(from, to);
      },
      onPatchEnd: () => window.dispatchEvent(new window.CustomEvent("bp:patch-end")),
    },
  });
  window.BarkparkPackLargeForm(liveSocket);
  window.BarkparkTrackSwitchDebounce(liveSocket);
  const extra = { fields: [] };
  const { FormData } = window;
  window.FormData = class extends FormData {
    entries() {
      return [...super.entries(), ...extra.fields][Symbol.iterator]();
    }
  };
  // The title and the note are what the server has stored.
  const form = [
    '<button id="publish" type="button" phx-click="publish"></button>' +
      '<button id="look" type="button" phx-click="show-history"></button>' +
      '<div data-tags-box><input id="tag" class="tags-input">' +
      '<button type="button" data-tags-add phx-click="array_op" phx-value-action="add_tag"></button></div>' +
      '<a id="again" href="/same" data-phx-link="patch" data-phx-link-state="push">Same</a>' +
      `<button id="commands" type="button" phx-click='[["push",{"event":"unpublish"}]]'></button>` +
      ["select", "expand-pane", "new-document", "select-sort", "desk-list-more"].concat(PRESSES).map((event) => `<button id="${event}" type="button" phx-click="${event}"></button>`).join("") +
      '<form id="editor-form" phx-change="autosave" phx-submit="save" phx-auto-recover="ignore" ' +
      `data-bp-too-large="Ikke lagret" data-bp-stale="Ikke lagret, last på nytt" data-bp-stopped="Ikke utført" ${attrs}><input type="text" id="title" name="doc[title]" value="`,
    '"><input type="text" id="note" name="doc[note]" value="',
    '"><select id="code" name="doc[code]" phx-change="autosave"><option>a</option><option>b</option></select>' +
      '<input type="checkbox" id="flag" name="doc[flag]" value="true" data-switch-value="false" data-switch-doc="d1">' +
      '<input type="hidden" name="_bp_doc_end" value="production|t|d1"></form>',
  ];
  const page = (title, note = "n0") => ({ 0: { s: form, 0: title, 1: note } });

  const view = liveSocket.newRootView(window.document.getElementById("root"));
  const join = (...stored) =>
    view.onJoin({
      rendered: { s: ["<div>", "</div>"], ...page(...stored) },
      liveview_version: liveSocket.version(),
    });
  join("Before");
  view.channel.canPush = () => true;
  liveSocket.main = view;
  liveSocket.getSocket().isConnected = () => true;
  liveSocket.getSocket().conn = { send: () => {}, close: () => {} };
  const sent = [];
  view.channel.push = (event, payload) => {
    const on = {};
    const push = { receive: (status, fn) => ((on[status] = fn), push) };
    // The answer, with what it draws.
    sent.push({ event, payload, answer: (diff, more) => on.ok({ ...(diff ? { diff } : {}), ...more }) });
    return push;
  };
  liveSocket.bindNav();
  liveSocket.bindClicks();
  liveSocket.bindForms();

  const at = (id) => window.document.getElementById(id);
  const title = at("title");
  const set = (el, value) => {
    el.focus();
    el.value = value;
    el.dispatchEvent(new window.Event("input", { bubbles: true }));
  };
  const type = (value) => set(title, value);
  const press = (id) => {
    at(id).focus();
    at(id).dispatchEvent(new window.MouseEvent("click", { bubbles: true, cancelable: true }));
  };
  const submit = () =>
    title.form.dispatchEvent(new window.Event("submit", { bubbles: true, cancelable: true }));
  const patch = (...stored) => view.update(page(...stored), []);
  // The socket drops, and the page joins again with what is stored then.
  const rejoin = (note) => {
    const detail = { kind: "error" };
    window.dispatchEvent(new window.CustomEvent("phx:page-loading-start", { detail }));
    join("Before", note);
  };
  return { window, view, extra, sent, at, set, page, title, type, press, submit, patch, rejoin };
}

// Rows of ten text fields.
const rows = (n) =>
  Array.from({ length: n * 10 }, (_, i) => [`doc[rows][${Math.floor(i / 10)}].f${i % 10}`, `v&${i}`]);
const notices = (window) =>
  [...window.document.querySelectorAll('[role="alert"]')].map((n) => n.textContent);

for (const event of ["autosave", "save"]) {
  test(`${event}: a form of 11,000 fields goes out as one value, with every field in it`, (t) => {
    const { extra, sent, type, submit } = page(t);
    extra.fields = rows(1100);
    type("After");
    if (event === "save") submit();
    const { payload } = sent.filter((m) => m.payload.event === event).at(-1);

    assert.equal(payload.type, "form");
    assert.equal(payload.value, "", "LiveView is given nothing to decode");
    assert.equal(payload.meta._bp_doc, "production|t|d1");
    if (event === "autosave") assert.equal(payload.meta._target, "doc[title]");
    const posted = [...new URLSearchParams(payload.meta._bp_left)];
    assert.deepEqual(posted.slice(-extra.fields.length), extra.fields);
    assert.deepEqual(posted[0], ["doc[title]", "After"]);
    assert.equal(new URLSearchParams(payload.meta._bp_left).get("_bp_doc_end"), "production|t|d1");
  });
}

test("a form under the limit is sent as LiveView sends it", (t) => {
  const { extra, sent, type } = page(t);
  extra.fields = rows(20);
  type("After");
  const { payload } = sent.at(-1);
  assert.equal(payload.meta._bp_left, undefined);
  assert.equal(new URLSearchParams(payload.value).get("doc[title]"), "After");
});

test("another form of any size is sent as LiveView sends it", (t) => {
  const { extra, sent, type } = page(t, "");
  extra.fields = rows(1100);
  type("After");
  const { payload } = sent.at(-1);
  assert.equal(payload.meta._bp_left, undefined);
  assert.equal(new URLSearchParams(payload.value).get("doc[title]"), "After");
});

// Past what the socket takes: "After" is typed, and not sent.
const past = [["doc[body]", "x".repeat(10_000_000)]];
const holding = (t) => {
  const p = page(t);
  p.extra.fields = past;
  p.type("After");
  p.title.blur();
  assert.equal(p.sent.length, 0);
  return p;
};
const stands = (p, when) => {
  assert.equal(p.title.value, "After", when);
  const [notice, ...others] = notices(p.window);
  assert.match(notice, /^Ikke lagret/, when);
  assert.deepEqual(others, [], when);
};
// The form is made short enough to send, and typed in again.
const shorten = (p) => {
  p.extra.fields = [];
  p.type("After");
  p.title.blur();
};
const posts = (p) => p.sent.filter((m) => ["autosave", "save"].includes(m.payload.event)).length;
const saysStopped = (p, when) => assert.match(notices(p.window)[0], /Ikke utført$/, when);
// LiveView draws an answer in its next frame.
const drawn = (p) => new Promise((done) => p.window.setTimeout(done, 40));

test("a form past what the socket takes is not sent, and the words stay through a colleague's save and a submit", (t) => {
  const p = holding(t);
  p.patch("Before", "a colleague's");
  stands(p, "a patch");
  p.submit();
  assert.equal(p.sent.length, 0);
  assert.equal(p.title.readOnly, false, "the words can still be edited and copied");
  stands(p, "the submit");
});

test("the words stay when a later press is answered", async (t) => {
  const p = holding(t);
  p.press("look");
  p.sent.at(-1).answer(p.page("Before", "again"));
  await drawn(p);
  stands(p, "the answer");
});

// The desk tells which field has the focus, and gets an empty answer.
test("the words stay when an event with an empty answer is followed by a patch", async (t) => {
  const p = holding(t);
  p.press("look");
  p.sent.at(-1).answer();
  await drawn(p);
  p.patch("Before", "a colleague's");
  stands(p, "the patch");
});

test("one field's own post ends neither the hold nor the message", async (t) => {
  const p = holding(t);
  p.set(p.at("code"), "b");
  assert.deepEqual([...new URLSearchParams(p.sent.at(-1).payload.value).keys()], ["doc[code]"]);
  stands(p, "the post");
  p.sent.at(-1).answer(p.page("Before", "again"));
  await drawn(p);
  p.patch("Before", "a colleague's");
  stands(p, "its answer, and a patch");
});

for (const ms of [0, 1700]) {
  test(`the words stay when the page joins again, ${ms} ms after the last key`, async (t) => {
    const p = holding(t);
    await new Promise((done) => setTimeout(done, ms));
    p.rejoin();
    await drawn(p);
    stands(p, "the rejoin");
    p.press("look");
    p.sent.at(-1).answer(p.page("Before", "again"));
    await drawn(p);
    stands(p, "an answer after it");
  });
}

test("Publish is not sent while the words are not saved", async (t) => {
  const p = holding(t);
  p.press("publish");
  assert.equal(p.sent.length, 0);
  stands(p, "Publish");
});

for (const event of PRESSES) {
  test(`${event} is not sent while the form does not show what it does`, async (t) => {
    const p = holding(t);
    p.press(event);
    p.press(event);
    assert.equal(p.sent.length, 0);
    stands(p, event);
    saysStopped(p, event);

    // Made shorter, the form is still held.
    shorten(p);
    p.press(event);
    assert.equal(p.sent.length, 0);
    saysStopped(p, event);
  });
}

test("a press a script sends is stopped too; a comment, a rich text editor's own save and typing in a dialog are not", (t) => {
  const p = holding(t);
  const push = (event) =>
    p.view.pushWithReply(null, "event", { type: "hook", event, value: { _bp_doc: "production|t|d1" } });
  for (const event of ["desk-undo", "desk-field-paste", "desk-doc-paste", "pt-block-insert"]) push(event);
  assert.equal(p.sent.length, 0);
  push("desk-comment-post");
  push("field-block-ops");
  push("object-dialog-array-op");
  const meta = { _bp_doc: "production|t|d1" };
  p.view.pushWithReply(null, "event", { type: "form", event: "object-dialog-change", value: "a=b", meta });
  assert.deepEqual(p.sent.map((m) => m.payload.event), [
    "desk-comment-post",
    "field-block-ops",
    "object-dialog-array-op",
    "object-dialog-change",
  ]);
});

// Shortened, the form is not sent, and the message says what to do.
const notSent = async (p, when) => {
  shorten(p);
  p.submit();
  await drawn(p);
  assert.equal(posts(p), 0, when);
  stands(p, when);
  assert.match(notices(p.window)[0], /last på nytt/, when);
};

test("a link back to the document: the form is not sent over what the server read again", async (t) => {
  const p = holding(t);
  p.window.confirm = () => true;
  p.press("again");
  await drawn(p);
  const patch = p.sent.find((m) => m.event === "live_patch");
  assert.ok(patch, "the link goes on");
  patch.answer(p.page("Before", "a colleague's"));
  await drawn(p);
  stands(p, "the link's answer");
  await notSent(p, "after a link");
});

test("a list row that keeps the document: the form is not sent over what the server read again", async (t) => {
  const p = holding(t);
  p.window.confirm = () => true;
  p.press("select");
  p.sent.at(-1).answer({ ...p.page("Before", "a colleague's") }, { live_patch: { kind: "push", to: "/same" } });
  await drawn(p);
  await notSent(p, "after a row");
});

test("leaving asks first: a no keeps the page, a yes goes on without asking again", async (t) => {
  const p = holding(t);
  const asked = [];
  let answer = false;
  p.window.confirm = (text) => (asked.push(text), answer);
  for (const id of ["again", "select", "expand-pane"]) p.press(id);
  await drawn(p);
  assert.equal(p.sent.length, 0);
  assert.deepEqual(asked, ["Ikke lagret", "Ikke lagret", "Ikke lagret"]);
  stands(p, "a no");

  answer = true;
  p.press("select");
  assert.deepEqual(p.sent.map((m) => m.payload.event), ["select"]);
  assert.equal(asked.length, 4);
});

test("Back asks too, and a no moves the address back", async (t) => {
  const p = holding(t);
  const moved = [];
  p.window.sessionStorage.setItem("phx:nav-history-position", "3");
  p.window.history.go = (by) => moved.push(by);
  let heard = 0;
  p.window.addEventListener("popstate", () => (heard += 1));
  const pop = (position) => p.window.dispatchEvent(new p.window.PopStateEvent("popstate", { state: { position } }));
  p.window.confirm = () => false;
  pop(2);
  assert.deepEqual(moved, [1]);
  pop(3);
  assert.equal(heard, 0, "LiveView hears of neither move");
  p.window.confirm = () => true;
  pop(2);
  assert.equal(heard, 1);
});

test("closing the tab asks while the form is held, and not after", async (t) => {
  const p = holding(t);
  const closes = () => {
    const e = new p.window.Event("beforeunload", { cancelable: true });
    p.window.dispatchEvent(e);
    return !e.defaultPrevented;
  };
  assert.equal(closes(), false);
  p.view.update({ 0: "" }, []);
  await drawn(p);
  assert.equal(closes(), true, "the form is gone");
});

test("a copy a script begins at the press is not begun", (t) => {
  const p = holding(t);
  let begun = 0;
  p.window.document.addEventListener("click", () => (begun += 1), true);
  p.press("desk-doc-copy");
  assert.equal(begun, 0);
  saysStopped(p, "the copy");
});

test("presses in LiveView's commands are read too, and those that change nothing go on", (t) => {
  const p = holding(t);
  p.press("commands");
  assert.equal(p.sent.length, 0);
  saysStopped(p, "a push in commands");
  for (const event of ["desk-inspect", "show-history", "close-history", "desk-search"]) {
    p.view.pushWithReply(null, "event", { type: "hook", event, value: {} });
  }
  // A component's own press, and one of a component that writes the document.
  p.view.pushWithReply(null, "event", { type: "click", event: "back", value: {}, cid: 1 });
  p.view.pushWithReply(null, "event", { type: "click", event: "pick", value: { _bp_doc: "d" }, cid: 1 });
  assert.deepEqual(p.sent.map((m) => m.payload.event), [
    "desk-inspect",
    "show-history",
    "close-history",
    "desk-search",
    "back",
  ]);
});

test("a tag typed while the form is held stays in its input", (t) => {
  const p = holding(t);
  p.at("tag").value = "news";
  p.at("tag").dispatchEvent(new p.window.KeyboardEvent("keydown", { key: "Enter", bubbles: true, cancelable: true }));
  assert.equal(p.sent.length, 0);
  assert.equal(p.at("tag").value, "news");
});

test("a switch pressed while the form is held keeps its click", async (t) => {
  const p = holding(t);
  p.at("flag").focus();
  p.at("flag").click();
  p.at("flag").blur();
  assert.equal(p.sent.length, 0);
  assert.equal(p.at("flag").checked, true);
  p.press("look");
  p.sent.at(-1).answer(p.page("Before", "again"));
  await drawn(p);
  assert.equal(p.at("flag").checked, true);
  stands(p, "the switch");
});

test("after a rejoin the held form is not sent over what a colleague saved meanwhile", async (t) => {
  const p = holding(t);
  p.rejoin("a colleague's");
  await drawn(p);
  assert.equal(p.at("note").value, "n0", "the held form still shows what it was drawn with");
  await notSent(p, "after a rejoin");
  assert.equal(p.title.readOnly, false, "the words can still be read and copied");
  assert.equal(p.title.disabled, false);
});

test("two people in one field: the held words are not sent with another field's change", async (t) => {
  const p = holding(t);
  p.patch("A colleague's title");
  p.extra.fields = [];
  p.set(p.at("note"), "shorter");
  p.at("note").blur();
  await drawn(p);
  assert.equal(posts(p), 0);
  stands(p, "the note");
  assert.equal(p.at("note").value, "shorter");
});

for (const event of ["select-sort", "desk-list-more"]) {
  test(`${event} goes on, and the form is not sent after the server has read the document again`, async (t) => {
    const p = holding(t);
    p.press(event);
    p.sent.at(-1).answer(p.page("Before", "a colleague's"));
    await drawn(p);
    stands(p, event);
    await notSent(p, event);
  });
}

test("too large again after it was shortened: the message says so again", (t) => {
  const p = holding(t);
  shorten(p);
  p.extra.fields = past;
  p.type("After");
  assert.deepEqual(notices(p.window), ["Ikke lagret"]);
  assert.equal(posts(p), 0);
});

test("a post that got no answer before the page joined again does not end the hold", async (t) => {
  const p = holding(t);
  p.extra.fields = [];
  p.type("After");
  p.title.blur();
  p.extra.fields = past;
  p.rejoin();
  p.press("look");
  p.sent.at(-1).answer(p.page("Before"));
  await drawn(p);
  stands(p, "the answer to another event");
});

test("another document's form is a new one: the message goes with the old", async (t) => {
  const p = holding(t);
  p.view.update({ 0: "" }, []);
  await drawn(p);
  assert.deepEqual(notices(p.window), []);
  p.patch("Other");
  assert.equal(p.at("title").value, "Other");
});

test("a form of 250,000 params is sent, and is saved as any other", async (t) => {
  const p = page(t);
  p.extra.fields = Array.from({ length: 250_000 }, (_, i) => [`doc[tags][${i}]`, ""]);
  p.type("After");
  p.title.blur();
  assert.equal(p.sent.length, 1);
  assert.ok(p.sent[0].payload.meta._bp_left.split("&").length > 250_000);
  assert.deepEqual(notices(p.window), []);

  // Stored, so it is what every later drawing holds.
  p.sent[0].answer(p.page("After"));
  await drawn(p);
  p.press("publish");
  p.sent.at(-1).answer(p.page("After", "published"));
  await drawn(p);
  assert.equal(p.title.value, "After");
  assert.equal(p.at("note").value, "published");
});

test("the message is never larger than the socket takes, and a form just under is sent", (t) => {
  const { window, extra, sent, type } = page(t);
  const body = (n) => [["doc[body]", "x".repeat(n)]];
  extra.fields = body(9_998_500);
  type("After");
  assert.equal(sent.length, 1);
  assert.ok(JSON.stringify(["4", "12", "lv:phx-GIx0abcdefghijklmnop", "event", sent[0].payload]).length < 10_000_000);
  extra.fields = body(9_999_990);
  type("After again");
  assert.equal(sent.length, 1);
  assert.deepEqual(notices(window), ["Ikke lagret"]);
});
