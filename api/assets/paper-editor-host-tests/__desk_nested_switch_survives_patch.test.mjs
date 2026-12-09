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
const typedRows = JSON.parse(read("./fixtures/nested-switch-rows.json"));
const rowName = (index) => `doc[rows][${index}].flag`;

// ArrayFieldTest checks these row IDs and inputs against the Phoenix render.
function renderTypedRows(checked, rows) {
  return rows.map(({ id, inputs }) => `<details open id="${id}">${
    checked ? inputs.replace('data-switch-value="false"', 'checked data-switch-value="true"') : inputs
  }</details>`).join("");
}

function page(t, {
  change = "nested-change", mode = "keyed", initialRows = ["flag"], debounce = false,
  renderRows,
} = {}) {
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
  const render = (checked, rows = initialRows) => {
    const inputs = renderRows ? renderRows(checked, rows) : rows.map((row, index) => {
      const name = rowName(index);
      const id = mode === "keyed" ? row : index;
      return `<div id="row-${id}">
        <input type="hidden" name="${name}" value="false">
        <input id="flag-${id}" type="checkbox" name="${name}" value="true"
          ${change ? `phx-change="${change}"` : ""} ${checked ? "checked" : ""}
          ${debounce ? 'phx-debounce="blur"' : ""}
          data-switch-doc="post-1" data-switch-value="${checked}"
          data-switch-row='${mode === "keyless" ? "" : JSON.stringify([row])}' data-test-row="${row}">
      </div>`;
    }).join("");
    return `<form id="editor-form" phx-change="autosave" phx-auto-recover="ignore">
      <input type="text" name="doc[title]" value="Title">
      ${inputs}
    </form>`;
  };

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
    const values = new URLSearchParams(payload.value);
    posts.push({
      event: payload.event,
      target: payload.meta._target,
      checked: values.getAll(payload.meta._target).at(-1),
      values,
      reply: (checked, rows) => handlers.ok({ diff: { 0: render(checked, rows) } }),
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

  const inputAt = (index) => window.document.querySelectorAll('input[type="checkbox"]')[index];
  const checkbox = inputAt(0);
  checkbox.focus();
  const title = window.document.querySelector('input[name="doc[title]"]');
  const changeTitle = () => title.dispatchEvent(new window.Event("input", { bubbles: true }));
  return {
    checkbox, inputAt, changeTitle, posts, view, join,
    patch: (checked, rows) => view.update({ 0: render(checked, rows) }, []),
  };
}

test("a typed row's nested switch keeps its pending display through a peer's removal", async (t) => {
  const { inputAt, posts, patch } = page(t, {
    initialRows: typedRows.beforeMove, renderRows: renderTypedRows,
  });
  const target = inputAt(1);
  target.setAttribute("phx-debounce", "blur");
  target.focus();
  target.click();
  assert.equal(posts.length, 0);

  patch(false, typedRows.afterMove);
  const moved = inputAt(0);
  assert.equal(moved.name, "doc[rows][0].settings.flag");
  assert.equal(moved.checked, true, "the pending click follows the moved row");
  assert.equal(moved, target);

  moved.focus();
  moved.blur();
  assert.deepEqual(posts.map(({ target, checked }) => [target, checked]), [
    ["doc[rows][0].settings.flag", "true"],
  ]);
  assert.equal(posts[0].values.get("doc[rows][0]._key"), "target");
  posts[0].reply(true, typedRows.afterMove);
  await Promise.resolve();
  assert.equal(moved.dataset.switchValue, "true");
  assert.equal(moved.checked, true, "the save lands on the moved row");
  patch(false, typedRows.afterMove);
  assert.equal(moved.checked, false, "the pending click settles on acknowledgment");
});

test("a visibility flip from a dotted field to a nested path drops a reused switch's click", (t) => {
  const { checkbox, inputAt, posts, patch } = page(t, {
    initialRows: typedRows.beforeFlip,
    renderRows: (checked, rows) =>
      renderTypedRows(checked, rows).replace(/id="bp-switch-[\w-]+"/g, 'id="reused-switch"'),
  });
  checkbox.setAttribute("phx-debounce", "blur");
  checkbox.click();
  assert.equal(checkbox.checked, true);
  assert.equal(posts.length, 0);

  patch(false, typedRows.afterFlip);
  const revealed = inputAt(0);
  assert.equal(revealed, checkbox, "LiveView reuses the checkbox");
  assert.equal(revealed.name, "doc[settings].a.b.rows[0].settings.flag");
  assert.equal(revealed.checked, false, "the other array shows its own value");
  checkbox.blur();
  assert.equal(posts.length, 0);
});

for (const change of ["", "nested-change"]) {
  test(`an earlier reply preserves a later row-switch click (${change || "autosave"})`, async (t) => {
    const { checkbox, posts, patch } = page(t, { change });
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

for (const [operation, rows] of [
  ["removes a preceding row", ["target", "after"]],
  ["inserts a preceding row", ["inserted", "before", "target", "after"]],
  ["reorders rows", ["before", "after", "target"]],
]) {
  for (const mode of ["keyed", "keyless", "positional"]) {
    test(`an earlier reply ${operation} with a ${mode} switch pending`, async (t) => {
      const { inputAt, changeTitle, posts } = page(t, {
        change: "", mode, initialRows: ["before", "target", "after"], debounce: true,
      });
      changeTitle();
      const checkbox = inputAt(1);
      checkbox.focus();
      checkbox.click();
      assert.equal(checkbox.checked, true);
      assert.deepEqual(posts.map((post) => post.target), ["doc[title]"]);

      posts[0].reply(false, rows);
      await Promise.resolve();

      const index = rows.indexOf("target");
      const target = inputAt(index);
      assert.equal(target.dataset.testRow, "target");
      if (mode === "keyed") {
        assert.equal(target, checkbox, "the keyed checkbox moves with its row");
        assert.equal(target.checked, true, "the moved row keeps the pending click");
        assert.equal(inputAt(1).checked, false, "the server draws the switch in the former slot");
        target.focus();
        target.blur();
        assert.equal(posts[1].target, rowName(index));
        assert.equal(posts[1].checked, "true");
        posts[1].reply(false, rows);
        await Promise.resolve();
        assert.equal(target.checked, false, "the server reply settles the pending click");
      } else {
        const replacement = inputAt(1);
        assert.equal(replacement, checkbox, "LiveView reuses the checkbox in the former slot");
        assert.equal(replacement.dataset.testRow, rows[1]);
        assert.equal(replacement.checked, false, "the replacement switch shows the server value");
        assert.equal(target.checked, false);
        replacement.blur();
        assert.equal(posts.length, 1, "the abandoned click does not post a replacement row change");
      }
    });
  }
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
