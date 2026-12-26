// __turn_refusal_says_mounted.test.mjs — a turn somebody asks for, with a key, a row in the palette or in the block menu,
// that is refused says why, once, and leaves the page, the caret, the focus and the undo history as they were. So does a
// typed mark whose letter a lock takes away. One that stays as text says nothing.
//
// Before, nothing happened and nothing was said.
// Run: node src/canvas/__turn_refusal_says_mounted.test.mjs
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { loadStringsFrom } from "../i18n.js";
import { mount, paragraph, press, run, select, tick, type, words } from "./__mounted_canvas.mjs";
import { buildCommandRegistry } from "./command-palette.js";

const LOST = "Can't change this: something in it would be lost, such as its title, name or picture.";
const TEMPLATE = "Can't change this: the document template doesn't allow it.";
const HERE = "Can't change this: that kind of block can't be used here.";
const MAP = readFileSync(new URL("../../../../priv/portable_doc/goldens/i18n/paper-canvas.nb-NO.json", import.meta.url), "utf8");

const cases = [];
const test = (name, check) => cases.push([name, check]);
const doc = (canvas) => canvas._editor.state.doc;
const said = (canvas) => [...canvas.querySelectorAll("[data-bp-paste-notice], [data-bp-text-boundary], [data-bp-figure-constraint]")].map((notice) => notice.textContent);
/** The place `letter` letters into the first line that begins with `text`. */
function at(canvas, text, letter = 0) {
  let found = null;
  doc(canvas).descendants((node, pos) => { if (found == null && node.isTextblock && node.textContent.startsWith(text)) found = pos + 1 + letter; });
  assert.notEqual(found, null, `"${text}" is on the page`);
  return found;
}
const shift = (digit) => (canvas) => assert.equal(press(canvas, String(digit), { code: `Digit${digit}`, keyCode: 48 + digit, ctrlKey: true, shiftKey: true }).prevented, true);
const alt = (digit) => (canvas) => assert.equal(press(canvas, String(digit), { code: `Digit${digit}`, keyCode: 48 + digit, ctrlKey: true, altKey: true }).prevented, true);
const menu = (id) => (canvas) => {
  canvas._handle._index = 1;
  canvas._handle._openMenu();
  assert.equal(canvas._editor.view.hasFocus(), false, "the open menu has the focus");
  document.querySelector(`.bp-block-menu [data-action="turn:${id}"]`).click();
};
const row = (id) => (canvas) => canvas._choosePaletteCommand(buildCommandRegistry(canvas._editor).find((command) => command.id === `turn-${id}`));

const callout = { id: "c", type: "callout", tone: "info", title: "Lamp", content: words("Call") };
const named = { id: "q", type: "blockquote", content: words("Quote"), cite: "Ada" };
const list = (more) => ({ id: "k", type: "list", ordered: false, items: [words("One"), words("Two"), words("Three")], ...more });
const title = { id: "t", type: "heading", level: 1, content: words("Title"), locked: true };
const [above, below] = [paragraph("a", "Above"), paragraph("z", "Below")];
const QUOTES = { styles: ["normal", "blockquote"] }; // a field that takes quotes, by style
const field = (rules) => ({ "data-vocabulary": JSON.stringify({ styles: ["normal", "h2"], lists: ["bullet"], marks: [], annotations: [], of: [], ...rules }) });

/** A page with one undo step behind it, and the lines from `from` to `to` selected. */
async function open(blocks, from, to = from, attributes = {}) {
  const canvas = await mount(attributes, [...blocks, paragraph("e", "End")]);
  canvas._editor.view.focus();
  select(canvas, at(canvas, "End", 3));
  type(canvas, "!");
  select(canvas, at(canvas, from, 1), at(canvas, to, 2));
  await tick(5);
  return canvas;
}

