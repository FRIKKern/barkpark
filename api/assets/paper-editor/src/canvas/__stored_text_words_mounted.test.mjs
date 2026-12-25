// __stored_text_words_mounted.test.mjs — an ingress, pullquote, blockquote or callout may hold its words under
// `text`. A reader sees them there, so the editor shows them too, and no save loses or hides them.
//
// Each type x each stored form x each place it can stand x each way to use the page. The words are read out of the
// folded save by the reader's rule (compose.ex paragraph_inline/1, slots.ex callout_head_inline/1), written here by itself.
import assert from "node:assert/strict";
import { mount, paragraph, press, run, select, tick, window } from "./__mounted_canvas.mjs";
import { applyOps } from "./patch-fold.js";

const TYPES = ["ingress", "pullquote", "blockquote", "callout"];
const runs = (value) => [{ type: "text", value }];
const SIGNS = "First line\nsecond *line* [x] <b> \"q\"";
const FORMS = {
  "text, no content": (w) => ({ text: w }),
  "text, content []": (w) => ({ content: [], text: w }),
  "text, content null": (w) => ({ content: null, text: w }),
  "text, content plain text": (w) => ({ content: "Unread", text: w }),
  "text with signs and a line break": (w) => ({ text: `${w} ${SIGNS}` }),
  "content, and another text": (w) => ({ content: runs(w), text: "Unread" }),
  "an empty run, and another text": () => ({ content: runs(""), text: "Unread" }),
  "content alone": (w) => ({ content: runs(w) }),
};
const words = (type) => `The ${type} words`;
const beside = () => paragraph("beside", "Beside");
const PLACES = {
  "on the page": (list) => [...list, beside()],
  "in a section": (list) => [{ id: "s", type: "section", title: "S", blocks: [...list, beside()] }],
  "in a fold-out": (list) => [{ id: "s", type: "expandable", summary: "S", blocks: [...list, beside()] }],
  "in tabs": (list) => [{ id: "s", type: "tabs", tabs: [{ id: "t", label: "S", blocks: [...list, beside()] }] }],
  "in steps": (list) => [{ id: "s", type: "steps", steps: [{ id: "t", title: "S", blocks: [...list, beside()] }] }],
  "in columns": (list) => [{ id: "s", type: "columns", columns: [[...list, beside()], [paragraph("right", "Right")]] }],
};
// Columns carry these blocks whole behind a label: there is nowhere to write in them, and no words are shown.
const CARRIED = "in columns";
const WAYS = {
  "only opened": {},
  "a word beside": { beside: "X" },
  "a new line beside": { beside: "enter" },
  "a word in it": { own: "X" },
  "a word in it, saved, then all cleared": { own: "clear" },
  "all cleared, the caret still in it": { own: "clear", stay: true },
  "all cleared and shown, then undone": { own: "clear", undo: true },
  "all cleared, and what then showed cleared too": { own: "clear", again: true },
  // After any save the editor's own copy of the page is built from the screen: it must still know what `text` was.
  "a word beside, saved, then a word in it": { first: "beside", own: "X" },
  "a word beside, saved, then all cleared": { first: "beside", own: "clear", bare: true },
  "a word beside, saved, a word in it, saved, then all cleared": { first: "beside", own: "clear" },
  "moved, saved, then all cleared": { first: "move", own: "clear", bare: true, page: true },
  "a word beside, saved, then a quote and callout emptied as source": { first: "beside", source: true, empty: true, types: ["blockquote", "callout"] },
  // Source mode shows an ingress and a pullquote as they are and does not edit them. A page with a quote or callout
  // whose words are under `text` opens there to read only (__source_wall_carriers_mounted.test.mjs).
  "a word beside, as source": { source: "Beside", types: ["ingress", "pullquote"] },
  "a word in a quote, as source": { source: "The blockquote words", types: ["blockquote"], content: true },
  "a word in a callout, as source": { source: "The callout words", types: ["callout"], content: true },
};
const tried = (form, where, way) => (way.source ? where === "on the page" && (!way.content || readerShows({ content: FORMS[form]("w").content }) === "w")
  : !(where === CARRIED && way.own) && !(way.page && where !== "on the page"));
