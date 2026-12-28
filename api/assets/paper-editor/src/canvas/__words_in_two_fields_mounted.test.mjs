// __words_in_two_fields_mounted.test.mjs — a heading and a paragraph have their words in `content`, or in `text` where that
// is empty (compose.ex). Whatever an author does, and whether or not the page gets the server's version back after a save,
// a reader sees the words the page shows: old words never come into view from the other field, and words that stood there
// unseen are kept while the author writes.
import assert from "node:assert/strict";
import { mount, paragraph, run, tick } from "./__mounted_canvas.mjs";
import { applyOps } from "./__section_saves_server.mjs";
import { opsRebaseSafe } from "./run-convert.js";

const PLACES = {
  "the page": (blocks) => blocks,
  section: (blocks) => [{ id: "s", type: "section", title: "S", blocks }],
  "fold-out": (blocks) => [{ id: "s", type: "expandable", summary: "S", blocks }],
};
const run1 = (value) => [{ type: "text", value }];
const FORMS = {
  content: { content: run1("Words") }, text: { text: "Words" }, "a bare string": { content: ["Words"] },
  "both the same": { content: run1("Words"), text: "Words" }, "both, unlike": { content: run1("Words"), text: "Unseen" }, "an empty content": { content: [], text: "Words" },
  "a string beside `text`": { content: "Older", text: "Words" },
};
// A string in `content` is read by nobody. Alone in a paragraph it is written over, as before this test.
const HEADING_FORMS = { "a string alone": { content: "Older" } };
const formsOf = (is) => Object.entries(is.type === "heading" ? { ...FORMS, ...HEADING_FORMS } : FORMS);
// The words no reader sees, wherever they stand.
const unread = (stands) => (typeof stands.content === "string" ? stands.content : stands.text === "Unseen" ? stands.text : null);
const keeps = (block, value) => value === null || block.content === value || block.text === value;
const KINDS = { "heading 1": { type: "heading", level: 1 }, "heading 2": { type: "heading", level: 2 }, "heading 3": { type: "heading", level: 3 }, "heading without a level": { type: "heading" }, paragraph: { type: "paragraph" } };
const words = (list) => list.map((each) => (typeof each === "string" ? each : Array.isArray(each.children) ? words(each.children) : each.value ?? "")).join("");
const shows = (block) => (Array.isArray(block.content) && block.content.length ? words(block.content) : block.text ?? "");
const inside = ([first, ...rest]) => first.blocks ?? [first, ...rest];

async function open(blocks, answered) {
  const page = { stored: structuredClone(blocks), sent: [], errors: 0, canvas: await mount({}, blocks) };
  const { canvas } = page, editor = canvas._editor;
  canvas.addEventListener("bp-error", () => { page.errors += 1; });
  canvas.addEventListener("bp-canvas-ops", ({ detail: { ops } }) => { page.sent.push(structuredClone(ops)); page.stored = applyOps(page.stored, ops); });
  page.at = (id = "b") => { let found; editor.state.doc.descendants((node, pos) => { if (node.attrs.bpId === id) found ??= { node, from: pos + 1, to: pos + 1 + node.content.size }; }); return found; };
  page.block = () => inside(page.stored)[0];
  page.do = {
    save: async () => { canvas.flushPendingChanges(); await tick(); if (answered) canvas.applyServerBlocks(structuredClone(page.stored)); await tick(); },
    heading: () => { editor.commands.setTextSelection(page.at().from); editor.commands.setHeading({ level: 2 }); },
    paragraph: () => { editor.commands.setTextSelection(page.at().from); editor.commands.setParagraph(); },
    undo: () => canvas.undo(),
    write: () => editor.view.dispatch(editor.state.tr.insertText("NEW", page.at().to)),
    clear: () => editor.view.dispatch(editor.state.tr.delete(page.at().from, page.at().to)),
    aside: () => editor.view.dispatch(editor.state.tr.insertText("x", page.at("p").to)),
  };
  return page;
}

const BACK = {
  "written in": [], "turned and back": ["other", "own", "save"], "turned and back, both undone": ["other", "own", "save", "undo", "undo", "save"],
  "turned and back, one undone": ["other", "own", "save", "undo", "save"], "turned, saved, and back": ["other", "save", "own", "save"],
  "turned, saved, undone": ["other", "save", "undo", "save"], "written on and undone": ["write", "save", "undo", "save"],
};
const THEN = { "written twice": ["write", "save", "write", "save"], "cleared, and written": ["clear", "save", "write", "save"], "cleared, undone": ["clear", "save", "undo", "save"] };

