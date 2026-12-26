// What LiveView sends for a paper's field forms when the page joins again: every
// input of a form that has an input without a `phx-change` of its own, and before
// each input nobody has typed in an empty `_unused_` name. Those names are not
// fields (`PaperFieldBlock`).
//
// Runs the shipped phoenix.js and phoenix_live_view.js under jsdom, lets the page
// join twice, and reads the message LiveView gives the channel. The forms and the
// posts are in fixtures/paper-field-forms.json. The server's test
// (paper_field_input_names_test.exs) holds the same file against the forms it
// draws, and against the posts it makes of them.
// Run: node ../paper-editor-host-tests/__paper_field_names.test.mjs
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { JSDOM } from "./jsdom.mjs";

const read = (path) => readFileSync(new URL(path, import.meta.url), "utf8");
const assets = ["phoenix.js", "phoenix_live_view.js"].map((name) => read(`../../priv/static/assets/${name}`));
const forms = JSON.parse(read("./fixtures/paper-field-forms.json"));

const control = ({ type, name, value, own_change: own, checked }) => {
  const change = own ? ' phx-change="inner-change"' : "";
  return type === "textarea"
    ? `<textarea name="${name}"${change}>${value}</textarea>`
    : `<input type="${type}" name="${name}" value="${value}"${change}${checked ? " checked" : ""}>`;
};

// A joined page with one field block, a component as on the server, and the
// messages its channel is given.
function page(t, controls) {
  const { window } = new JSDOM('<div id="root" data-phx-main data-phx-session="session"></div>', {
    runScripts: "outside-only",
    pretendToBeVisual: true,
    url: "http://localhost/",
  });
  t.after(() => window.close());
  for (const source of assets) window.eval(source);
  // jsdom has no `CSS`, and no id here needs escaping.
  window.CSS = { escape: String };

  const liveSocket = new window.LiveView.LiveSocket("/live", window.Phoenix.Socket, {});
  const view = liveSocket.newRootView(window.document.getElementById("root"));
  const block =
    '<div><form id="fields" phx-change="inner-change" phx-target="1">' +
    `${controls.map(control).join("")}</form></div>`;
  const join = () =>
    view.onJoin({
      rendered: { s: ["<div>", "</div>"], 0: 1, c: { 1: { s: [block], r: 1 } } },
      liveview_version: liveSocket.version(),
    });
  join();

  const sent = [];
  view.channel.canPush = () => true;
  view.channel.push = (event, payload) => {
    sent.push({ event, payload });
    const push = { receive: () => push };
    return push;
  };
  liveSocket.main = view;
  liveSocket.bindForms();

  // LiveView marks an input it hears an `input` event from. The block's own hook
  // (`BarkparkFieldBridge`) stops the event at the form, so there it hears none.
  const type = (name, value, heard) => {
    const input = window.document.querySelector(`[name="${name}"]`);
    if (!heard) input.form.addEventListener("input", (e) => e.stopPropagation(), { once: true });
    input.value = value;
    input.dispatchEvent(new window.Event("input", { bubbles: true }));
  };
  const joinAgain = () => {
    sent.length = 0;
    join();
    return sent;
  };
  return { type, joinAgain };
}

for (const [block, { controls, posts }] of Object.entries(forms)) {
  for (const { typed, heard, sent: expected } of posts) {
    const words = Object.entries(typed);
    const what = words.length ? `${JSON.stringify(typed)} typed, ${heard ? "" : "not "}heard` : "nothing typed";

    test(`${block}, ${what}: ${expected ? "sent whole" : "nothing sent"} when the page joins again`, (t) => {
      const { type, joinAgain } = page(t, controls);
      for (const [name, value] of words) type(name, value, heard);
      const sent = joinAgain();

      if (!expected) {
        assert.equal(sent.length, 0);
        return;
      }
      assert.equal(sent.length, 1);
      const [{ event, payload }] = sent;
      assert.equal(event, "event");
      assert.equal(payload.type, "form");
      assert.equal(payload.event, "inner-change");
      assert.equal(payload.cid, 1);
      assert.deepEqual([...new URLSearchParams(payload.value)], expected);
    });
  }
}

test("the forms cover typed and untyped inputs, and a form that is not sent", () => {
  const posts = Object.values(forms).flatMap((form) => form.posts);
  assert.ok(posts.some((post) => post.heard));
  assert.ok(posts.some((post) => post.sent === null));
  assert.ok(posts.filter((post) => post.sent).length >= 6);
});
