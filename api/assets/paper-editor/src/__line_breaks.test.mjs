// The two line breaks a stored text can hold (line-break.js): an old newline inside a text, and the writer's own break,
// `{ "value": "\n", "marks": [{ "type": "br" }] }`. Neither may become the other, and opening a paper changes nothing.
// Run: node src/__line_breaks.test.mjs
import assert from "node:assert/strict";
import { buildCardBodyOp, buildTableCellsOp, cardBodyProjection, blockToTiptap, tableProjection, tiptapInlineToPd, tiptapToBlock } from "./convert.js";
import { nodeContentEqual, docToBlocks, runToOps, runToTiptap } from "./canvas/run-convert.js";
import { InlineOpaque, withLineBreaks } from "./marks.js";
import { OpaqueMark } from "./opaque-mark.js";
import { getSchema } from "@tiptap/core";
import StarterKit from "@tiptap/starter-kit";

const t = (value, marks) => ({ type: "text", value, ...(marks ? { marks } : {}) });
const BR = t("\n", [{ type: "br" }]);
const paragraph = (...content) => ({ id: "p-1", type: "paragraph", content });
const inlineOf = (block) => blockToTiptap(block).content[0].content;
const kinds = (block) => inlineOf(block).map((node) => node.text ?? node.type);

const TEXTS = {
  old: [t("one\ntwo")],
  own: [t("one"), BR, t("two")],
  both: [t("a\nb"), BR, { type: "em", children: [t("c\n")] }, t("\nd")],
  "with \\r\\n": [t("a\r\nb")],
  "own, with more marks": [t("one"), t("\n", ["bold", { type: "br", by: "x" }, { type: "smallcaps" }]), t("two")],
};
const HOLDERS = {
  paragraph: (content) => paragraph(...content),
  heading: (content) => ({ id: "b", type: "heading", level: 2, content }),
  list: (content) => ({ id: "b", type: "list", ordered: false, items: [content, { content, id: "x" }] }),
  checklist: (content) => ({ id: "b", type: "list", ordered: false, task: true, items: [{ content, checked: true }] }),
  callout: (content) => ({ id: "b", type: "callout", tone: "info", content }),
  ingress: (content) => ({ id: "b", type: "ingress", content }),
  pullquote: (content) => ({ id: "b", type: "pullquote", content }),
  blockquote: (content) => ({ id: "b", type: "blockquote", content }),
  table: (content) => ({ id: "b", type: "table", head: [content], rows: [[content]] }),
  card: (content) => ({ id: "b", type: "card", slots: { body: [{ type: "paragraph", content }] } }),
};
let checked = 0;
for (const [holder, make] of Object.entries(HOLDERS)) for (const [name, content] of Object.entries(TEXTS)) {
  const block = make(content);
  const doc = runToTiptap([block]);
  assert.notEqual(doc.content[0].type, "bpOpaque", `${holder}, ${name}: it can be edited`);
  assert.equal(JSON.stringify(doc).includes('"bpNewline"'), !name.startsWith("own"), `${holder}, ${name}: an old newline is an atom`);
  assert.equal(JSON.stringify(doc).includes('"hardBreak"'), name.startsWith("own") || name === "both", `${holder}, ${name}: the writer's own is a hardBreak`);
  assert.deepEqual(docToBlocks(doc), [block], `${holder}, ${name}: saved as it was`);
  assert.deepEqual(runToOps([block], doc), [], `${holder}, ${name}: nothing to send`);
  checked++;
}
for (const block of [{ id: "b", type: "heading", level: 2, text: "one\ntwo" }, { id: "b", type: "note", text: "one\ntwo" }, { id: "b", type: "list", ordered: true, items: ["one\ntwo"] }]) {
  const doc = runToTiptap([block]);
  assert.match(JSON.stringify(doc.content), /"bpNewline"/, `${block.type} of plain text: an old newline is an atom`);
  assert.deepEqual(docToBlocks(doc), [block]);
  assert.deepEqual(runToOps([block], doc), []);
  checked++;
}
assert.equal(checked, 53);