const cases = [];
for (const [place, hold] of Object.entries(PLACES)) for (const [kind, is] of Object.entries(KINDS)) for (const [form, stands] of formsOf(is)) for (const locked of [false, true]) for (const answered of [false, true]) {
  if (place !== "the page" && !["heading 1", "paragraph"].includes(kind)) continue;
  if (place === "fold-out" && (locked || !["content", "both, unlike", "a string beside `text`"].includes(form))) continue;
  cases.push([`${kind}, ${form}${locked ? ", locked" : ""}${answered ? ", answered" : ""} / ${place}`, async () => {
    const wrong = [];
    for (const [before, first] of Object.entries(BACK)) for (const [after, last] of Object.entries(THEN)) {
      // A locked block is never replaced whole, so a turn of one is not saved.
      if (locked && before.startsWith("turned, saved")) continue;
      const page = await open(hold([{ id: "b", ...is, ...structuredClone(stands), ...(locked ? { locked: true } : {}), kept: "by nobody" }, paragraph("p", "Beside")]), answered);
      const seen = [];
      for (const step of [...first, ...last]) {
        await page.do[step === "own" ? is.type : step === "other" ? (is.type === "heading" ? "paragraph" : "heading") : step]();
        if (step !== "save") continue;
        const { node } = page.at(), block = page.block();
        if (shows(block) !== node.textContent || block.type !== node.type.name) seen.push(`page ${JSON.stringify(node.textContent)} ${node.type.name}, reader ${JSON.stringify(shows(block))} ${block.type}`);
      }
      const block = page.block(), turnWasSaved = before.startsWith("turned, saved");
      if (page.errors || page.canvas.hasPendingChanges()) seen.push("not saved");
      if (!turnWasSaved && block.kept !== "by nobody") seen.push("a key nobody knows is gone");
      if (!turnWasSaved && !keeps(block, unread(stands))) seen.push("the words no reader sees are gone");
      if (after === "cleared, undone" && before === "written in" && !!stands.content?.length !== !!block.content?.length) seen.push("the words came back in another field");
      const sent = page.sent.length;
      await page.do.save();
      if (page.sent.length !== sent) seen.push("saved again with nothing done");
      if (seen.length) wrong.push(`${before}, ${after}: ${seen.join("; ")} | ${JSON.stringify(block)}`);
      page.canvas.remove();
    }
    assert.equal(wrong.length, 0, `${wrong.length} wrong\n${wrong.slice(0, 4).join("\n")}`);
  }]);
}
for (const [kind, is] of Object.entries(KINDS)) for (const [form, stands] of formsOf(is)) {
  const blocks = () => [{ id: "b", ...is, ...structuredClone(stands) }, paragraph("p", "Beside")];
  cases.push([`${kind}, ${form}: work beside it is saved, and it is left as it is`, async () => {
    const page = await open(blocks(), false);
    page.do.aside();
    await page.do.save();
    assert.deepEqual([page.errors, page.stored[0]], [0, blocks()[0]]);
    assert.deepEqual(page.sent.flat().map(({ id }) => id), ["p"]);
  }]);
  // The words another wrote in the field meanwhile are never written over, and never come up in an emptied block unasked.
  cases.push([`${kind}, ${form}: another writes in \`text\` while the block is emptied`, async () => {
    const page = await open(blocks(), false);
    const before = structuredClone(page.stored);
    page.do.clear();
    await page.do.save();
    const ops = page.sent.flat(), theirs = [{ ...before[0], text: "THEIRS" }, before[1]];
    if (form === "a string alone") return assert.deepEqual(ops, [], "a heading that shows nothing has nothing to empty");
    if (form === "both, unlike") assert.deepEqual([opsRebaseSafe(ops, before, theirs), shows(applyOps(theirs, ops)[0]), applyOps(theirs, ops)[0].text], [true, "", "THEIRS"], "theirs stay unseen, and nothing is lost");
    else assert.equal(opsRebaseSafe(ops, before, theirs), false, "the author is asked");
    assert.equal(opsRebaseSafe(ops, before, [before[0], paragraph("p", "THEIRS")]), true, "words in another block are no question");
  }]);
}
for (const [place, hold] of Object.entries(PLACES)) for (const [kind, is] of Object.entries(KINDS)) for (const [form, stands] of formsOf(is)) for (const locked of place === "the page" ? [false, true] : [false]) {
  cases.push([`${kind}, ${form}${locked ? ", locked" : ""} / ${place}: broken in two, and undone`, async () => {
    for (const first of [[], [is.type === "heading" ? "paragraph" : "heading", is.type]]) {
      const page = await open(hold([{ id: "b", ...is, ...structuredClone(stands), ...(locked ? { locked: true } : {}) }, paragraph("p", "Beside")]), true), editor = page.canvas._editor;
      const same = (what) => {
        const lines = [];
        editor.state.doc.descendants((node) => { if (node.isTextblock) lines.push(node.textContent); });
        assert.deepEqual([page.errors, inside(page.stored).map(shows)], [0, lines], `${first.length ? "turned and back, " : ""}${what}`);
        return lines;
      };
      for (const step of first) page.do[step]();
      const shown = page.at().node.textContent;
      editor.commands.setTextSelection(page.at().from + Math.min(2, shown.length));
      editor.commands.splitBlock();
      await page.do.save();
      assert.equal(same("in two").length, locked ? 2 : 3, "a locked block stays whole");
      page.do.undo();
      await page.do.save();
      assert.equal(same("undone")[0], shown);
      page.canvas.remove();
    }
  }]);
}
// Another fills the field a reader takes first, before the save lands: the author's words would be hidden, so they are asked.
for (const [place, hold] of Object.entries(PLACES)) for (const [kind, is] of Object.entries(KINDS)) for (const form of ["text", "an empty content", "a string beside `text`"]) {
  cases.push([`${kind}, ${form} / ${place}: another writes in \`content\` meanwhile, and the author is asked`, async () => {
    for (const first of [[], [is.type === "heading" ? "paragraph" : "heading", is.type]]) {
      const page = await open(hold([{ id: "b", ...is, ...structuredClone(FORMS[form]) }, paragraph("p", "Beside")]), false), before = structuredClone(page.stored);
      for (const step of [...first, "write", "save"]) await page.do[step]();
      const theirs = structuredClone(before);
      inside(theirs)[0].content = run1("THEIRS");
      assert.equal(opsRebaseSafe(page.sent.flat(), before, theirs), false, first.length ? "turned and back" : "as it was");
      page.canvas.remove();
    }
  }]);
}
for (const [kind, is] of Object.entries(KINDS)) cases.push([`${kind}: another changes the unseen words meanwhile, and both are kept without a question`, async () => {
  const page = await open([{ id: "b", ...is, ...structuredClone(FORMS["both, unlike"]) }, paragraph("p", "Beside")], false), before = structuredClone(page.stored);
  for (const step of ["write", "save"]) await page.do[step]();
  const theirs = [{ ...before[0], text: "THEIRS" }, before[1]], ops = page.sent.flat(), [block] = applyOps(theirs, ops);
  assert.deepEqual([opsRebaseSafe(ops, before, theirs), shows(block), block.text], [true, "WordsNEW", "THEIRS"]);
}]);
// Another's words, unseen beside the ones shown, came to the page after it was opened.
for (const [place, hold] of Object.entries(PLACES)) for (const [kind, is] of Object.entries(KINDS)) for (const form of ["content", "both, unlike", "a string beside `text`"]) {
  cases.push([`${kind}, ${form} / ${place}: another's unseen words stay, whatever the author does`, async () => {
    for (const steps of [["write", "save"], ["clear", "save"], ["clear", "save", "write", "save"], ["clear", "save", "undo", "save"], ["write", "save", "undo", "save"]]) {
      const page = await open(hold([{ id: "b", ...is, ...structuredClone(FORMS[form]) }, paragraph("p", "Beside")]), true);
      page.block()[form.startsWith("a string") ? "content" : "text"] = "THEIRS";
      page.canvas.applyServerBlocks(structuredClone(page.stored));
      await tick();
      for (const step of steps) await page.do[step]();
      assert.deepEqual([page.errors, keeps(page.block(), "THEIRS"), shows(page.block())], [0, true, page.at().node.textContent], steps.join(", "));
      page.canvas.remove();
    }
  }]);
}
// Emptied, and turned into another kind. The page says nothing of the unseen words, and they come into view nowhere; an
// undo, before or after the save, has them stored as they were. A turn that is saved and NOT undone still leaves them out.
for (const [place, hold] of Object.entries(PLACES)) for (const [kind, is] of Object.entries(KINDS)) for (const form of ["both, unlike", "a string beside `text`"]) {
  cases.push([`${kind}, ${form} / ${place}: emptied, turned, and the turn undone, the unseen words stay`, async () => {
    const other = is.type === "heading" ? "paragraph" : "heading", stands = FORMS[form];
    for (const answered of [false, true]) for (const steps of [["clear", "save", other, "undo", "save"], ["clear", "save", other, "save", "undo", "save"]]) {
      const page = await open(hold([{ id: "b", ...is, ...structuredClone(stands) }, paragraph("p", "Beside")]), answered);
      for (const step of steps) await page.do[step]();
      const block = page.block();
      assert.deepEqual([page.errors, block.type, keeps(block, unread(stands)), shows(block), page.at().node.textContent], [0, is.type, true, "", ""], steps.join(", "));
      page.canvas.remove();
    }
  }]);
}
assert.equal(cases.length, 587);
await run(cases);
