// __desk_datetime_text.test.mjs: a date-time field on the desk
// (`Fields.DeskDatetime`): the text box of bp-datetime-field.js's text mode,
// the TanStack Studio's DateTimeInput (J31, WP4).
//
//   * The box shows the stored instant in local time, "2026-09-06 11:00",
//     with an example as its placeholder.
//   * A typed date commits on Enter or on leaving the box, stored as
//     toISOString writes it; a typo is marked, an alert says the format, and
//     nothing posts; an emptied box posts "".
//   * Only the hidden input's events reach the form.
//   * Only a typed change is written: a box that only has the focus shows
//     another editor's value, and leaving it writes nothing.
//
// Runs the TRACKED static asset bp-datetime-field.js under jsdom, in Oslo
// time. Rebuilt from #27657 (never merged) on today's main.
//
// Run: node ../paper-editor-host-tests/__desk_datetime_text.test.mjs
process.env.TZ = "Europe/Oslo";

import assert from "node:assert/strict";
import { JSDOM } from "./jsdom.mjs";

const dom = new JSDOM("<!doctype html><html><head></head><body></body></html>", {
  url: "http://localhost/w/a/p/b/d/production/studio/_desk/post;post-05",
});
const { window } = dom;
globalThis.window = window;
globalThis.document = window.document;
globalThis.Event = window.Event;
await import("../../priv/static/assets/bp-datetime-field.js");

const doc = window.document;
const STRINGS = JSON.stringify({
  example: "e.g. %{example}",
  invalid: "Not a valid date. Use the format %{format}.",
});

function mount(value) {
  doc.body.innerHTML =
    `<form id="editor-form"><div id="bp-dt-wrap-publishedAt" class="bp-datetime-field datetime" data-value="${value}" data-doc="post-05" data-locale="en" data-strings='${STRINGS}'>` +
    `<input type="hidden" name="doc[publishedAt]" value="${value}" data-datetime-value>` +
    `<div id="bp-dt-pick-publishedAt" phx-update="ignore" class="bp-datetime-picker"><div class="datetime-box">` +
    `<input type="text" id="publishedAt" data-datetime-text>` +
    `</div><p class="field-error" role="alert" hidden data-datetime-error></p></div></div>` +
    `<button type="button" id="after">after</button></form>`;
  const el = doc.getElementById("bp-dt-wrap-publishedAt");
  const hook = Object.create(window.BarkparkDatetimeFieldHook);
  hook.el = el;
  hook.mounted();
  const posts = [];
  doc.getElementById("editor-form").addEventListener("input", (e) => posts.push(e.target.name || e.target.tagName));
  return {
    hook,
    el,
    posts,
    text: doc.getElementById("publishedAt"),
    hidden: el.querySelector("[data-datetime-value]"),
    error: el.querySelector("[data-datetime-error]"),
  };
}

const press = (el, key, init = {}) => {
  const e = new window.KeyboardEvent("keydown", { key, bubbles: true, cancelable: true, ...init });
  el.dispatchEvent(e);
  return e;
};
const leave = (el) => el.dispatchEvent(new window.FocusEvent("focusout", { bubbles: true }));
const type = (el, value) => {
  el.value = value;
  el.dispatchEvent(new window.Event("input", { bubbles: true }));
};
// What a LiveView patch does when the server holds a new value: the hidden
// input and the wrapper's data-value change, then the hook's updated() runs.
const remote = (f, value) => {
  f.hidden.value = value;
  f.el.setAttribute("data-value", value);
  f.hook.updated();
};

// The box shows local time, with an example as its placeholder.
{
  const f = mount("2026-09-06T09:00:00Z");
  assert.equal(f.text.value, "2026-09-06 11:00", "the stored instant in Oslo time");
  assert.match(f.text.placeholder, /^e\.g\. \d{4}-\d{2}-\d{2} \d{2}:\d{2}$/, "the placeholder is an example");
  assert.equal(mount("").text.value, "", "nothing stored, an empty box");
}

