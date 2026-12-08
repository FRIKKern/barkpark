import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { JSDOM } from "./jsdom.mjs";

const read = (path) => readFileSync(new URL(path, import.meta.url), "utf8");
const layout = read("../../lib/barkpark_web/layouts/root.html.heex");
const hook = layout.match(/^    Hooks\.BarkparkColorField = \{[\s\S]*?^    \};/m);
assert.ok(hook, "the layout defines BarkparkColorField");
const phoenix = read("../../priv/static/assets/phoenix.js");
const liveView = read("../../priv/static/assets/phoenix_live_view.js");

const STORED = "#112233";
const PICKED = "#445566";
const REMOTE = "#778899";

function render({ value = STORED, doc = "post-1", title = "Before" } = {}) {
  return `<form id="editor-form" phx-change="autosave">
    <input type="text" id="title" name="doc[title]" value="${title}">
    <div id="bp-color-wrap-brand" phx-hook="BarkparkColorField" data-value="${value}" data-doc="${doc}">
      <input type="hidden" name="doc[brand]" value="${value}" data-color-value phx-debounce="300">
      <input type="color" id="f-brand" value="${value || "#000000"}">
      ${value ? '<button type="button" data-color-clear>Clear</button>' : ""}
    </div>
  </form>`;
}

function page(t, initial) {
  const { window } = new JSDOM('<div id="root" data-phx-session="session"></div>', {
    runScripts: "outside-only",
    url: "http://localhost/",
  });
  t.after(() => window.close());
  const { document } = window;
  window.eval(phoenix);
  window.eval(liveView);
  const hooks = window.eval(`const Hooks = {};\n${hook[0]}\nHooks;`);
  const socket = new window.LiveView.LiveSocket("/live", window.Phoenix.Socket, { hooks });
  // Feed renders directly to the shipped LiveView client so it applies the patch and hook lifecycle.
  const view = socket.newRootView(document.getElementById("root"));
  view.onJoin({ rendered: { s: ["", ""], 0: render(initial) }, liveview_version: socket.version() });

  const form = () => document.getElementById("editor-form");
  const picker = () => document.getElementById("f-brand");
  const formData = () => new window.FormData(form());
  return {
    form,
    picker,
    formData,
    hidden: () => form().querySelector("[data-color-value]"),
    pick(value) {
      picker().focus();
      picker().value = value;
      picker().dispatchEvent(new window.Event("input", { bubbles: true }));
      picker().dispatchEvent(new window.Event("change", { bubbles: true }));
    },
    patch(opts) {
      view.update({ 0: render(opts) }, []);
    },
  };
}

test("a peer's save to another field preserves the picked color for autosave", (t) => {
  const { form, hidden, picker, pick, patch, formData } = page(t);
  const events = [];
  form().addEventListener("input", (event) => events.push(event.target));
  form().addEventListener("change", (event) => events.push(event.target));
  pick(PICKED);
  assert.equal(hidden().value, PICKED, "the hook writes the hidden input");
  picker().blur();

  patch({ title: "Saved by B" });

  const posted = formData();
  assert.equal(posted.get("doc[title]"), "Saved by B", "the peer's change was patched in");
  assert.deepEqual(posted.getAll("doc[brand]"), [PICKED], "the debounced autosave reads the edit");
  assert.equal(hidden().value, PICKED);
  assert.equal(picker().value, PICKED);
  assert.deepEqual(events, [hidden()], "only the hidden input schedules an autosave");
});

test("the server's acknowledgement releases the held color", (t) => {
  const { picker, pick, patch, formData } = page(t);
  pick(PICKED);
  patch({ value: PICKED });
  assert.equal(formData().get("doc[brand]"), PICKED);
  assert.equal(picker().value, PICKED);

  patch({ value: STORED });
  assert.equal(formData().get("doc[brand]"), STORED);
  assert.equal(picker().value, STORED);
});

test("a peer's change to the color takes effect while the picker is focused", (t) => {
  const { picker, pick, patch, formData } = page(t);
  pick(PICKED);
  patch({ value: REMOTE });
  assert.equal(formData().get("doc[brand]"), REMOTE);
  assert.equal(picker().value, REMOTE);
});

test("a pending edit does not follow a document switch with the same stored color", (t) => {
  const { picker, pick, patch, formData } = page(t);
  pick(PICKED);
  patch({ doc: "post-2" });
  assert.equal(formData().get("doc[brand]"), STORED);
  assert.equal(picker().value, STORED);

  patch({ doc: "post-1" });
  assert.equal(formData().get("doc[brand]"), STORED);
});

test("an unset field serializes empty and a clear survives an unchanged color patch", (t) => {
  const { form, picker, patch, formData } = page(t, { value: "" });
  assert.equal(formData().get("doc[brand]"), "");

  patch({ value: STORED });
  form().querySelector("[data-color-clear]").click();
  patch({ title: "Saved by B" });

  assert.equal(formData().get("doc[brand]"), "");
  assert.equal(picker().value, "#000000");
});
