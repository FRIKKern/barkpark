// __find_replace.test.mjs — find without match case keeps positions right after a
// character whose lowercase is longer: "İ".toLowerCase() is two UTF-16 units, so a
// whole-node toLowerCase() put every later match one character late, and Replace All
// overwrote the wrong text. Pure Node: a bare ProseMirror state, no TipTap editor.
// Run: node src/canvas/__find_replace.test.mjs   (or: npm test)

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
const docOf = (text) => schema.node("doc", null, [schema.node("paragraph", null, [schema.text(text)])]);

// The editor shape the host helpers read: `state`, and a `view.dispatch` that applies.
function editorOf(text) {
  const plugins = findReplace().config.addProseMirrorPlugins();
  const editor = { state: EditorState.create({ doc: docOf(text), plugins }) };
  editor.view = { dispatch: (tr) => { editor.state = editor.state.apply(tr); } };
  return editor;
}

let failures = 0;
function check(name, fn) {
  try {
    fn();
    console.log(`PASS  ${name}`);
  } catch (e) {
    failures++;
    console.log(`FAIL  ${name}`);
    console.log(`      ${e.message}`);
  }
}

check("find without match case covers exactly Paris after İ", () => {
  const doc = docOf("İstanbul Paris");
  const matches = findMatches(doc, "paris", false);
  assert.equal(matches.length, 1);
  assert.equal(doc.textBetween(matches[0].from, matches[0].to), "Paris");
});

check("find with match case is unchanged after İ", () => {
  const doc = docOf("İstanbul Paris");
  const matches = findMatches(doc, "Paris", true);
  assert.equal(matches.length, 1);
  assert.equal(doc.textBetween(matches[0].from, matches[0].to), "Paris");
});

check("an İ in the query still finds the same İ", () => {
  const doc = docOf("Paris İzmir");
  const matches = findMatches(doc, "İzmir", false);
  assert.equal(matches.length, 1);
  assert.equal(doc.textBetween(matches[0].from, matches[0].to), "İzmir");
});

check("replace all without match case gives İstanbul X", () => {
  const editor = editorOf("İstanbul Paris");
  findSet(editor, "paris");
  const out = replaceAll(editor, "X");
  assert.equal(out.replaced, 1);
  assert.equal(editor.state.doc.textContent, "İstanbul X");
});

if (failures) {
  console.log(`\n${failures} failing`);
  process.exit(1);
}
console.log("\nfind-replace: all passed");
