import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { JSDOM, VirtualConsole } from "./jsdom.mjs";

const read = (path) => readFileSync(new URL(path, import.meta.url), "utf8");
const phoenix = read("../../priv/static/assets/phoenix.js");
const liveView = read("../../priv/static/assets/phoenix_live_view.js");
const pendingSwitch = read("../../priv/static/assets/bp-pending-switch.js");
const layout = read("../../lib/barkpark_web/layouts/root.html.heex");
const patchHook = layout.match(/onBeforeElUpdated: (\(fromEl, toEl\) => \{[\s\S]*?\n        \}),/)[1];
const name = "doc[rows][0].flag";

function page(t, change = "nested-change") {
  const { window } = new JSDOM('<div id="root" data-phx-session="session"></div>', {
    runScripts: "outside-only",
    url: "http://localhost/",
    virtualConsole: new VirtualConsole(),
  });
  t.after(() => window.close());
  window.CSS = { escape: (value) => value };
  window.eval(phoenix);
  window.eval(liveView);
  window.eval(pendingSwitch);

  const socket = new window.LiveView.LiveSocket("/live", window.Phoenix.Socket, {
    dom: { onBeforeElUpdated: window.eval(`(${patchHook})`) },
  });
  window.BarkparkTrackSwitchDebounce(socket);
  const view = socket.newRootView(window.document.getElementById("root"));
  const render = (checked) =>
    `<form id="editor-form" phx-change="autosave" phx-auto-recover="ignore">
      <input type="text" name="doc[title]" value="Title">
      <input type="hidden" name="${name}" value="false">
      <input id="flag" type="checkbox" name="${name}" value="true"
        ${change ? `phx-change="${change}"` : ""} ${checked ? "checked" : ""}
        data-switch-doc="post-1" data-switch-value="${checked}">
    </form>`;

  const join = (checked) => {
    view.onJoin({ rendered: { s: ["", ""], 0: render(checked) }, liveview_version: socket.version() });
  };
  join(false);
  view.channel.canPush = () => true;
  socket.bindForms();
  const posts = [];
  view.channel.push = (kind, payload) => {
    assert.equal(kind, "event");
    const handlers = {};
    posts.push({
      event: payload.event,
      checked: new URLSearchParams(payload.value).getAll(name).at(-1),
      reply: (checked) => handlers.ok({ diff: { 0: render(checked) } }),
      fail: () => handlers.error({ reason: "test refused the push" }),
    });
    const push = {
      receive(status, callback) {
        handlers[status] = callback;
        return push;
      },
    };
    return push;
  };

  const checkbox = window.document.getElementById("flag");
  checkbox.focus();
  return { checkbox, posts, view, join, patch: (checked) => view.update({ 0: render(checked) }, []) };
}

for (const change of ["", "nested-change"]) {
  test(`an earlier reply preserves a later row-switch click (${change || "autosave"})`, async (t) => {
    const { checkbox, posts, patch } = page(t, change);
    checkbox.click();
    checkbox.click();
    assert.deepEqual(posts.map((post) => post.checked), ["true", "false"]);
    assert.ok(posts.every((post) => post.event === (change || "autosave")));

    posts[0].reply(true);
    await Promise.resolve();
    assert.equal(checkbox.checked, false, "the earlier reply cannot redraw the second click");

    posts[1].reply(false);
    await Promise.resolve();
    patch(true);
    assert.equal(checkbox.checked, true, "a peer's later value applies after acknowledgment");
  });
}

test("a nested click gives way to the server value on rejoin", (t) => {
  const { checkbox, posts, join } = page(t);
  checkbox.click();
  assert.equal(checkbox.checked, true);
  assert.equal(posts.length, 1);

  join(false);
  assert.equal(checkbox.checked, false);
  assert.equal(posts.length, 1, "the abandoned click is not posted again on rejoin");
});

test("a nested click that cannot push returns to the server value", (t) => {
  const { checkbox, posts, view } = page(t);
  view.channel.canPush = () => false;

  checkbox.click();
  assert.equal(posts.length, 0);
  assert.equal(checkbox.checked, false);
});

test("a nested click whose push fails returns to the server value", async (t) => {
  const { checkbox, posts, patch } = page(t);
  checkbox.click();
  assert.equal(posts.length, 1);
  assert.equal(checkbox.checked, true);
  posts[0].fail();
  await new Promise((resolve) => setImmediate(resolve));

  assert.equal(checkbox.hasAttribute("data-phx-ref-lock"), false);
  assert.equal(checkbox.checked, false);
  patch(true);
  assert.equal(checkbox.checked, true);
});