// Words a block stores and nobody sees: writing in the block does not take them away, and they show when it is cleared.
const unseenIn = (form) => (JSON.stringify(FORMS[form]("w")).includes("Unread") ? "Unread" : "");

const flat = (list) => list.map((n) => (typeof n === "string" ? n : Array.isArray(n.children) ? flat(n.children) : n.value ?? "")).join("");
const readerShows = (block) => {
  if (Array.isArray(block.content) && block.content.length) return flat(block.content);
  return typeof block.text === "string" ? block.text : "";
};
const collect = (value, into = []) => {
  if (value && typeof value === "object") {
    if (typeof value.type === "string") into.push(value);
    for (const each of Object.values(value)) collect(each, into);
  }
  return into;
};
const only = (blocks, type) => {
  const found = collect(blocks).filter((block) => block.type === type);
  assert.equal(found.length, 1, `one ${type} is stored`);
  return found[0];
};

function place(canvas, match) {
  let at = null;
  canvas._editor.state.doc.descendants((node, pos) => {
    if (at === null && node.isTextblock && match(node)) at = { from: pos + 1, to: pos + 1 + node.content.size };
  });
  assert.ok(at, "there is a place to write");
  return at;
}

async function use(form, where, way) {
  const { first, own, bare, beside: next, source, empty, stay, undo, again, types = TYPES } = WAYS[way];
  let stored = PLACES[where](types.map((type) => ({ id: type, type, ...FORMS[form](words(type)) })));
  const canvas = await mount({}, stored);
  const saves = [];
  canvas.addEventListener("bp-canvas-ops", (event) => {
    saves.push(structuredClone(event.detail.ops));
    stored = applyOps(stored, structuredClone(event.detail.ops));
  });
  const save = async () => { canvas.flushPendingChanges(); await tick(5); };
  const look = () => {
    const found = Object.fromEntries(TYPES.map((type) => [type, []]));
    canvas._editor.state.doc.descendants((node) => { found[node.type.name]?.push(node.textBetween(0, node.content.size, "\n", "\n")); });
    return found;
  };
  const nodes = look();
  if (first === "beside") {
    select(canvas, place(canvas, (node) => node.textContent === "Beside").from);
    canvas._editor.commands.insertContent("X");
  }
  if (first === "move") {
    const { state, view } = canvas._editor;
    const last = state.doc.lastChild;
    view.dispatch(state.tr.delete(state.doc.content.size - last.nodeSize, state.doc.content.size).insert(0, last));
  }
  if (first) { await save(); assert.ok(saves.length, "the first edit was sent"); }
  if (source) {
    canvas.toggleSourceMode();
    await tick(5);
    const field = canvas._sourceEl;
    assert.ok(field && !field.readOnly, "the page opens as source and can be written in");
    if (empty) field.value = field.value.split("\n\n").map((each) => (each.startsWith("> [!") ? each.split("\n")[0] : each.startsWith(">") ? ">" : each)).join("\n\n");
    else field.value = field.value.replace(source, `${source}X`);
    field.dispatchEvent(new window.Event("input", { bubbles: true }));
    canvas.toggleSourceMode();
    await tick(5);
    await save();
    const shown = look();
    canvas.remove();
    return { stored, saves, nodes, shown };
  }
  if (next) {
    select(canvas, place(canvas, (node) => node.textContent === "Beside").to);
    if (next === "enter") press(canvas, "Enter", { code: "Enter", keyCode: 13 });
    canvas._editor.commands.insertContent("X");
  }
  if (own && !bare) for (const type of TYPES) {
    select(canvas, place(canvas, (node) => node.type.name === type).to);
    canvas._editor.commands.insertContent("X");
  }
  await save();
  const stood = {};
  if (own === "clear") {
    for (const type of TYPES) {
      const { from, to } = place(canvas, (node) => node.type.name === type);
      select(canvas, from, to);
      canvas._editor.commands.deleteSelection();
      if (stay) await save();
      if (stay) stood[type] = readerShows(only(stored, type));
    }
    select(canvas, place(canvas, (node) => node.textContent.includes("Beside")).to);
    await save();
    if (again) {
      for (const type of TYPES) {
        const { from, to } = place(canvas, (node) => node.type.name === type);
        select(canvas, from, to);
        if (from < to) canvas._editor.commands.deleteSelection();
      }
      select(canvas, place(canvas, (node) => node.textContent.includes("Beside")).to);
      await save();
    }
    if (undo) while (canvas._editor.commands.undo());
    await save();
  }
  const shown = look();
  canvas.remove();
  return { stored, saves, nodes, shown, stood };
}

