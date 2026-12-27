// __bare_string_words_mounted.test.mjs — words stored as bare strings, `content: ["Words"]`, which the server reads as text
// (render/inline.ex compose_inline): the editor shows them, a turn takes them along, and a document that is only opened is
// not saved anew.
import assert from "node:assert/strict";
import { cardBodyProjection, tableProjection } from "../convert.js";
import { mount, paragraph, run, tick } from "./__mounted_canvas.mjs";
import { applyOps } from "./patch-fold.js";

const PLACES = {
  "the page": (blocks) => blocks,
  section: (blocks) => [{ id: "s", type: "section", title: "S", blocks }],
  "fold-out": (blocks) => [{ id: "s", type: "expandable", summary: "S", blocks }],
};
const FORMS = {
  "one string": ["Words"], "two strings": ["Wor", "ds"], "beside a run": ["Wor", { type: "text", value: "ds" }],
  "in bold": [{ type: "strong", children: ["Words"] }], "in a link": [{ type: "link", href: "/a", children: ["Words"] }],
  "a number": ["Words", 7],
};
const words = (list) => list.map((each) => (["string", "number"].includes(typeof each) ? String(each) : Array.isArray(each.children) ? words(each.children) : each.value ?? "")).join("");
const shows = (block) => (block.content?.length ? words(block.content) : block.text ?? "");
const inside = ([first, ...rest]) => first.blocks ?? [first, ...rest];

async function open(blocks) {
  const page = { stored: structuredClone(blocks), sent: [], errors: 0, canvas: await mount({}, blocks) };
  const { canvas } = page;
  canvas.addEventListener("bp-error", () => { page.errors += 1; });
  canvas.addEventListener("bp-canvas-ops", ({ detail: { ops } }) => { page.sent.push(...structuredClone(ops)); page.stored = applyOps(page.stored, structuredClone(ops)); });
  page.save = async () => { canvas.flushPendingChanges(); await tick(2); canvas.applyServerBlocks(structuredClone(page.stored)); await tick(2); };
  page.mine = () => {
    let found;
    canvas._editor.state.doc.descendants((node, pos) => { if (node.isTextblock && node.textContent !== "Beside") found ??= { text: node.textContent, type: node.type.name, from: pos + 1, to: pos + 1 + node.content.size }; });
    return found;
  };
  page.turn = (into) => { canvas._editor.commands.setTextSelection(page.mine().from); canvas._editor.commands[into === "heading" ? "setHeading" : "setParagraph"]({ level: 2 }); };
  return page;
}

const STEPS = {
  "turned": ["other"], "turned and back": ["other", "own"], "turned, saved, and back": ["other", "save", "own"],
  "turned and back, saved, undone and cleared": ["other", "own", "save", "undo", "undo", "save", "clear"],
  "turned and back, saved, undone and written on": ["other", "own", "save", "undo", "undo", "save", "write"],
  "turned and back, saved, undone, cleared, and written in": ["other", "own", "save", "undo", "clear", "save", "write"],
  "written on": ["write"], "written on, undone": ["write", "save", "undo"], "written on, undone before a save": ["write", "undo"], "cleared": ["clear"], "turned and cleared": ["other", "save", "clear"],
};
const cases = [];
for (const [place, hold] of Object.entries(PLACES)) for (const [form, content] of Object.entries(FORMS)) for (const type of ["heading", "paragraph", "ingress", "callout"]) for (const [how, steps] of Object.entries(STEPS)) {
  if (!["heading", "paragraph"].includes(type) && steps.includes("own")) continue;
  cases.push([`${type}, ${form}, ${how} / ${place}`, async () => {
    const page = await open(hold([{ id: "b", type, ...(type === "heading" ? { level: 2 } : {}), content }, paragraph("p", "Beside")]));
    const { _editor: editor } = page.canvas;
    let says = words(content), kind = type;
    const opened = page.mine()?.text;
    for (const step of steps) {
      if (step === "other" || step === "own") page.turn(kind = step === "own" ? type : type === "heading" ? "paragraph" : "heading");
      else if (step === "write") { editor.view.dispatch(editor.state.tr.insertText("NEW", page.mine().to)); says += "NEW"; }
      else if (step === "clear") { const { from, to } = page.mine(); editor.view.dispatch(editor.state.tr.delete(from, to)); says = ""; }
      else if (step === "undo") { page.canvas.undo(); if (how.startsWith("written")) says = words(content); }
      else await page.save();
    }
    await page.save();
    const [block] = inside(page.stored);
    assert.deepEqual({ opened, page: page.mine().text, type: block.type, reader: shows(block), errors: page.errors, unsaved: page.canvas.hasPendingChanges() },
      { opened: words(content), page: says, type: kind, reader: says, errors: 0, unsaved: false });
    assert.equal((await open(page.stored)).mine()?.text ?? "", says, "when it is opened again");
  }]);
}
assert.equal(cases.length, 612);

