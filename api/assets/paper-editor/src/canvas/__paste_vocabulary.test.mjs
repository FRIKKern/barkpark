// fitBlocksToVocabulary: a paste is fitted to the field's vocabulary node by
// node and never dropped whole (task-76c5440175affe20).
// Run: node src/canvas/__paste_vocabulary.test.mjs
import assert from "node:assert/strict";
import { fitBlocksToVocabulary, blocksNeedFitting, droppedNotice } from "./paste-vocabulary.js";
import { parseVocabulary } from "./vocabulary.js";

const SANITY = parseVocabulary({ styles: ["normal", "h2", "h3", "blockquote"], lists: ["bullet"], marks: ["strong", "em", "code"], annotations: [{ name: "link" }] });
const BARE = parseVocabulary({ styles: ["normal"], marks: [] });
const txt = (value) => [{ type: "text", value }];
const types = (r) => r.blocks.map((b) => b.type);

let passed = 0;
function test(name, run) { run(); console.log("PASS " + name); passed++; }

test("a blockquote becomes the field's quote block (the blockquote STYLE is the pullquote)", () => {
  const r = fitBlocksToVocabulary([{ id: "q", type: "blockquote", content: txt("MD quote") }], SANITY);
  assert.deepEqual(r.blocks, [{ id: "q", type: "pullquote", content: txt("MD quote") }]);
  assert.deepEqual(r.dropped, []);
});

test("a quote in a field with no quote style becomes a paragraph, text kept", () => {
  const r = fitBlocksToVocabulary([{ id: "q", type: "blockquote", content: txt("Kept") }], BARE);
  assert.deepEqual(r.blocks, [{ id: "q", type: "paragraph", content: txt("Kept") }]);
});

test("a table becomes one paragraph per cell, header first", () => {
  const table = { id: "t", type: "table", head: [txt("A"), txt("B")], rows: [[txt("1"), txt("2")]] };
  const r = fitBlocksToVocabulary([table], SANITY);
  assert.deepEqual(r.blocks.map((b) => b.content[0].value), ["A", "B", "1", "2"]);
  assert.deepEqual(new Set(types(r)), new Set(["paragraph"]));
  assert.equal(new Set(r.blocks.map((b) => b.id)).size, 4, "each cell paragraph has its own id");
});

test("a code block becomes a paragraph with a code mark, or plain text without one", () => {
  const code = { id: "c", type: "code", value: "const x = 1" };
  assert.deepEqual(fitBlocksToVocabulary([code], SANITY).blocks, [{ id: "c", type: "paragraph", content: [{ type: "code", value: "const x = 1" }] }]);
  assert.deepEqual(fitBlocksToVocabulary([code], BARE).blocks, [{ id: "c", type: "paragraph", content: txt("const x = 1") }]);
});

test("an image is left out and named; a figure keeps its caption text", () => {
  const r = fitBlocksToVocabulary([{ id: "i", type: "image", src: "x.png", alt: "" }, { id: "p", type: "paragraph", content: txt("After") }], SANITY);
  assert.deepEqual(types(r), ["paragraph"]);
  assert.deepEqual(r.dropped, ["an image"]);
  const f = fitBlocksToVocabulary([{ id: "f", type: "figure", caption: "A caption", children: [] }], SANITY);
  assert.deepEqual(f.blocks, [{ id: "f", type: "paragraph", content: txt("A caption") }]);
  assert.deepEqual(f.dropped, ["an image"]);
});

