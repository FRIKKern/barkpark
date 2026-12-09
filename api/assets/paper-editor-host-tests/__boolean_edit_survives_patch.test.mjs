import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { JSDOM } from "./jsdom.mjs";

const read = (path) => readFileSync(new URL(path, import.meta.url), "utf8");
const phoenix = read("../../priv/static/assets/phoenix.js");
const liveView = read("../../priv/static/assets/phoenix_live_view.js");
const formUpdates = read("../../priv/static/assets/bp-array-focus.js");
const layout = read("../../lib/barkpark_web/layouts/root.html.heex");
const callback = layout.match(/onBeforeElUpdated: (\(fromEl, toEl\) => \{[\s\S]*?\n        \}),/);
assert.ok(callback, "the layout defines the LiveSocket patch callback");

function page(t, initial) {
  const { window } = new JSDOM('<div id="root" data-phx-session="session"></div>', {
    runScripts: "outside-only",
    url: "http://localhost/",
  });
  t.after(() => window.close());
  window.eval(phoenix);
  window.eval(liveView);
  window.eval(formUpdates);

  const socket = new window.LiveView.LiveSocket("/live", window.Phoenix.Socket, {
    dom: { onBeforeElUpdated: window.eval(`(${callback[1]})`) },
  });
  const view = socket.newRootView(window.document.getElementById("root"));
  const render = ({ checked, title = "Before", doc = "post-1", locked = false }) =>
    `<fieldset ${locked ? "disabled" : ""}>
    <form id="editor-form" phx-change="autosave">
      <input type="text" name="doc[title]" value="${title}">
      <label class="form-switch">
        <input type="hidden" name="doc[flag]" value="false">
        <input id="flag" type="checkbox" name="doc[flag]" value="true"
          ${checked ? "checked" : ""} phx-debounce="100"
          data-switch-value="${checked}" data-switch-doc="${doc}">
      </label>
    </form>
    </fieldset>`;

  // Apply server renders through the shipped client and capture its real
  // debounced autosave at the channel boundary.
  view.onJoin({ rendered: { s: ["", ""], 0: render(initial) }, liveview_version: socket.version() });
  view.channel.canPush = () => true;
  socket.bindForms();
  const posts = [];
  const firstPost = Promise.withResolvers();
  view.pushWithReply = (_ref, kind, payload) => {
    assert.equal(kind, "event");
    assert.equal(payload.event, "autosave");
    assert.equal(payload.meta._target, "doc[flag]");
    const params = new URLSearchParams(payload.value);
    posts.push(params);
    firstPost.resolve(params);
    return Promise.resolve({ resp: {} });
  };

  return {
    checkbox: window.document.getElementById("flag"),
    patch: (state) => view.update({ 0: render(state) }, []),
    posts,
    firstPost: firstPost.promise,
  };
}

for (const checked of [false, true]) {
  test(`a peer's title save during debounce preserves the click to ${!checked}`, { timeout: 2_000 }, async (t) => {
    const { checkbox, patch, posts, firstPost } = page(t, { checked });
    checkbox.focus();
    checkbox.click();
    assert.equal(checkbox.checked, !checked);
    assert.equal(posts.length, 0, "the click is still debouncing");

    patch({ checked, title: "First save by B" });
    patch({ checked, title: "Saved by B" });
    assert.equal(posts.length, 0, "the refresh did not accelerate autosave");

    const posted = await firstPost;
    assert.equal(posted.get("doc[title]"), "Saved by B");
    assert.equal(posted.getAll("doc[flag]").at(-1), String(!checked));
    assert.equal(checkbox.checked, !checked);
  });
}

test("a peer can turn off an acknowledged switch, and a later re-tick posts true", (t) => {
  const { checkbox, patch, posts } = page(t, { checked: false });
  checkbox.focus();
  checkbox.click();
  checkbox.blur();
  assert.equal(posts[0].getAll("doc[flag]").at(-1), "true");
  patch({ checked: true });

  checkbox.focus();
  patch({ checked: false });
  assert.equal(checkbox.checked, false);
  checkbox.click();
  checkbox.blur();
  assert.equal(posts[1].getAll("doc[flag]").at(-1), "true");
});

test("a click does not follow a reused checkbox to another document", (t) => {
  const { checkbox, patch } = page(t, { checked: false });
  checkbox.click();

  patch({ checked: false, doc: "post-2" });
  assert.equal(checkbox.checked, false);
});

test("the read-only form shows the server's value", (t) => {
  const { checkbox, patch } = page(t, { checked: false });
  checkbox.click();

  patch({ checked: false, locked: true });
  assert.equal(checkbox.checked, false);
});