const cases = [];
for (const form of Object.keys(FORMS)) for (const where of Object.keys(PLACES)) for (const way of Object.keys(WAYS)) {
  if (!tried(form, where, WAYS[way])) continue;
  let used;
  for (const type of WAYS[way].types || TYPES) cases.push([`${type}, ${form}, ${where}: ${way}`, async () => {
    const { stored, saves, nodes, shown, stood } = await (used ||= use(form, where, way));
    const before = readerShows({ type, ...FORMS[form](words(type)) });
    if (where !== CARRIED) assert.deepEqual(nodes[type], [before], "Studio shows the words the reader shows");
    if (way === "only opened") assert.deepEqual(saves, [], "a page only opened is not written");
    else assert.ok(saves.length, "the edit was sent");
    const { own, bare, source, empty, stay, undo, again } = WAYS[way];
    const unseen = unseenIn(form);
    const now = undo ? before : empty || again ? "" : own === "clear" ? (bare && before === "" ? "" : unseen) : own || (source && !empty && source !== "Beside") ? `${before}X` : before;
    if (stay) assert.equal(stood[type], "", "while the caret stands in the emptied block it is empty for the reader too");
    if (unseen && !again) assert.ok(JSON.stringify(only(stored, type)).includes(unseen), "words nobody sees are still stored");
    if (where !== CARRIED) assert.deepEqual(shown[type], [now], "Studio shows what the reader shows after the save");
    assert.equal(readerShows(only(stored, type)), now, "the reader shows all the words");
  }]);
}

// Two blocks on the page, and two people.
for (const type of TYPES) for (const [form, unseen] of [["text, no content", ""], ["content, and another text", "Unread"]]) {
  const old = (id) => ({ id, type, ...FORMS[form](`Words ${id}`) });
  const open = async () => {
    const page = { stored: [old("one"), old("two"), beside(), paragraph("last", "Last")] };
    page.canvas = await mount({}, page.stored);
    page.canvas.addEventListener("bp-canvas-ops", (event) => { page.stored = applyOps(page.stored, structuredClone(event.detail.ops)); });
    page.write = (text) => { select(page.canvas, place(page.canvas, (node) => node.textContent === text).to); page.canvas._editor.commands.insertContent("X"); };
    page.save = async () => { page.canvas.flushPendingChanges(); await tick(5); };
    return page;
  };
  cases.push([`${type}, ${form}: a word in the first, saved, then the second cleared`, async () => {
    const page = await open();
    page.write("Words one");
    await page.save();
    const { from, to } = place(page.canvas, (node) => node.textContent === "Words two");
    select(page.canvas, from, to);
    page.canvas._editor.commands.deleteSelection();
    select(page.canvas, place(page.canvas, (node) => node.textContent === "Beside").to);
    await page.save();
    assert.deepEqual(page.stored.slice(0, 2).map(readerShows), ["Words oneX", unseen]);
  }]);
  cases.push([`${type}, ${form}: somebody else saves another line while a word is written in it`, async () => {
    const page = await open();
    page.write("Beside");
    await page.save();
    page.write("Words one");
    const theirs = applyOps(page.stored, [{ op: "patch-block", id: "last", patch: { content: runs("Theirs") } }]);
    assert.equal(page.canvas.localEditsRebaseSafe(theirs), true, "the two edits do not overlap");
    const same = applyOps(page.stored, [{ op: "patch-block", id: "one", patch: { content: runs("Theirs") } }]);
    assert.equal(page.canvas.localEditsRebaseSafe(same), false, "an edit in the same block does");
  }]);
}
await run(cases);
