// __desk_datepicker.test.mjs: a date-time field's calendar on the desk
// (`Fields.DeskDatetime`'s "Open calendar"), bp-desk-datepicker.js opened by
// bp-datetime-field.js's text mode, the TanStack Studio's DatePicker (J31,
// WP4).
//
//   * The calendar button opens a dialog named "Select date" with the focus
//     on the selected day, named as TanStack names it ("Sun Sep 06 2026").
//     Arrows move a day or a week (across months); Enter picks and keeps the
//     time; the hidden input posts the instant as toISOString writes it.
//   * Tab stays in the dialog; Escape closes it and gives the focus back to
//     its button. "Set to current time" stores now.
//   * A press outside closes the calendar; the focus goes to its button,
//     never <body>.
//   * In Norwegian the week starts on Monday and the days are named in
//     Norwegian.
//
// Runs the TRACKED static assets bp-datetime-field.js and
// bp-desk-datepicker.js under jsdom, in Oslo time. Rebuilt from #27657 (never
// merged) on today's main.
//
// Run: node ../paper-editor-host-tests/__desk_datepicker.test.mjs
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
await import("../../priv/static/assets/bp-desk-datepicker.js");
assert.ok(window.BarkparkDatePicker, "the calendar registers itself");

const doc = window.document;
const STRINGS = JSON.stringify({
  select_date: "Select date",
  month: "Month",
  year: "Year",
  prev_year: "Go to previous year",
  next_year: "Go to next year",
  select_time: "Select time",
  now: "Set to current time",
  example: "e.g. %{example}",
  invalid: "Not a valid date. Use the format %{format}.",
});

function mount(value, locale = "en") {
  doc.body.innerHTML =
    `<form id="editor-form"><div id="bp-dt-wrap-publishedAt" class="bp-datetime-field datetime" data-value="${value}" data-doc="post-05" data-locale="${locale}" data-strings='${STRINGS}'>` +
    `<input type="hidden" name="doc[publishedAt]" value="${value}" data-datetime-value>` +
    `<div id="bp-dt-pick-publishedAt" phx-update="ignore" class="bp-datetime-picker"><div class="datetime-box">` +
    `<input type="text" id="publishedAt" data-datetime-text>` +
    `<button type="button" aria-label="Open calendar" aria-expanded="false" data-datetime-open></button>` +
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
    button: el.querySelector("[data-datetime-open]"),
  };
}

const press = (el, key, init = {}) => {
  const e = new window.KeyboardEvent("keydown", { key, bubbles: true, cancelable: true, ...init });
  el.dispatchEvent(e);
  return e;
};
const dialog = () => doc.querySelector('[role="dialog"]');
const active = () => doc.activeElement;
const mousedown = (el) => {
  const e = new window.MouseEvent("mousedown", { bubbles: true, cancelable: true });
  el.dispatchEvent(e);
  return e;
};

