// __form_remote_values.test.mjs — task-e6ef964ac2e41d5a: another editor saves
// the field this tab has focused. A LiveView patch never touches the focused
// input, so it kept the old text and the next keystroke posted it back over the
// other's words. The page now hears `bp:form-remote-values` (each changed text
// field: new value, value shown before) and sets the focused input, a select
// too, when it still shows exactly the old value.
//
// Runs the TRACKED static asset api/priv/static/assets/bp-array-focus.js under
// jsdom and dispatches the window event LiveView dispatches for a push_event.
//
// Run: node ../paper-editor-host-tests/__form_remote_values.test.mjs
import assert from "node:assert/strict";
import { JSDOM } from "./jsdom.mjs";

// The switch scenarios exercise the same form refresh through LiveView.
import "./__boolean_edit_survives_patch.test.mjs";

const dom = new JSDOM("<!doctype html><html><body></body></html>", { url: "http://localhost/" });
const { window } = dom;
for (const name of ["document", "Element", "Event", "MouseEvent", "HTMLElement", "Node", "MutationObserver"]) {
  globalThis[name] = window[name];
}
globalThis.window = window;
await import("../../priv/static/assets/bp-array-focus.js");

function mount(title, excerpt) {
  document.body.innerHTML =
    `<form id="editor-form"><input type="hidden" name="_bp_seen" value="{}">` +
    `<input type="text" name="doc[title]" value="${title}">` +
    `<textarea name="doc[excerpt]">${excerpt}</textarea></form>` +
    `<form id="other-form"><input type="text" name="doc[title]" value="${title}"></form>`;
  return {
    title: document.querySelector('#editor-form [name="doc[title]"]'),
    excerpt: document.querySelector('#editor-form [name="doc[excerpt]"]'),
    other: document.querySelector('#other-form [name="doc[title]"]'),
  };
}

const push = (values, seqs) =>
  window.dispatchEvent(
    new window.CustomEvent("phx:bp:form-remote-values", { detail: seqs ? { values, seqs } : { values } }),
  );

const seen = () => JSON.parse(document.querySelector('#editor-form [name="_bp_seen"]').value);

let failures = 0;
function check(name, fn) {
  try {
    fn();
    console.log(`PASS  ${name}`);
  } catch (error) {
    failures += 1;
    console.log(`FAIL  ${name}\n      ${error.message}`);
  }
}

check("the focused field that shows the old value takes the other's words, and keeps focus", () => {
  const { title } = mount("Fixture post A2 A5", "First");
  title.focus();
  title.setSelectionRange(18, 18);
  push({ "doc[title]": { value: "Fixture post A2 A5 B3", was: "Fixture post A2 A5" } });
  assert.equal(title.value, "Fixture post A2 A5 B3");
  assert.equal(document.activeElement, title, "focus stays");
  assert.equal(title.selectionStart, 18, "the caret stays where the person left it");
});

check("a caret after the other's change moves with the text", () => {
  const { title } = mount("Hello world", "First");
  title.focus();
  title.setSelectionRange(11, 11);
  push({ "doc[title]": { value: "Hello, big world", was: "Hello world" } });
  assert.equal(title.value, "Hello, big world");
  assert.equal(title.selectionStart, 16);
});

check("a textarea is set the same way", () => {
  const { excerpt } = mount("T", "First line");
  excerpt.focus();
  excerpt.setSelectionRange(0, 0);
  push({ "doc[excerpt]": { value: "New first line", was: "First line" } });
  assert.equal(excerpt.value, "New first line");
  assert.equal(excerpt.selectionStart, 0);
});

// task-56f93d9e467c5795: the draw kept the selection but not its
// direction, so after shift+left the next shift+arrow grew the wrong end.
for (const [name, field] of [["an input", "title"], ["a textarea", "excerpt"]]) {
  check(`${name}: a backward selection stays backward after the other's change`, () => {
    const els = mount("Hello world", "Hello world");
    const el = els[field];
    el.focus();
    el.setSelectionRange(6, 11, "backward");
    push({ [`doc[${field}]`]: { value: "Oh, Hello world", was: "Hello world" } });
    assert.equal(el.value, "Oh, Hello world");
    assert.deepEqual([el.selectionStart, el.selectionEnd], [10, 15]);
    assert.equal(el.selectionDirection, "backward");
  });
}