// Every place inline words are read in from.
const HOLDS = {
  heading: (content) => ({ type: "heading", level: 2, content }), paragraph: (content) => ({ type: "paragraph", content }),
  ingress: (content) => ({ type: "ingress", content }), pullquote: (content) => ({ type: "pullquote", content }),
  blockquote: (content) => ({ type: "blockquote", content }), callout: (content) => ({ type: "callout", tone: "info", content }),
  list: (content) => ({ type: "list", ordered: false, items: [content, { content }, "Side"] }),
  checklist: (content) => ({ type: "list", task: true, items: [{ content, checked: true }] }),
  table: (content) => ({ type: "table", head: [content, "B"], rows: [[content, { content }]] }),
  card: (content) => ({ type: "card", slots: { title: [{ type: "heading", text: "T" }], body: [{ type: "paragraph", content }] } }),
};
for (const [place, hold] of Object.entries(PLACES)) for (const [form, content] of Object.entries(FORMS)) for (const [kind, make] of Object.entries(HOLDS)) {
  cases.push([`${kind}, ${form}, only opened / ${place}`, async () => {
    const blocks = hold([{ id: "b", ...make(content) }, paragraph("p", "Beside")]);
    const page = await open(blocks);
    // A card the editor can't write back as it is stored is still for reading only.
    if (kind === "card") assert.match(JSON.stringify(page.canvas._editor.getJSON()), /"type":"bpOpaque"/);
    else assert.ok(page.canvas._editor.state.doc.textContent.includes(words(content)), "the words are shown");
    await page.save();
    assert.deepEqual(page.sent, []);
    // Words written beside it take nothing with them.
    page.canvas._editor.commands.focus("end");
    page.canvas._editor.view.dispatch(page.canvas._editor.state.tr.insertText("NEW"));
    await page.save();
    assert.equal(page.errors, 0);
    assert.deepEqual(inside(page.stored)[0], inside(blocks)[0]);
    assert.deepEqual(page.sent.map(({ op, id }) => [op, id]), [["patch-block", "p"]]);
  }]);
}
cases.push(["a cell and a list item beside bare strings are written in, and the strings stay as they are stored", async () => {
  const page = await open([{ id: "b", type: "table", rows: [[["Words"], ["Side"]]] }, { id: "l", type: "list", ordered: false, items: [["Words"], ["Side"]] }]);
  for (const at of [1, 0]) {
    const ends = [];
    page.canvas._editor.state.doc.descendants((node, pos) => { if (node.isTextblock && node.textContent === "Side") ends.push(pos + 1 + node.content.size); });
    page.canvas._editor.view.dispatch(page.canvas._editor.state.tr.insertText("NEW", ends[at]));
  }
  await page.save();
  const [table, list] = page.stored;
  assert.deepEqual([table.rows[0][0], list.items[0], words(table.rows[0][1].content ?? table.rows[0][1]), words(list.items[1].content ?? list.items[1])], [["Words"], ["Words"], "SideNEW", "SideNEW"]);
}]);
cases.push(["a card and a table in the block editor open for writing only where they are stored as it writes them", () => {
  const shape = { v: 1, head: { state: "absent" }, rows: [{ kind: "array", cells: ["inline-array"] }] };
  for (const [content, open] of [[[{ type: "text", value: "Words" }], true], ...Object.values(FORMS).map((form) => [form, false])]) {
    assert.equal(cardBodyProjection({ id: "c", type: "card", slots: { body: [{ type: "paragraph", content }] } }).editable, open);
    assert.equal(tableProjection({ id: "t", type: "table", head: null, rows: [[content]], shape }).editable, open);
  }
}]);
assert.equal(cases.length, 794);
await run(cases);