// ── refused: a sentence, and nothing else ────────────────────────────────────
const refused = (name, sentence, act, ...page) => test(name, async () => {
  const canvas = await open(...page);
  const { doc: was, selection } = canvas._editor.state;
  act(canvas);
  await tick(5);
  assert.deepEqual(said(canvas), [sentence]);
  assert.equal(doc(canvas).eq(was), true, "the page stands");
  assert.equal(canvas._editor.state.selection.eq(selection), true, "and the selection");
  await tick(60);
  assert.equal(canvas._editor.view.hasFocus(), true, "the text has the focus");
  assert.deepEqual(said(canvas), [sentence], "it stays up");
  canvas.undo();
  assert.equal(doc(canvas).lastChild.textContent, "End", "the next undo is the person's own last change");
  assert.equal(canvas.can("undo"), false);
});
const ASKED = { "Mod-Shift-2": shift(2), "Mod-Shift-5": shift(5), "Mod-Shift-7": shift(7), "Mod-Shift-9": shift(9), "Mod-Alt-0": alt(0), "Mod-Alt-2": alt(2), "the palette's Heading 2": row("h2"), "the palette's Ordered list": row("ordered") };
for (const [name, act] of Object.entries(ASKED)) {
  refused(`${name} on a callout with a title`, LOST, act, [above, callout], "Call");
  refused(`${name} on a quote with a name`, LOST, act, [above, named], "Quote");
  refused(`${name} from text to a callout`, LOST, act, [callout, below], "Call", "Below");
}
for (const [name, act] of [["Mod-Shift-2", shift(2)], ["Mod-Shift-6", shift(6)], ["Mod-Shift-7", shift(7)], ["Mod-Alt-2", alt(2)], ["the palette's Paragraph", row("paragraph")], ["the palette's Ordered list", row("ordered")]]) {
  refused(`${name} in a locked list`, TEMPLATE, act, [above, list({ locked: true }), below], "One", "Two");
}
refused("Mod-Shift-8 across text and a locked list", TEMPLATE, shift(8), [above, list({ locked: true })], "Above", "One");
refused("Mod-Shift-8 on the locked title", TEMPLATE, shift(8), [title, below], "Title");
for (const [name, act] of [["Mod-Shift-1", shift(1)], ["Mod-Shift-6", shift(6)], ["Mod-Shift-7", shift(7)], ["Mod-Alt-3", alt(3)], ["the palette's Heading 1", row("h1")]]) {
  refused(`${name} in a field without that kind`, HERE, act, [above], "Above", "Above", field());
}
refused("the palette's Quote in a field without quotes", HERE, row("quote"), [above], "Above", "Above", field());
// The block menu: on the second block, with the person's own selection there or in another one.
for (const [where, from, to] of [["in the block"], ["elsewhere", "Above"], ["over several blocks", "Above", "Below"]]) {
  refused(`the block menu's Heading 2 on a locked list, the selection ${where}`, TEMPLATE, menu("h2"), [above, list({ locked: true }), below], from ?? "Two", to);
  refused(`the block menu's Heading 1 in a field without it, the selection ${where}`, HERE, menu("h1"), [above, paragraph("b", "Beside"), below], from ?? "Beside", to, field());
}
refused("the block menu's Quote in a field without quotes", HERE, menu("quote"), [above, below], "Below", "Below", field());
refused("the block menu's Heading 2, the caret in a callout beside it", TEMPLATE, menu("h2"), [callout, list({ locked: true })], "Call");
test("Mod-Shift-0 in a field without plain text", async () => {
  const canvas = await mount(field({ styles: ["h2"] }), [{ id: "h", type: "heading", level: 2, content: words("Head") }]);
  select(canvas, at(canvas, "Head", 1));
  const was = doc(canvas);
  shift(0)(canvas);
  await tick(5);
  assert.equal(doc(canvas).eq(was), true);
  assert.deepEqual(said(canvas), [HERE]);
});

// ── a typed mark that stays text says nothing; one that a lock drops does ────
const typed = (name, mark, sentences, now, blocks, from, attributes) => test(name, async () => {
  const canvas = await mount(attributes, blocks);
  canvas._editor.view.focus();
  select(canvas, at(canvas, from));
  type(canvas, mark);
  await tick(5);
  assert.deepEqual(doc(canvas).content.content.map((node) => [node.type.name, node.textContent]), now);
  assert.deepEqual(said(canvas), sentences);
  type(canvas, "x");
  await tick(5);
  assert.deepEqual(said(canvas), [], "gone when the person writes on");
});
for (const mark of ["# ", "- ", "1. "]) {
  typed(`"${mark}" in a callout: only text`, mark, [], [["callout", `${mark}Call`]], [callout], "Call");
  typed(`"${mark}" in a callout with the typing rules off: only text`, mark, [], [["callout", `${mark}Call`]], [callout], "Call", { "typing-rules": "off" });
}
typed(`"1. " in a field without numbered lists: only text`, "1. ", [], [["paragraph", "1. Above"]], [above], "Above", field());
typed(`"# " in a field with headings 2 only: a heading 2`, "# ", [], [["heading", "Above"]], [above], "Above", field());
typed(`"- " on a locked line`, "- ", [TEMPLATE], [["paragraph", "-Above"], ["paragraph", "Below"]], [{ ...above, locked: true }, below], "Above");