// Typing: commits on leaving the box; a typo posts nothing; empty clears.
{
  const f = mount("2026-09-06T09:00:00Z");
  f.text.focus();
  type(f.text, "2026-12-24 18:3");
  assert.equal(f.posts.length, 0, "the box's own input never reaches the form");
  type(f.text, "2026-12-24 18:30");
  leave(f.text);
  assert.equal(f.hidden.value, "2026-12-24T17:30:00.000Z", "a typed date is stored at leaving");
  assert.deepEqual(f.posts, ["doc[publishedAt]"]);
  assert.equal(f.text.value, "2026-12-24 18:30");

  type(f.text, "2026-13-40 10:00");
  leave(f.text);
  assert.equal(f.hidden.value, "2026-12-24T17:30:00.000Z", "a typo is not stored");
  assert.equal(f.posts.length, 1);
  assert.ok(f.el.hasAttribute("data-invalid"));
  assert.equal(f.text.getAttribute("aria-invalid"), "true");
  assert.equal(f.error.hidden, false);
  assert.equal(f.error.textContent, "Not a valid date. Use the format 2026-09-06 11:00.");

  for (const bad of ["2026-02-30 10:00", "2026-09-06 24:00", "2026-09-06 11:75", "tomorrow", "2026-09-06"]) {
    type(f.text, bad);
    leave(f.text);
    assert.equal(f.posts.length, 1, `${bad}: nothing posts`);
    assert.ok(f.el.hasAttribute("data-invalid"), `${bad}: marked`);
  }

  // A year below 1000 is a typo: JS Date reads 0-99 as 1900-1999, and
  // "0026-09-06" must never be stored as 1926.
  for (const bad of ["0026-09-06 10:00", "0000-01-01 00:30", "0001-09-06 10:00", "0099-09-06 10:00", "0999-09-06 10:00"]) {
    type(f.text, bad);
    leave(f.text);
    assert.equal(f.hidden.value, "2026-12-24T17:30:00.000Z", `${bad}: not stored`);
    assert.equal(f.posts.length, 1, `${bad}: nothing posts`);
    assert.ok(f.el.hasAttribute("data-invalid"), `${bad}: marked`);
    assert.equal(window.BarkparkDatetime.fromText(bad), null, `${bad}: not read as a date`);
  }
  assert.equal(window.BarkparkDatetime.fromText("1000-01-01 12:00").getFullYear(), 1000, "year 1000 reads as itself");
  assert.equal(window.BarkparkDatetime.fromText("2026-09-06 10:00").toISOString(), "2026-09-06T08:00:00.000Z");

  type(f.text, "2026-12-25 08:00");
  assert.ok(press(f.text, "Enter").defaultPrevented, "Enter commits");
  assert.equal(f.hidden.value, "2026-12-25T07:00:00.000Z");
  assert.ok(!f.el.hasAttribute("data-invalid"), "the mark goes");
  assert.equal(f.error.hidden, true);
  assert.equal(f.text.getAttribute("aria-invalid"), null);

  type(f.text, "");
  leave(f.text);
  assert.equal(f.hidden.value, "", "an emptied box clears the field");
  assert.equal(f.posts.length, 3);

  // An untouched box posts nothing, on leaving or on Enter.
  const g = mount("2026-09-06T09:00:00Z");
  leave(g.text);
  press(g.text, "Enter");
  assert.equal(g.posts.length, 0);
}

// Another editor's date while the box only has the focus: the box shows it,
// and leaving the box writes nothing. Only a typed change is written.
{
  const f = mount("2026-09-06T09:00:00.000Z");
  f.text.focus();
  remote(f, "2026-10-10T08:10:00Z");
  assert.equal(f.text.value, "2026-10-10 10:10", "the focused, untyped box shows the new value");
  leave(f.text);
  assert.equal(f.hidden.value, "2026-10-10T08:10:00Z", "the other editor's date stays");
  assert.equal(f.posts.length, 0, "leaving an untyped box posts nothing");

  // Typing, then a remote value: the typed text stays and is written.
  type(f.text, "2026-11-01 12:00");
  remote(f, "2026-10-11T08:10:00Z");
  assert.equal(f.text.value, "2026-11-01 12:00", "the box keeps what is being typed");
  leave(f.text);
  assert.equal(f.hidden.value, "2026-11-01T11:00:00.000Z");
  assert.deepEqual(f.posts, ["doc[publishedAt]"]);

  // After the write, the box follows the server again.
  f.text.focus();
  remote(f, "2026-12-01T08:00:00Z");
  assert.equal(f.text.value, "2026-12-01 09:00");
}

// Typing that ends on the text the box showed is no change: a key, then
// Backspace; or a key, then the browser's undo. Another editor's date then
// arrives; it is shown, and leaving the box writes nothing.
for (const how of ["Backspace", "undo"]) {
  const f = mount("2026-09-06T09:00:00.000Z");
  f.text.focus();
  const shown = f.text.value;
  type(f.text, shown + "5");
  if (how === "undo") {
    f.text.value = shown;
    f.text.dispatchEvent(new window.InputEvent("input", { bubbles: true, inputType: "historyUndo" }));
  } else {
    type(f.text, shown);
  }
  remote(f, "2026-10-10T08:10:00Z");
  assert.equal(f.text.value, "2026-10-10 10:10", `${how}: the box shows the other editor's date`);
  leave(f.text);
  assert.equal(f.hidden.value, "2026-10-10T08:10:00Z", `${how}: the other editor's date stays`);
  assert.equal(f.posts.length, 0, `${how}: nothing posts`);
}

// A typo, then a redraw while the box is not focused: the box shows the
// stored date again and the mark goes.
{
  const f = mount("2026-09-06T09:00:00Z");
  f.text.focus();
  type(f.text, "2026-13-40 10:00");
  leave(f.text);
  f.text.blur();
  assert.ok(f.el.hasAttribute("data-invalid"));
  f.hook.updated();
  assert.equal(f.text.value, "2026-09-06 11:00", "the box shows the stored date");
  assert.ok(!f.el.hasAttribute("data-invalid"), "the mark goes");
  assert.equal(f.error.hidden, true, "the alert goes");
}

// The static render (before LiveView connects) fills the box too.
{
  doc.body.innerHTML =
    `<div class="bp-datetime-field datetime"><input type="hidden" value="2026-09-06T09:00:00Z" data-datetime-value>` +
    `<input type="text" data-datetime-text></div>`;
  window.BarkparkDatetime.fillStatic(doc);
  assert.equal(doc.querySelector("[data-datetime-text]").value, "2026-09-06 11:00");
}

console.log("desk datetime text: ok");