test("a title or a summary comes first, on its own, unless the copy began inside of the block", () => {
  const callout = { id: "c", type: "callout", title: "Husk", content: txt("Kropp") };
  const box = { id: "e", type: "expandable", summary: "Mer", blocks: [callout, { id: "p", type: "paragraph", content: txt("Inni") }] };
  const said = (block, open, end) => fitBlocksToVocabulary([block], BARE, false, open, end).blocks.map((b) => b.content[0].value);
  assert.deepEqual(fitBlocksToVocabulary([callout], BARE), { blocks: [{ id: "c", type: "paragraph", content: txt("Husk") }, { id: "c-1", type: "paragraph", content: txt("Kropp") }], dropped: [] });
  assert.deepEqual([0, 1, 2].map((open) => said(box, open)), [["Mer", "Husk", "Kropp", "Inni"], ["Husk", "Kropp", "Inni"], ["Kropp", "Inni"]]);
  assert.deepEqual(fitBlocksToVocabulary([{ ...box, blocks: [] }, { id: "p", type: "paragraph", content: txt("Inni") }], BARE, false, 1), { blocks: [{ id: "p", type: "paragraph", content: txt("Inni") }], dropped: [] }, "a box the browser took its words out of");
  const two = fitBlocksToVocabulary([callout, { ...callout, id: "d" }], BARE, false, 1).blocks.map((b) => b.content[0].value);
  assert.deepEqual(two, ["Kropp", "Husk", "Kropp"]);
  const quote = { id: "q", type: "blockquote", cite: "Ibsen", content: txt("Ord") };
  assert.deepEqual(fitBlocksToVocabulary([quote], BARE).blocks, [{ id: "q", type: "paragraph", content: txt("Ord") }, { id: "q-1", type: "paragraph", content: txt("Ibsen") }]);
  assert.deepEqual([said(quote, 0, 0), said(quote, 1, 0), said(quote, 0, 1), said({ ...quote, cite: " " }, 0)], [["Ord", "Ibsen"], ["Ord", "Ibsen"], ["Ord"], ["Ord"]], "the name stands below the words: it is copied when the copy runs past it");
  assert.deepEqual(fitBlocksToVocabulary([quote, { ...quote, id: "r" }], BARE, false, 0, 1).blocks.map((b) => b.content[0].value), ["Ord", "Ibsen", "Ord"]);
  const footed = { id: "t", type: "terminal", title: "Topp", footer: "Bunn", children: [{ id: "p", type: "paragraph", content: txt("En") }, { ...quote, id: "s" }] };
  assert.deepEqual([[0, 0], [2, 0], [0, 2], [2, 1]].map(([open, end]) => said(footed, open, end)), [["Topp", "En", "Ord", "Ibsen", "Bunn"], ["En", "Ord", "Ibsen", "Bunn"], ["Topp", "En", "Ord"], ["En", "Ord", "Ibsen"]]);
  const columns = { id: "k", type: "columns", columns: [[callout], [{ ...quote, id: "u" }]] };
  assert.deepEqual([said(columns, 0, 0), said(columns, 3, 3), said(columns, 2, 2)], [["Husk", "Kropp", "Ord", "Ibsen"], ["Kropp", "Ord"], ["Husk", "Kropp", "Ord", "Ibsen"]]);
  const steps = { id: "w", type: "steps", steps: [{ title: "En", blocks: [callout] }, { title: "To", blocks: [{ ...quote, id: "u" }] }] };
  assert.deepEqual([said(steps, 0, 0), said(steps, 4, 4)], [["En", "Husk", "Kropp", "To", "Ord", "Ibsen"], ["Kropp", "To", "Ord"]]);
  const turned = { ...steps, steps: [steps.steps[1], { title: "Tre", blocks: [{ id: "i", type: "image", src: "x.png" }, callout] }] };
  assert.deepEqual([said(turned, 0, 4), fitBlocksToVocabulary([turned], BARE).dropped], [["To", "Ord", "Ibsen", "Tre", "Husk", "Kropp"], ["an image"]]);
  assert.deepEqual(fitBlocksToVocabulary([{ ...quote, type: "pullquote" }], SANITY), { blocks: [{ id: "q", type: "pullquote", content: txt("Ord") }], dropped: ["the name on a quote"] }, "nobody sees the name on a pullquote: it is told of");
  assert.deepEqual(fitBlocksToVocabulary([quote], SANITY), { blocks: [{ id: "q", type: "pullquote", content: txt("Ord") }, { id: "q-1", type: "paragraph", content: txt("Ibsen") }], dropped: [] }, "the field's own quote does not show the name under a quote: it is a line after it");
  assert.deepEqual(fitBlocksToVocabulary([{ ...quote, type: "pullquote" }], parseVocabulary({ styles: ["blockquote"] })).blocks, [{ ...quote, type: "pullquote" }], "where the field has no line for it, it stays with the quote");
  assert.deepEqual(["", "  ", null, []].map((title) => said({ ...callout, title }, 0)), [["Kropp"], ["Kropp"], ["Kropp"], ["Kropp"]]);
  const section = { id: "s", type: "section", title: "Del", blocks: [{ id: "l", type: "list", ordered: false, items: [txt("Melk")] }, { id: "i", type: "image", src: "x.png", alt: "" }, { id: "e", type: "paragraph", content: [] }] };
  const held = fitBlocksToVocabulary([section], SANITY);
  assert.deepEqual([types(held), held.dropped], [["paragraph", "list"], ["an image"]], "what stands in it is fitted too, and what is left out is named");
  assert.deepEqual(new Set(held.blocks.map((b) => b.id)).size, 2);
});

test("headings, list kinds and marks the field lacks are coerced, never dropped", () => {
  const r = fitBlocksToVocabulary([
    { id: "h", type: "heading", level: 1, text: "Top" },
    { id: "l", type: "list", ordered: true, items: [txt("one")] },
    { id: "p", type: "paragraph", content: [{ type: "underline", children: txt("under") }, { type: "strong", children: txt("bold") }] },
  ], SANITY);
  assert.equal(r.blocks[0].level, 2);
  assert.equal(r.blocks[1].ordered, false);
  assert.deepEqual(r.blocks[2].content, [{ type: "text", value: "under" }, { type: "strong", children: txt("bold") }]);
  const bare = fitBlocksToVocabulary([{ id: "h", type: "heading", level: 2, text: "Top" }, { id: "l", type: "list", items: [txt("a"), txt("b")] }], BARE);
  assert.deepEqual(types(bare), ["paragraph", "paragraph", "paragraph"]);
});

test("an in-vocabulary paste needs no fitting (the native slice is kept)", () => {
  const blocks = [{ id: "p", type: "paragraph", content: [{ type: "strong", children: txt("b") }] }, { id: "h", type: "heading", level: 2, text: "H" }];
  assert.equal(blocksNeedFitting(blocks, SANITY), false);
  assert.equal(blocksNeedFitting([{ id: "q", type: "blockquote", content: txt("q") }], SANITY), true);
  assert.equal(blocksNeedFitting(blocks, null), false, "no vocabulary (a paper canvas) never fits");
});

test("the notice names what was left out, counted", () => {
  assert.equal(droppedNotice([]), null);
  assert.match(droppedNotice(["an image", "an image", "block:Chart"]), /Left out: an image \(×2\), a Chart block\./);
});

console.log(`\n${passed} passed`);