check("a forward selection stays forward after the other's change", () => {
  const { title } = mount("Hello world", "First");
  title.focus();
  title.setSelectionRange(6, 11, "forward");
  push({ "doc[title]": { value: "Oh, Hello world", was: "Hello world" } });
  assert.deepEqual([title.selectionStart, title.selectionEnd], [10, 15]);
  assert.equal(title.selectionDirection, "forward");
});

check("typing not yet sent (the field no longer shows the old value) is kept", () => {
  const { title } = mount("Fixture post A2 A5", "First");
  title.focus();
  title.value = "Fixture post A2 A5 A7";
  push({ "doc[title]": { value: "Fixture post A2 A5 B3", was: "Fixture post A2 A5" } });
  assert.equal(title.value, "Fixture post A2 A5 A7");
});

check("a field without focus is left to the LiveView patch", () => {
  const { title, excerpt } = mount("Old", "First");
  excerpt.focus();
  push({ "doc[title]": { value: "New", was: "Old" } });
  assert.equal(title.value, "Old");
});

check("only the editor form: a focused input of the same name elsewhere is not touched", () => {
  const { other } = mount("Old", "First");
  other.focus();
  push({ "doc[title]": { value: "New", was: "Old" } });
  assert.equal(other.value, "Old");
});

// task-165052f4fad43c1e: the desk's undo of a select leaves the focus in it,
// and a patch never sets a focused select either: another editor's later pick
// stayed out of sight until the person's next action.
const choice = (value) => {
  const box = document.createElement("div");
  box.innerHTML =
    `<select name="doc[choice]"><option value="a">Alpha</option><option value="b">Beta</option>` +
    `<option value="c">Gamma</option></select>`;
  const select = box.firstChild;
  document.getElementById("editor-form").appendChild(select);
  select.value = value;
  return select;
};

check("a focused select that shows the old option takes the other's pick, and keeps focus", () => {
  mount("T", "First");
  const select = choice("b");
  select.focus();
  push({ "doc[choice]": { value: "a", was: "b" } });
  assert.equal(select.value, "a");
  assert.equal(document.activeElement, select, "focus stays");
});

check("a focused select showing another option, or offered one it does not have, is left", () => {
  mount("T", "First");
  const select = choice("c");
  select.focus();
  push({ "doc[choice]": { value: "a", was: "b" } });
  assert.equal(select.value, "c", "the person's pick not yet sent stays");
  select.value = "b";
  push({ "doc[choice]": { value: "z", was: "b" } });
  assert.equal(select.value, "b", "no blank pick");
});

// task-35956a566dd2c862: the page reports, per free-text field, the number of
// the value it shows, so the server knows what the next post was typed from.
check("a field that shows the new value reports the new number", () => {
  const { title } = mount("Fixture post", "First");
  title.focus();
  push({ "doc[title]": { value: "Fixture post B3", was: "Fixture post" } }, { "doc[title]": [1, 2] });
  assert.deepEqual(seen(), { "doc[title]": 2, v: 2 });
});

check("an unfocused field the patch already set reports the new number", () => {
  const { title, excerpt } = mount("Fixture post", "First");
  excerpt.focus();
  title.value = "Fixture post B3";
  push({ "doc[title]": { value: "Fixture post B3", was: "Fixture post" } }, { "doc[title]": [1, 2] });
  assert.deepEqual(seen(), { "doc[title]": 2, v: 2 });
});

check("a field with typing not sent reports the value it was typed from, and keeps it", () => {
  const { title } = mount("Fixture post", "First");
  title.focus();
  title.value = "Fixture post A7";
  push({ "doc[title]": { value: "Fixture post B3", was: "Fixture post" } }, { "doc[title]": [1, 2] });
  assert.deepEqual(seen(), { "doc[title]": 1, v: 2 });
  push({ "doc[title]": { value: "Fixture post B3 B4", was: "Fixture post B3" } }, { "doc[title]": [2, 3] });
  assert.deepEqual(seen(), { "doc[title]": 1, v: 2 }, "a later value it did not take changes nothing");
});

