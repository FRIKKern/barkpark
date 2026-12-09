import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { JSDOM } from "./jsdom.mjs";

const read = (path) => readFileSync(new URL(path, import.meta.url), "utf8");
const phoenix = read("../../priv/static/assets/phoenix.js");
const liveView = read("../../priv/static/assets/phoenix_live_view.js");
const formUpdates = read("../../priv/static/assets/bp-array-focus.js");
const pendingSwitch = read("../../priv/static/assets/bp-pending-switch.js");
const layout = read("../../lib/barkpark_web/layouts/root.html.heex");
const switchScriptAt = layout.indexOf('<script src={BarkparkWeb.StaticAssets.path("bp-pending-switch.js")}></script>');
assert.ok(
  switchScriptAt >= 0 && switchScriptAt < layout.indexOf("let liveSocket ="),
  "the layout loads the pending-switch script before creating the LiveSocket",
);
const callback = layout.match(/onBeforeElUpdated: (\(fromEl, toEl\) => \{[\s\S]*?\n        \}),/);
assert.ok(callback, "the layout defines the LiveSocket patch callback");
assert.match(layout, /window\.BarkparkTrackSwitchDebounce\?\.\(liveSocket\);\s+liveSocket\.connect\(\);/);

function deferred() {
  let resolve;
  const promise = new Promise((done) => {
    resolve = done;
  });
  return { promise, resolve };
}

function page(t, initial) {
  const { window } = new JSDOM('<div id="root" data-phx-session="session"></div>', {
    runScripts: "outside-only",
    url: "http://localhost/",
  });
  t.after(() => window.close());
  window.eval(phoenix);
  window.eval(liveView);
  window.eval(formUpdates);
  window.eval(pendingSwitch);

  const socket = new window.LiveView.LiveSocket("/live", window.Phoenix.Socket, {
    dom: { onBeforeElUpdated: window.eval(`(${callback[1]})`) },
  });
  window.BarkparkTrackSwitchDebounce(socket);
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
  const firstPost = deferred();
  view.channel.push = (kind, payload) => {
    assert.equal(kind, "event");
    assert.equal(payload.event, "autosave");
    assert.equal(payload.meta._target, "doc[flag]");
    const params = new URLSearchParams(payload.value);
    const callbacks = {};
    posts.push({
      params,
      acknowledge: (state) => callbacks.ok(state ? { diff: { 0: render(state) } } : {}),
    });
    firstPost.resolve(params);
    const push = {
      receive(status, callback) {
        callbacks[status] = callback;
        return push;
      },
    };
    return push;
  };

  return {
    checkbox: window.document.getElementById("flag"),
    patch: (state) => view.update({ 0: render(state) }, []),
    posts,
    firstPost: firstPost.promise,
    view,
  };
}

const postedFlag = ({ params }) => params.getAll("doc[flag]").at(-1);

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

test("an earlier autosave reply preserves a later click during debounce", async (t) => {
  const { checkbox, patch, posts } = page(t, { checked: false });
  checkbox.focus();
  checkbox.click();
  checkbox.blur();
  assert.equal(postedFlag(posts[0]), "true");

  checkbox.focus();
  checkbox.click();
  assert.equal(posts.length, 1, "the second click is still debouncing");
  posts[0].acknowledge({ checked: true });
  await Promise.resolve();
  assert.equal(checkbox.checked, false, "the first reply cannot redraw the second click");

  checkbox.blur();
  assert.equal(postedFlag(posts[1]), "false");
  posts[1].acknowledge({ checked: false });
  await Promise.resolve();
  patch({ checked: true, title: "Saved later by B" });
  assert.equal(checkbox.checked, true, "a peer's later save applies");
});

test("a peer patch matching the pending click does not acknowledge it", (t) => {
  const { checkbox, patch, posts } = page(t, { checked: true });
  checkbox.focus();
  checkbox.click();
  assert.equal(posts.length, 0, "the click is still debouncing");

  patch({ checked: false, title: "First save by B" });
  patch({ checked: true, title: "Delayed save by B" });
  assert.equal(checkbox.checked, false, "the delayed peer patch cannot undo the click");

  checkbox.blur();
  assert.equal(postedFlag(posts[0]), "false");
});

test("a lost reply no longer protects the click after LiveView drops its refs", (t) => {
  const { checkbox, patch, posts, view } = page(t, { checked: false });
  checkbox.focus();
  checkbox.click();
  checkbox.blur();
  assert.equal(postedFlag(posts[0]), "true");
  assert.ok(checkbox.hasAttribute("data-phx-ref-lock"));

  view.dropPendingRefs();
  assert.equal(checkbox.hasAttribute("data-phx-ref-lock"), false);
  patch({ checked: false });
  assert.equal(checkbox.checked, false);
});

test("an autosave flushed by blur while disconnected stops protecting the click", (t) => {
  const { checkbox, patch, posts, view } = page(t, { checked: false });
  checkbox.focus();
  checkbox.click();
  view.channel.canPush = () => false;
  checkbox.blur();
  assert.equal(posts.length, 0);
  assert.equal(checkbox.hasAttribute("data-phx-ref-lock"), false);
  assert.equal(checkbox.checked, false, "a later form save cannot serialize the abandoned click");

  view.channel.canPush = () => true;
  patch({ checked: false });
  assert.equal(checkbox.checked, false);
});

test("an autosave whose debounce expires while disconnected also gives up the click", { timeout: 2_000 }, async (t) => {
  const { checkbox, patch, posts, view } = page(t, { checked: false });
  checkbox.click();
  const attempted = deferred();
  view.channel.canPush = () => {
    attempted.resolve();
    return false;
  };
  await attempted.promise;
  assert.equal(posts.length, 0);
  assert.equal(checkbox.checked, false);

  view.channel.canPush = () => true;
  patch({ checked: true });
  assert.equal(checkbox.checked, true);
});

test("a peer can turn off an acknowledged switch, and a later re-tick posts true", async (t) => {
  const { checkbox, patch, posts } = page(t, { checked: false });
  checkbox.focus();
  checkbox.click();
  checkbox.blur();
  assert.equal(postedFlag(posts[0]), "true");
  posts[0].acknowledge({ checked: true });
  await Promise.resolve();

  checkbox.focus();
  patch({ checked: false });
  assert.equal(checkbox.checked, false);
  checkbox.click();
  checkbox.blur();
  assert.equal(postedFlag(posts[1]), "true");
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
