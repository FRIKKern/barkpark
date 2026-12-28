import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import vm from "node:vm";

const source = readFileSync(new URL("../../priv/static/assets/bp-chat-composer.js", import.meta.url), "utf8");

// Run the shipped hook with just the DOM operations used by the slash menu.
class Element extends EventTarget {
  children = [];
  style = {};
  attrs = {};
  appendChild(child) { this.children.push(child); }
  setAttribute(key, value) { this.attrs[key] = value; }
  getAttribute(key) { return this.attrs[key]; }
  set textContent(value) { this.children = []; this.text = value; }
  get textContent() { return this.text || this.children.map((c) => c.textContent).join(""); }
  focus() {}
}

const original = ["/help", "/ship", "/show"];

for (const [scenario, commands, filter, expected] of [
  ["server refresh", original, "/", "/show"],
  ["selected command moves", ["/ship", "/show", "/help"], "/", "/show"],
  ["selected command disappears", ["/ship", "/help", "/start"], "/", "/ship"],
  ["new filter still matches the old choice", original, "/s", "/ship"],
]) {
  test(scenario, () => {
    const window = {};
    const document = Object.assign(new EventTarget(), { createElement: () => new Element() });
    vm.runInNewContext(source, { window, document, Event });
    const form = new Element();
    const input = new Element();
    const menu = new Element();
    menu.hidden = true;
    form.querySelector = (id) => ({ "#chat-composer": input, "#chat-slash-menu": menu })[id];
    const sent = [];
    form.requestSubmit = () => sent.push(input.value);
    const vocabulary = (names) =>
      form.setAttribute("data-commands", JSON.stringify(names.map((name) => ({ name }))));
    const type = (value) => {
      input.value = value;
      input.dispatchEvent(new Event("input"));
    };
    const press = (key) =>
      input.dispatchEvent(Object.assign(new Event("keydown", { cancelable: true }), { key }));

    vocabulary(original);
    const hook = Object.assign({ el: form }, window.BarkparkChatComposer);
    hook.mounted();
    type("/");
    press("ArrowDown");
    press("ArrowDown");
    assert.equal(menu.children[2].getAttribute("aria-selected"), "true");

    if (filter !== "/") {
      type(filter);
      assert.equal(menu.children[0].getAttribute("aria-selected"), "true");
    }
    vocabulary(commands);
    hook.updated();
    assert.equal(menu.hidden, false);
    const selected = menu.children.filter((row) => row.getAttribute("aria-selected") === "true");
    const highlighted = menu.children.filter((row) => row.style.cssText.includes("var(--primary-soft)"));
    assert.equal(selected.length, 1);
    assert.equal(highlighted.length, 1);
    assert.equal(highlighted[0], selected[0]);
    assert.equal(input.getAttribute("aria-activedescendant"), selected[0].id);
    press("Enter");
    assert.deepEqual(sent, [expected]);
    assert.equal(selected[0].textContent, expected);
    hook.destroyed();
  });
}
