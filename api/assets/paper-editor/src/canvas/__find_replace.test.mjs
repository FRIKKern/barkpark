// Find without match case keeps its positions on the source text. "İ".toLowerCase() is two
// UTF-16 units, so a lowercased copy of the text shifted every later match by one: the
// highlight landed a character late and Replace All overwrote the wrong characters.

import assert from "node:assert/strict";
import test from "node:test";
import { history, undo, redo } from "@tiptap/pm/history";
import { Schema } from "@tiptap/pm/model";
import { EditorState } from "@tiptap/pm/state";
import { commentRanges, commentRangesState, setCommentRanges } from "./comment-ranges.js";
import { findMatches, findReplace, findSet, findStep, replaceAll, replaceCurrent } from "./find-replace.js";

const schema = new Schema({
  nodes: {
    doc: { content: "(paragraph | heading | cell | codeBlock)+" },
    paragraph: { content: "inline*", attrs: { bpId: { default: "p" } } },
    heading: { content: "inline*" },
    cell: { content: "paragraph+" },
    codeBlock: { content: "text*", code: true },
    hardBreak: { inline: true, group: "inline" },
    image: { inline: true, group: "inline" },
    text: { group: "inline" },
  },
  marks: { bold: {}, link: { inclusive: false, attrs: { href: {} } } },
});
const docOf = (...texts) => schema.node("doc", null, texts.map((t) => schema.node("paragraph", null, t ? [schema.text(t)] : [])));
const covered = (doc, matches) => matches.map((m) => doc.textBetween(m.from, m.to));

const doc = docOf("İstanbul Paris");
assert.deepEqual(covered(doc, findMatches(doc, "paris", false)), ["Paris"], "a match after İ covers exactly Paris");
assert.deepEqual(covered(doc, findMatches(doc, "Paris", true)), ["Paris"], "match case is unchanged");
assert.deepEqual(covered(doc, findMatches(doc, "istanbul", false)), ["İstanbul"], "İ folds to i and the match covers the whole word");
assert.deepEqual(covered(doc, findMatches(doc, "İSTANBUL", false)), ["İstanbul"], "a query holding İ folds the same way");

const two = docOf("İİ paris PARIS İ Paris");
assert.deepEqual(covered(two, findMatches(two, "paris", false)), ["paris", "PARIS", "Paris"], "every match in a node with several İ");

// Replace All through the plugin, on a minimal editor (state + view.dispatch).
const plugins = findReplace().config.addProseMirrorPlugins.call({});
function open(doc) {
  const state = EditorState.create({ doc, plugins: [...plugins, ...commentRanges().config.addProseMirrorPlugins.call({}), history()] });
  const editor = { state };
  editor.view = { dispatch: (tr) => { editor.state = editor.state.apply(tr); } };
  return editor;
}
const editor = open(doc);
const found = findSet(editor, "paris");
assert.equal(found.count, 1);
const result = replaceAll(editor, "X");
assert.equal(result.replaced, 1);
assert.equal(editor.state.doc.textContent, "İstanbul X", "Replace All replaces exactly Paris");

console.log("find-replace: matches keep source positions after İ");

const text = (s) => schema.text(s);
const bold = (s) => schema.text(s, [schema.mark("bold")]);
const link = (s) => schema.text(s, [schema.mark("link", { href: "/birds" })]);
const block = (kind, ...content) => schema.node(kind, null, content);
const line = (...content) => block("doc", block("paragraph", ...content));

test("a partly bold word and a plain word count, wrap and replace together", () => {
  const before = line(text("blue"), bold("bird"), text(" bluebird"));
  const e = open(before);
  assert.equal(findSet(e, "bluebird").count, 2);
  assert.deepEqual([e.state.selection.from, e.state.selection.to], [1, 9]);
  assert.equal(findStep(e, -1).index, 1);
  assert.deepEqual([e.state.selection.from, e.state.selection.to], [10, 18]);
  assert.equal(findStep(e, 1).index, 0);
  const after = replaceAll(e, "OWL");
  assert.deepEqual([after.replaced, after.count, after.index], [2, 0, -1]);
  assert.ok(e.state.doc.eq(line(text("OWL OWL"))));
  assert.ok(undo(e.state, e.view.dispatch));
  assert.ok(e.state.doc.eq(before));
  assert.ok(redo(e.state, e.view.dispatch));
  assert.equal(e.state.doc.textContent, "OWL OWL");
});

test("Replace keeps the first letter's link and leaves neighboring marks and comments alone", () => {
  const e = open(line(bold("A "), link("blue"), bold("bird B"), link(" C"), text(" bluebird")));
  const point = (offset) => ({ blockId: "p", offset });
  setCommentRanges(e, [{ id: "note", anchor: point(11), head: point(14) }]);
  findSet(e, "bluebird");
  assert.equal(replaceCurrent(e, "OWL").count, 1);
  assert.ok(e.state.doc.eq(line(bold("A "), link("OWL"), bold(" B"), link(" C"), text(" bluebird"))));
  assert.deepEqual([e.state.selection.from, e.state.selection.to], [6, 6]);
  assert.equal(findStep(e, 0).index, 0);
  assert.equal(e.state.selection.from, 11);
  assert.deepEqual(commentRangesState(e).map((r) => [r.id, r.text]), [["note", "B C"]]);
});

test("adjacent hits take precedence over overlaps and replacement text is not searched again", () => {
  const e = open(line(bold("a"), text("aa"), link("aa")));
  assert.deepEqual(findMatches(e.state.doc, "aa"), [{ from: 1, to: 3 }, { from: 3, to: 5 }]);
  findSet(e, "aa");
  assert.equal(replaceAll(e, "aaa").replaced, 2);
  assert.ok(e.state.doc.eq(line(bold("aaa"), text("aaa"), link("a"))));
  assert.equal(replaceAll(e, "").replaced, 3);
  assert.ok(e.state.doc.eq(line(link("a"))));
});

test("case folding keeps source positions across marks, accents and emoji", () => {
  const d = line(text("İ😀 CAF"), bold("É🐦 ca"), link("fé🐦"));
  assert.deepEqual(covered(d, findMatches(d, "café🐦", false)), ["CAFÉ🐦", "café🐦"]);
  assert.deepEqual(covered(d, findMatches(d, "café🐦", true)), ["café🐦"]);
});

test("blocks, cells, breaks and inline objects separate runs even in a multiline query", () => {
  const cell = (s) => block("cell", block("paragraph", text(s)));
  const d = block("doc", block("heading", text("blue")), block("paragraph", text("birdblue")),
    block("paragraph", text("bird")), cell("blue"), cell("bird"), block("codeBlock", text("blue\nbird")),
    block("paragraph", text("blue"), block("hardBreak"), text("birdblue"), block("image"), bold("bird")));
  assert.deepEqual(findMatches(d, "bluebird"), []);
  assert.deepEqual(findMatches(d, "blue\nbird"), []);
  assert.equal(findMatches(d, "bird").length, 6);
});

test("Replace All is separate from typing on either side", () => {
  const e = open(docOf("bir"));
  e.view.dispatch(e.state.tr.insertText("d", 4));
  findSet(e, "bird");
  replaceAll(e, "owl");
  e.view.dispatch(e.state.tr.insertText("s", 4));
  for (const want of ["owl", "bird", "bir"]) {
    assert.ok(undo(e.state, e.view.dispatch));
    assert.equal(e.state.doc.textContent, want);
  }
});
