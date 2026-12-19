// __tags_enter_keys.test.mjs — the Enter path of a desk tags field
// (task-a0c1e397de0a4524, #26959).
//
// Runs the TRACKED static asset api/priv/static/assets/bp-desk-tags.js in a
// node vm, on a box shaped like TagsField's render, and presses keys on its
// input. Enter adds the trimmed text as one `array_op` `add_tag` push named
// for the document; the Enter that commits an IME's word (`isComposing`, or
// Safari's keyCode 229) adds nothing and leaves the word in the input.
//
// No jsdom: a handful of stand-in elements answer the calls the script makes,
// so the required Elixir gate can run this file with plain node
// (`BarkparkWeb.Static.BpDeskTagsJsTest`). The paper-editor workflow lists
// its host tests by name, and its `__desk*` guard would red on a desk file it
// does not run; this one is named outside that pattern for that reason.
//
// Run: node api/assets/paper-editor-host-tests/__tags_enter_keys.test.mjs
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import vm from "node:vm";

const SOURCE = readFileSync(new URL("../../priv/static/assets/bp-desk-tags.js", import.meta.url), "utf8");
const MARK = '["test","post","p1"]';

// One page: a desk root (with `bpPush` when `desk`), a tags box, its input and
// its hidden add button. Returns what was pushed and clicked.
function page(source, { desk = true, readOnly = false } = {}) {
  const listeners = {};
  const pushes = [];
  const clicks = [];

  const add = {
    value: "",
    attrs: {
      "phx-click": "array_op",
      "phx-value-action": "add_tag",
      "phx-value-field": "tags",
      "phx-value-path": ""
    },
    getAttribute(name) {
      return Object.prototype.hasOwnProperty.call(this.attrs, name) ? this.attrs[name] : null;
    },
    click() {
      clicks.push(this.value);
    }
  };
  const box = {
    querySelector(sel) {
      if (sel === "button[data-tags-add]") return add;
      if (sel === "input.tags-input") return input;
      return null;
    }
  };
  const root = desk
    ? {
        bpPush(event, payload) {
          // Plain data from this realm: the payload is built in the vm's.
          pushes.push(JSON.parse(JSON.stringify({ event, payload })));
        }
      }
    : null;
  const input = {
    nodeType: 1,
    value: "",
    readOnly,
    matches: (sel) => sel === "input.tags-input",
    closest(sel) {
      if (sel === "[data-tags-box]") return box;
      if (sel === "[data-desk-tags]") return root;
      return null;
    },
    focus() {}
  };

  const document = {
    activeElement: null,
    addEventListener(type, fn) {
      (listeners[type] ||= []).push(fn);
    }
  };
  const window = { BarkparkDocMark: () => MARK };
  const ctx = vm.createContext({ window, document });
  vm.runInContext(source, ctx);

  function key(text, init) {
    input.value = text;
    const ev = { key: "Enter", isComposing: false, keyCode: 13, target: input, prevented: false, ...init };
    ev.preventDefault = () => {
      ev.prevented = true;
    };
    for (const fn of listeners.keydown || []) fn(ev);
    return ev;
  }

  return { key, input, pushes, clicks, listeners };
}

const pushed = (value) => ({
  event: "array_op",
  payload: { action: "add_tag", field: "tags", path: "", value, _bp_doc: MARK }
});

function checks(source) {
  {
    const p = page(source);
    assert.equal((p.listeners.keydown || []).length, 1, "bp-desk-tags.js listens for keydown");
  }

  {
    const p = page(source);
    const ev = p.key("  alpha ");
    assert.deepEqual(p.pushes, [pushed("alpha")], "Enter adds the trimmed tag as one array_op add_tag push");
    assert.equal(p.input.value, "", "the input is emptied for the next tag");
    assert.equal(ev.prevented, true, "Enter never submits a form");
  }

  {
    const p = page(source);
    p.key("one");
    p.key("two");
    p.key("three");
    assert.deepEqual(p.pushes, [pushed("one"), pushed("two"), pushed("three")], "fast Enters each push, in order");
  }

  {
    // An IME (Japanese, Chinese, Korean) commits its word with Enter.
    const p = page(source);
    const ev = p.key("にほん", { isComposing: true, keyCode: 229 });
    assert.deepEqual(p.pushes, [], "the IME's Enter adds nothing");
    assert.deepEqual(p.clicks, [], "the IME's Enter presses nothing");
    assert.equal(p.input.value, "にほん", "the IME's word stays in the input");
    assert.equal(ev.prevented, false, "the IME's Enter is left to the IME");
  }

  {
    // Standard composing Enter (isComposing: true with normal Enter keyCode 13).
    const p = page(source);
    const ev = p.key("かな", { isComposing: true, keyCode: 13 });
    assert.deepEqual(p.pushes, [], "a composing Enter (isComposing: true, keyCode 13) adds nothing");
    assert.deepEqual(p.clicks, [], "a composing Enter presses nothing");
    assert.equal(p.input.value, "かな", "the composing word stays in the input");
    assert.equal(ev.prevented, false, "a composing Enter is left to the IME");
  }

  {
    // Safari says keyCode 229 with isComposing already false.
    const p = page(source);
    p.key("中文", { isComposing: false, keyCode: 229 });
    assert.deepEqual(p.pushes, [], "Safari's IME Enter (keyCode 229) adds nothing");
    assert.equal(p.input.value, "中文");
  }

  {
    // After the IME's Enter, a plain Enter adds the word.
    const p = page(source);
    p.key("한국", { isComposing: true, keyCode: 229 });
    p.key(p.input.value);
    assert.deepEqual(p.pushes, [pushed("한국")], "a plain Enter after the IME's adds the word once");
  }

  {
    const p = page(source);
    p.key("   ");
    assert.deepEqual(p.pushes, [], "a blank input adds nothing");
  }

  {
    const p = page(source);
    p.key("alpha", { key: "a", keyCode: 65 });
    assert.deepEqual(p.pushes, [], "a letter is typed, not added");
    assert.equal(p.input.value, "alpha");
  }

  {
    const p = page(source, { readOnly: true });
    p.key("alpha");
    assert.deepEqual(p.pushes, [], "a read-only field adds nothing");
  }

  {
    // Without the desk's hook, the hidden add button is pressed with the text.
    const p = page(source, { desk: false });
    p.key(" beta ");
    assert.deepEqual(p.clicks, ["beta"], "without bpPush, the add button is pressed with the trimmed text");
    assert.equal(p.input.value, "");
  }
}

checks(SOURCE);

// CONTROLS: the checks can fail. Dropping either IME guard independently or
// dropping the Enter handler must make the checks red.
const noIsComposing = SOURCE.replace(" || e.isComposing", "");
assert.notEqual(noIsComposing, SOURCE, "control: e.isComposing guard was found in bp-desk-tags.js");
assert.throws(() => checks(noIsComposing), /isComposing/, "control: without e.isComposing the checks red");

const noKeyCode229 = SOURCE.replace(" || e.keyCode === 229", "");
assert.notEqual(noKeyCode229, SOURCE, "control: e.keyCode === 229 guard was found in bp-desk-tags.js");
assert.throws(() => checks(noKeyCode229), /keyCode 229/, "control: without keyCode 229 the checks red");

const noEnter = SOURCE.replace('document.addEventListener("keydown", onKey, true);', "");
assert.notEqual(noEnter, SOURCE, "control: the keydown listener was found in bp-desk-tags.js");
assert.throws(() => checks(noEnter), assert.AssertionError, "control: without the Enter handler the checks red");

console.log("desk tags Enter: all checks passed (Enter adds; IME Enter does not; 3 controls red)");