// ── nothing was refused ──────────────────────────────────────────────────────
const silent = (name, act, turned, ...page) => test(`nothing is said: ${name}`, async () => {
  const canvas = await open(...page);
  const was = doc(canvas);
  act(canvas);
  await tick(5);
  assert.equal(!doc(canvas).eq(was), turned);
  assert.deepEqual(said(canvas), []);
});
for (const [name, act] of Object.entries(ASKED)) silent(`${name} on text`, act, name !== "Mod-Alt-0", [above], "Above");
silent("Mod-Shift-1 on a heading 1", shift(1), false, [title], "Title");
silent("Mod-Shift-5 on a bulleted list", shift(5), false, [list()], "One");
silent("Mod-Shift-8 on a locked bulleted list", shift(8), false, [list({ locked: true })], "One");
silent("the palette's Quote on a quote with a name", row("quote"), false, [named], "Quote");
silent("the block menu's Heading 2 on text", menu("h2"), true, [above, below], "Above");
silent("the block menu's Text on text", menu("paragraph"), false, [above, below], "Above");
for (const [name, act] of [["the palette's Quote", row("quote")], ["the block menu's Quote", menu("quote")]]) test(`${name} in a field that takes quotes by style: that kind of quote, with the block's id, in one undo step`, async () => {
  const canvas = await open([above, below], "Below", "Below", field(QUOTES));
  const was = doc(canvas);
  act(canvas);
  await tick(60);
  const { type: kind, attrs, textContent } = doc(canvas).child(1);
  assert.deepEqual([kind.name, attrs.bpId, textContent], ["pullquote", "z", "Below"]);
  assert.deepEqual(said(canvas), []);
  canvas.undo();
  assert.equal(doc(canvas).eq(was), true);
});
test("nothing is said by the host's toolbar: can() is no already", async () => {
  const canvas = await open([callout], "Call");
  assert.equal(canvas.can("toggleList", { kind: "bullet" }), false);
  canvas.toggleList("bullet");
  await tick(5);
  assert.deepEqual(said(canvas), []);
});

// ── one message at a time ────────────────────────────────────────────────────
test("it takes the place of a paste notice, a message about a Figure and one about text", async () => {
  const canvas = await open([callout], "Call");
  const { view } = canvas._editor;
  view.dispatch(view.state.tr.insert(at(canvas, "Call", 1), view.state.schema.nodes.hardBreak.create()));
  assert.ok(canvas.querySelector("[data-bp-text-boundary]"), "a line break in a callout is refused");
  canvas._showFigureConstraint();
  canvas._showHTMLPasteNotice("Pasted.");
  assert.equal(said(canvas).length, 3);
  shift(2)(canvas);
  await tick(5);
  alt(3)(canvas);
  await tick(5);
  assert.deepEqual(said(canvas), [LOST]);
  press(canvas, "Escape", { code: "Escape", keyCode: 27 });
  assert.deepEqual(said(canvas), [], "Escape takes it away");
});
test("each sentence in Norwegian", async () => {
  document.body.setAttribute("data-strings", MAP);
  try {
    for (const [sentence, act, ...page] of [
      ["Kan ikke endre dette: noe ville gått tapt, for eksempel tittelen, navnet eller bildet.", shift(2), [callout], "Call"],
      ["Kan ikke endre dette: dokumentmalen tillater det ikke.", alt(2), [list({ locked: true })], "One"],
      ["Kan ikke endre dette: den typen blokk kan ikke brukes her.", row("h1"), [above], "Above", "Above", field()],
    ]) {
      const canvas = await open(...page);
      act(canvas);
      await tick(5);
      assert.deepEqual(said(canvas), [sentence]);
      canvas.remove();
    }
  } finally {
    document.body.removeAttribute("data-strings");
    loadStringsFrom(null);
  }
});

await run(cases);
