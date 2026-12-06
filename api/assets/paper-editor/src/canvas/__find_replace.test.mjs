// Find without match case keeps its positions on the source text. "İ".toLowerCase() is two
// UTF-16 units, so a lowercased copy of the text shifted every later match by one: the
// highlight landed a character late and Replace All overwrote the wrong characters.

import assert from "node:assert/strict";
import { Schema } from "@tiptap/pm/model";
import { EditorState } from "@tiptap/pm/state";
import { findMatches, findReplace, findSet, replaceAll } from "./find-replace.js";

const schema = new Schema({
  nodes: {
    doc: { content: "paragraph+" },
    paragraph: { content: "text*" },
    text: {},
  },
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
const editor = { state: EditorState.create({ doc, plugins }) };
editor.view = { dispatch: (tr) => { editor.state = editor.state.apply(tr); } };
const found = findSet(editor, "paris");
assert.equal(found.count, 1);
const result = replaceAll(editor, "X");
assert.equal(result.replaced, 1);
assert.equal(editor.state.doc.textContent, "İstanbul X", "Replace All replaces exactly Paris");

console.log("find-replace: matches keep source positions after İ");