// task-f18af43e26e46ff4: a field on another group tab (or hidden) is drawn
// later from the server's form, with the new value: that is its number.
check("a field not drawn reports the new number, and the next one too", () => {
  mount("Fixture post", "First");
  push({ "doc[kicker]": { value: "K B", was: "K" } }, { "doc[kicker]": [1, 2] });
  assert.deepEqual(seen(), { "doc[kicker]": 2, v: 2 });
  push({ "doc[kicker]": { value: "K B2", was: "K B" } }, { "doc[kicker]": [2, 3] });
  assert.deepEqual(seen(), { "doc[kicker]": 3, v: 2 });
});

// task-f18af43e26e46ff4: `v` tells the server this copy of the file numbers
// every value it shows, so a post with no number may be merged. Typing in
// the editor form writes it before LiveView reads the form; nothing else does.
check("typing in the editor form marks _bp_seen with v, and keeps its numbers", () => {
  const { title, other } = mount("Fixture post", "First");
  other.dispatchEvent(new window.Event("input", { bubbles: true }));
  assert.deepEqual(seen(), {}, "another form's typing writes nothing");
  push({ "doc[title]": { value: "Fixture post B3", was: "Fixture post" } }, { "doc[title]": [1, 2] });
  document.querySelector('#editor-form [name="_bp_seen"]').value = JSON.stringify({ "doc[title]": 2 });
  title.dispatchEvent(new window.Event("input", { bubbles: true }));
  assert.deepEqual(seen(), { "doc[title]": 2, v: 2 });
});

check("a push without numbers (not free text) reports nothing", () => {
  mount("Old", "First");
  push({ "doc[title]": { value: "New", was: "Old" } });
  assert.deepEqual(seen(), {});
});

// task-4fc7383b936f606a: a connected mount sends each free-text field its
// stored value (`bp:form-born`). A page that rejoined keeps its _bp_seen.
const born = (values, seqs) =>
  window.dispatchEvent(new window.CustomEvent("phx:bp:form-born", { detail: { values, seqs } }));

check("born: a field showing the stored value takes its number, and nothing is drawn", () => {
  const { title } = mount("Fixture post B3", "First");
  born({ "doc[title]": "Fixture post B3" }, { "doc[title]": 9 });
  assert.equal(title.value, "Fixture post B3");
  assert.deepEqual(seen(), { "doc[title]": 9, v: 2 });
});

check("born: a field showing typing done while away, with no number, reports 0 and keeps the typing", () => {
  const { title } = mount("Fixture post A7", "First");
  title.focus();
  born({ "doc[title]": "Fixture post B3" }, { "doc[title]": 9 });
  assert.equal(title.value, "Fixture post A7", "the typing stays");
  assert.deepEqual(seen(), { "doc[title]": 0, v: 2 });
});

check("born: a field with the old socket's number keeps it when it does not show the value", () => {
  const { title } = mount("Fixture post A7", "First");
  document.querySelector('#editor-form [name="_bp_seen"]').value = JSON.stringify({ "doc[title]": 4, v: 2 });
  born({ "doc[title]": "Fixture post B3" }, { "doc[title]": 9 });
  assert.deepEqual(seen(), { "doc[title]": 4, v: 2 });
});

check("born: a field not drawn takes the number; a textarea compares its line breaks as \\n", () => {
  mount("T", "one\ntwo");
  born({ "doc[kicker]": "K", "doc[excerpt]": "one\r\ntwo" }, { "doc[kicker]": 5, "doc[excerpt]": 6 });
  assert.deepEqual(seen(), { "doc[kicker]": 5, "doc[excerpt]": 6, v: 2 });
});

// task-727f65fc259d0c7b: a stale field put back to the store is drawn the
// stored value though it is not focused; anything else is left to the patch.
check("draw: an input not focused, still showing was, takes the value", () => {
  const { title, excerpt } = mount("one two three", "E");
  excerpt.focus();
  push({ "doc[title]": { value: "one twB three", was: "one two three", draw: true } });
  assert.equal(title.value, "one twB three");
});