// The calendar opens on the selected day; keys pick; Tab is trapped.
{
  const f = mount("2026-09-06T09:00:00Z");
  assert.equal(f.text.value, "2026-09-06 11:00", "the stored instant in Oslo time");

  f.button.click();
  const d = dialog();
  assert.ok(d, "the calendar opens");
  assert.equal(d.getAttribute("aria-label"), "Select date");
  assert.ok(f.el.querySelector("[phx-update=ignore]").contains(d), "it sits in the part LiveView leaves alone");
  assert.equal(f.button.getAttribute("aria-expanded"), "true");
  assert.equal(active().getAttribute("aria-label"), "Sun Sep 06 2026", "the focus is on the selected day");
  assert.equal(active().getAttribute("aria-pressed"), "true");
  assert.equal(active().getAttribute("tabindex"), "0");
  assert.equal(d.querySelectorAll('.dp-grid button[tabindex="0"]').length, 1, "one day is in the Tab order");
  assert.equal(d.querySelector('select[aria-label="Month"]').value, "8");
  assert.equal(d.querySelector('input[aria-label="Year"]').value, "2026");
  assert.equal(d.querySelector('input[aria-label="Select time"]').value, "11:00");
  assert.equal(d.querySelector(".dp-weekday").textContent, "Sun", "the English week starts on Sunday");

  // ArrowRight, Enter: the next day, at the same time.
  press(active(), "ArrowRight");
  assert.equal(active().getAttribute("aria-label"), "Mon Sep 07 2026");
  assert.equal(f.posts.length, 0, "moving posts nothing");
  press(active(), "Enter");
  assert.equal(f.hidden.value, "2026-09-07T09:00:00.000Z", "stored as toISOString writes it");
  assert.equal(f.text.value, "2026-09-07 11:00");
  assert.deepEqual(f.posts, ["doc[publishedAt]"], "the hidden input posts once");
  assert.equal(active().getAttribute("aria-label"), "Mon Sep 07 2026", "the focus stays on the day");
  assert.equal(active().getAttribute("aria-pressed"), "true");

  // A week down and back; across a month.
  press(active(), "ArrowDown");
  assert.equal(active().getAttribute("aria-label"), "Mon Sep 14 2026");
  press(active(), "ArrowUp");
  press(active(), "ArrowUp");
  press(active(), "ArrowLeft");
  assert.equal(active().getAttribute("aria-label"), "Sun Aug 30 2026");
  assert.equal(dialog().querySelector('select[aria-label="Month"]').value, "7", "the month follows");

  // Tab goes round the dialog.
  const now = [...dialog().querySelectorAll("button")].find((b) => b.textContent === "Set to current time");
  now.focus();
  assert.ok(press(now, "Tab").defaultPrevented);
  assert.equal(active(), dialog().querySelector('select[aria-label="Month"]'), "Tab from the last control goes to the first");
  assert.ok(press(active(), "Tab", { shiftKey: true }).defaultPrevented);
  assert.equal(active(), now, "Shift+Tab from the first goes to the last");

  // The year buttons browse; browsing posts nothing.
  dialog().querySelector('button[aria-label="Go to next year"]').click();
  assert.equal(dialog().querySelector('input[aria-label="Year"]').value, "2027");
  assert.equal(f.posts.length, 1, "browsing posts nothing");

  // Escape: closed, the focus on its button.
  const esc = press(active(), "Escape");
  assert.ok(esc.defaultPrevented);
  assert.equal(dialog(), null, "Escape closes the calendar");
  assert.equal(active(), f.button, "the focus goes back to the button");
  assert.equal(f.button.getAttribute("aria-expanded"), "false");

  // "Set to current time".
  f.button.click();
  const before = Date.now();
  [...dialog().querySelectorAll("button")].find((b) => b.textContent === "Set to current time").click();
  const set = Date.parse(f.hidden.value);
  assert.ok(Math.abs(set - before) < 61_000, "now is stored");
  assert.match(f.text.value, /^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$/);
  assert.notEqual(f.text.value, "2026-09-07 11:00");
  f.button.click();
  assert.equal(dialog(), null, "the button closes it again");
}

// A box with nothing stored opens on today, with nothing selected.
{
  const f = mount("");
  f.button.click();
  assert.equal(active().getAttribute("aria-label"), new Date().toDateString(), "the focus is on today");
  assert.equal(dialog().querySelectorAll('.dp-grid button[aria-pressed="true"]').length, 0);
  press(active(), "Escape");
}

// A press outside the calendar closes it and the focus goes back to its
// button: on a spot that takes no focus the press's default is stopped (it
// moved the focus to <body>); a press on a control is left alone.
{
  const f = mount("2026-09-06T09:00:00Z");
  const blank = doc.createElement("div");
  doc.getElementById("editor-form").appendChild(blank);
  f.button.click();
  assert.ok(dialog());
  const e = mousedown(blank);
  assert.equal(dialog(), null, "a press outside closes it");
  assert.equal(e.defaultPrevented, true, "a blank spot's press does not move the focus");
  assert.equal(active(), f.button, "the focus is on the button");

  f.button.click();
  const after = doc.getElementById("after");
  const onControl = mousedown(after);
  assert.equal(dialog(), null);
  assert.equal(onControl.defaultPrevented, false, "a press on a control moves the focus there");

  f.button.click();
  const inside = mousedown(dialog().querySelector(".dp-grid button"));
  assert.ok(dialog(), "a press inside keeps it open");
  assert.equal(inside.defaultPrevented, false);
  press(active(), "Escape");
}

// The field going away (a redraw that drops it) closes an open calendar.
{
  const f = mount("2026-09-06T09:00:00Z");
  f.button.click();
  assert.ok(dialog());
  f.hook.destroyed();
  assert.equal(window.BarkparkDatePicker.isOpen(), false, "destroyed closes the calendar");
  assert.equal(dialog(), null);
}

// Norwegian: the week starts on Monday, the days are named in Norwegian.
{
  const f = mount("2026-09-06T09:00:00Z", "nb");
  f.button.click();
  assert.equal(dialog().querySelector(".dp-weekday").textContent, "Man");
  assert.equal(active().getAttribute("aria-label"), "søndag 6. september 2026");
  assert.equal(dialog().querySelector('select[aria-label="Month"] option[value="8"]').textContent, "September");
  press(active(), "Escape");
}

console.log("desk datepicker: ok");