// An old newline is one text with what stands beside it, also after an edit.
assert.deepEqual(kinds(paragraph(...TEXTS.old)), ["one", "bpNewline", "two"]);
const edited = (block, type = "paragraph") => { const doc = blockToTiptap(block); doc.content[0].content.at(-1).text += "!"; return tiptapToBlock(doc, block.id, type); };
assert.deepEqual(edited(paragraph(...TEXTS.old)).content, [t("one\ntwo!")]);
assert.equal(edited({ id: "h", type: "heading", level: 2, text: "one\ntwo" }, "heading").text, "one\ntwo!", "a heading of plain text loses no newline");
assert.deepEqual(edited(paragraph(...TEXTS.own)).content, [t("one"), BR, t("two!")], "the writer's own keeps its mark");
// Text that stood in leaves of its own is still the stored text for the card and the table field.
const apart = [t("one"), t("\n"), t("two")];
assert.deepEqual(tiptapInlineToPd(inlineOf(paragraph(t("x "), { type: "chip", text: "c" }, t("one\ntwo")))), [t("x "), { type: "chip", text: "c" }, t("one\ntwo")]);
for (const content of [...Object.values(TEXTS).slice(0, 4), apart]) {
  const card = HOLDERS.card(content);
  assert.ok(cardBodyProjection(card).editable);
  const table = { id: "t", type: "table", head: null, rows: [[content]], shape: { v: 1, head: { state: "absent" }, rows: [{ kind: "array", cells: ["inline-array"] }] } };
  const { editable, doc } = tableProjection(table);
  assert.ok(editable);
  if (content !== apart) {
    assert.equal(buildCardBodyOp(cardBodyProjection(card).doc, card), null);
    assert.equal(buildTableCellsOp(doc, table), null);
  }
  doc.content[0].content[0].content[0].content.push({ type: "text", text: "!", marks: [{ type: "bold" }] });
  assert.ok(buildTableCellsOp(doc, table), "an edit beside a break is taken");
}

// The writer's own break never goes into a flat string, which cannot hold its mark.
const OWN = inlineOf(paragraph(...TEXTS.own));
const put = (block, at = (doc) => doc.content[0]) => { const doc = blockToTiptap(block); at(doc).content = structuredClone(OWN); return JSON.stringify(tiptapToBlock(doc, block.id, block.type)); };
const line = (doc) => doc.content[0].content[0].content[0];
for (const saved of [put({ id: "h", type: "heading", level: 2, text: "x" }), put({ id: "l", type: "list", items: ["x"] }, line), put({ id: "l", type: "list", items: [{ text: "x" }] }, line), put(paragraph(...TEXTS.old))]) {
  assert.match(saved, /"marks":\[\{"type":"br"\}\]/);
}

// Shift+Enter is saved as a plain "\n" for now, and the answer to that save is known as what stands here.
const live = runToTiptap([paragraph(t("onetwo"))]);
live.content[0].content = [{ type: "text", text: "one" }, { type: "hardBreak", attrs: { bpBreakSource: null } }, { type: "text", text: "two" }];
const saved = docToBlocks(live)[0];
assert.deepEqual(saved.content, apart);
assert.deepEqual(runToOps([saved], live), []);
assert.ok(nodeContentEqual(runToTiptap([saved]).content[0], live.content[0]));

// ProseMirror makes its schema's one linebreakReplacement of a "\n" in text. That must be the old newline.
const schema = getSchema([withLineBreaks(StarterKit.configure({ trailingNode: false })), InlineOpaque, OpaqueMark]);
assert.equal(schema.linebreakReplacement.name, "bpNewline");
const doc = schema.nodeFromJSON(blockToTiptap(paragraph(...TEXTS.old)));
assert.equal(doc.firstChild.content.size, 7, "one long, as the letter was");
assert.equal(doc.textContent, "one\ntwo", "and still in the block's text");
console.log(`line breaks: ${checked} blocks opened and saved unchanged, and edits, flat strings, fields and the schema passed`);