check("draw: an input showing something else keeps it", () => {
  const { title, excerpt } = mount("one twA three", "E");
  excerpt.focus();
  push({ "doc[title]": { value: "one twB three", was: "one two three", draw: true } });
  assert.equal(title.value, "one twA three");
});

check("draw: a textarea compares its line breaks as \\n", () => {
  const { title, excerpt } = mount("T", "one\ntwo");
  title.focus();
  push({ "doc[excerpt]": { value: "one\nB", was: "one\r\ntwo", draw: true } });
  assert.equal(excerpt.value, "one\nB");
});

check("no draw flag: an input not focused is left to the patch", () => {
  const { title, excerpt } = mount("one two three", "E");
  excerpt.focus();
  push({ "doc[title]": { value: "one twB three", was: "one two three" } });
  assert.equal(title.value, "one two three");
});

// task-f75673bec30873e6 (#28833 review, N2): a value drawn into a field
// while it composes (IME) made the composition commit again (かかき).
check("IME: a composing input is not drawn; after compositionend it is", () => {
  const { title } = mount("one two", "E");
  title.focus();
  title.dispatchEvent(new window.CompositionEvent("compositionstart", { bubbles: true, data: "" }));
  title.value = "one twか";
  push({ "doc[title]": { value: "ONE twか", was: "one twか" } });
  assert.equal(title.value, "one twか");
  title.dispatchEvent(new window.CompositionEvent("compositionend", { bubbles: true, data: "か" }));
  push({ "doc[title]": { value: "ONE twか", was: "one twか" } });
  assert.equal(title.value, "ONE twか");
});

check("IME: a composing input keeps the number of the value it was typed from", () => {
  const { title } = mount("one two", "E");
  title.focus();
  title.dispatchEvent(new window.CompositionEvent("compositionstart", { bubbles: true, data: "" }));
  title.value = "one twか";
  push({ "doc[title]": { value: "ONE twか", was: "one twか" } }, { "doc[title]": [7, 8] });
  assert.equal(seen()["doc[title]"], 7);
  title.dispatchEvent(new window.CompositionEvent("compositionend", { bubbles: true, data: "か" }));
});

// task-fce4b6031c92c857: an autosave's buffer took another editor's row
// string (`RemoteValues.push_rows/3`). The row input is named by its index
// and read as any other: the focused one takes the value only while it
// shows exactly `was`, and typing in it is never touched.
function mountRow(note) {
  document.body.innerHTML =
    `<form id="editor-form"><input type="hidden" name="_bp_seen" value='{"doc[rows][2].note":1,"v":2}'>` +
    `<input type="hidden" name="doc[rows][2]._key" value="r3">` +
    `<input type="text" name="doc[rows][2].note" value="${note}"></form>`;
  return document.querySelector('#editor-form [name="doc[rows][2].note"]');
}

check("row string: the focused input still showing was takes the value, the caret kept", () => {
  const note = mountRow("nr3 tail");
  note.focus();
  note.setSelectionRange(3, 3);
  push({ "doc[rows][2].note": { value: "B3 tail", was: "nr3 tail" } }, { "doc[rows][2].note": [1, 2] });
  assert.equal(note.value, "B3 tail");
  assert.equal(document.activeElement, note, "focus stays");
  assert.equal(note.selectionStart, 2, "the caret stays at the end of the changed word");
  assert.deepEqual(seen(), { "doc[rows][2].note": 2, v: 2 });
});

check("row string: a focused input with typing is never touched, and keeps the number it was typed from", () => {
  const note = mountRow("nr3");
  note.focus();
  note.value = "nr3X";
  note.setSelectionRange(4, 4);
  push({ "doc[rows][2].note": { value: "B3", was: "nr3" } }, { "doc[rows][2].note": [1, 2] });
  assert.equal(note.value, "nr3X", "the typing stays");
  assert.equal(note.selectionStart, 4);
  assert.deepEqual(seen(), { "doc[rows][2].note": 1, v: 2 });
});

window.close();
if (failures) {
  console.log(`\n${failures} check(s) failed`);
  process.exit(1);
}
console.log("\nform remote values: all checks passed");
