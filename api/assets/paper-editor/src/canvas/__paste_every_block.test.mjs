// THE RULE for a paste (paste-vocabulary.js), held to every block and mark the definitions know: of a block the field
// does not hold, the words THE PAGE SHOWS land, in its order, and no others. What the page shows is not said here: the
// page's own renderer wrote it down (api/test/barkpark/portable_doc/render/paste_shown_test.exs).
// Run: node src/canvas/__paste_every_block.test.mjs
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { nameOf, SHOWN } from "./paste-shown.js";
import { droppedNotice, fitBlocksToVocabulary } from "./paste-vocabulary.js";
import { parseVocabulary } from "./vocabulary.js";

const PAGE = JSON.parse(readFileSync(new URL("../../../../test/support/fixtures/paper-editor/paste-shown.json", import.meta.url), "utf8"));
const FIELDS = {
  bare: parseVocabulary({ styles: ["normal"], marks: [] }),
  full: parseVocabulary({ styles: ["normal", "h2", "blockquote"], lists: ["bullet"], marks: ["strong", "code"], annotations: [{ name: "link" }] }),
};

let passed = 0;
function test(name, run) { run(); console.log("PASS " + name); passed++; }

const text = (value) => [{ type: "text", value }];
const lineOf = (block) => (block.content ?? []).map((n) => n.value).join("");
const fit = (block, field = "bare", ...sides) => fitBlocksToVocabulary([{ id: "b", ...block }], FIELDS[field], false, ...sides);
const landed = (fitted) => fitted.blocks.map(lineOf);

// A word that is nobody's, in each of the shapes the renderer was given.
const WORD = "mzkq";
const P = { id: "x", type: "paragraph", content: text(WORD) };
const SHAPES = { text: WORD, number: 98712, inline: text(WORD), blocks: [P], list: [WORD], record: [{ label: WORD, text: WORD, title: WORD, name: WORD }] };
const saysIt = (said) => /mzkq|98712/.test(JSON.stringify(said));

function put(block, way, change) {
  const copy = structuredClone(block);
  const holder = way.reduce((value, key) => value[key], copy);
  change(holder);
  return copy;
}
const alone = (holder) => { for (const key of Object.keys(holder)) if (key !== "type") delete holder[key]; };

// The blocks of which the page shows words that a paste does not land, but names the block. A change here is a choice:
// do people miss them? A list of values lands but for the records in it, and a field that points at something else but for its id.
const NAMED = ["api-endpoint", "arrayOf.value", "bar-chart", "chart", "chat-approval", "chat-plan", "chat-question", "chat-thinking", "chat-todo",
  "chat-tool-diff", "codelist", "composite", "criteria-progress", "diff", "duel", "embed", "equation", "field-reference", "gauge-list", "heatmap",
  "localizedText", "paper-links", "roadmap", "route", "sheet", "task-board", "task-detail", "task-list", "tasks"];

test("a key the page shows lands, in every record of every block; the few that only name their block are written here", () => {
  assert.ok(PAGE.keys.length > 150 && PAGE.read.length > 200, "the page's answers are read");
  const named = new Set();
  const lost = [];
  for (const { type, way, block, shows } of PAGE.keys) for (const [key, ways] of Object.entries(shows)) for (const one of ways) {
    const [shape, how] = one.split(" ");
    const sample = put(block, way, (holder) => { if (how === "alone") alone(holder); holder[key] = SHAPES[shape]; });
    for (const field of ["bare", "full"]) {
      const fitted = fit(sample, field);
      if (saysIt(field === "bare" ? landed(fitted) : fitted.blocks)) continue;
      if (fitted.dropped.length) named.add(`${type}.${key}`);
      else lost.push(`${field} ${type}.${[...way, key].join(".")} ${one}`);
    }
  }
  assert.deepEqual(lost, [], "shown on the page, and gone without a word");
  assert.deepEqual([...new Set([...named].map((each) => (NAMED.includes(each) ? each : each.split(".")[0])))].sort(), [...NAMED].sort());
});

test("a key the page does not show never lands, whatever it holds", () => {
  const wrong = [];
  for (const { type, way, block, shows } of PAGE.keys) {
    const never = [...PAGE.read, "internal_note", "createdBy", "provenance"].filter((key) => !(key in shows));
    assert.ok(never.length > 200);
    for (const [shape, value] of Object.entries(SHAPES)) for (const how of ["beside", "alone"]) {
      const sample = put(block, way, (holder) => { if (how === "alone") alone(holder); for (const key of never) if (!(key in holder)) holder[key] = value; });
      const fitted = fit(sample);
      assert.ok(!saysIt(landed(fitted)), `${type}.${way.join(".")} ${shape} ${how}: ${JSON.stringify(landed(fitted))}`);
    }
    // A key it does show, holding something it does not read there.
    for (const [key, ways] of Object.entries(shows)) for (const [shape, value] of Object.entries(SHAPES)) for (const how of ["beside", "alone"]) {
      // A block inside a mark is refused before it is stored.
      if (shape === "number" || (way[0] === "content" && ["blocks", "record"].includes(shape)) || ways.includes(`${shape} ${how}`)) continue;
      const fitted = fit(put(block, way, (holder) => { if (how === "alone") alone(holder); holder[key] = value; }));
      if (saysIt(landed(fitted))) wrong.push(`${type}.${[...way, key].join(".")} ${shape} ${how}`);
    }
  }
  assert.deepEqual(wrong, [], "the page does not show these");
});

test("whole blocks land the words the page shows, in its order, whichever of two keys holds them", () => {
  assert.ok(PAGE.whole.length > 100);
  for (const { block, shows, drawn } of PAGE.whole) {
    const fitted = fit(block);
    assert.deepEqual(landed(fitted).join(" ").match(/[a-h]word/g) ?? [], shows, JSON.stringify(block));
    if (!drawn) assert.deepEqual(fitted.dropped, [], `the page shows nothing of it, so nothing is missed: ${JSON.stringify(block)}`);
  }
  assert.ok(PAGE.whole.some(({ drawn }) => !drawn));
});

test("each block of the definitions, as the page draws it: every line that lands is on the page, in order, once", () => {
  assert.equal(PAGE.kinds.length, 90);
  const solid = (value) => value.replace(/\s+/g, "");
  for (const { type, block, page } of PAGE.kinds) {
    const fitted = fit(block);
    let from = 0;
    for (const line of landed(fitted)) {
      // The page has a row of tabs and then what they open; a paste has each tab with its own.
      if (/tabs$/.test(type)) from = 0;
      const at = solid(page).indexOf(solid(line), from);
      assert.ok(at >= 0, `${type}: "${line}" is not on the page after what landed before it`);
      from = at + solid(line).length;
    }
    assert.ok(!fitted.dropped.includes("an unknown block"), `${type} has a row`);
    assert.ok(solid(page) === "" || fitted.blocks.length || fitted.dropped.length, `${type} is not lost in silence`);
    const ids = fitted.blocks.map((each) => each.id);
    assert.equal(new Set(ids).size, ids.length, `${type}: each part has its own id`);
    assert.ok(fitted.blocks.every((each) => each.type === "paragraph" && each.id), type);
  }
});

test("every word the page draws lands, its own words too, or the block is named", () => {
  const silent = [];
  for (const { type = "", block, page } of [...PAGE.kinds, ...PAGE.whole]) {
    const fitted = fit(block);
    if (fitted.dropped.length) continue;
    let rest = landed(fitted).join(" ").toLowerCase();
    for (const word of page.toLowerCase().match(/[\p{L}\d]+/gu) ?? []) {
      if (rest.includes(word)) rest = rest.replace(word, " ");
      else silent.push(`${type || JSON.stringify(block)}: ${word}`);
    }
  }
  // A sign on the page's frame: a terminal's "live", and the numbers in front of a table of contents.
  assert.deepEqual([...new Set(silent)].sort(), ["terminal: live", "toc: 1", "toc: 2"]);
});

test("a form's own answers, yes and no and a scale, are told of", () => {
  for (const type of ["yesno", "scale"]) assert.deepEqual([landed(fit({ type: "form", questions: [{ type, prompt: "Kommer du?" }] })), fit({ type: "form", questions: [{ type, prompt: "Kommer du?" }] }).dropped], [["Kommer du?"], ["block:Form"]]);
  assert.deepEqual(fit({ type: "form", questions: [{ type: "text", prompt: "Kommer du?" }] }).dropped, []);
});

test("something in the text that shows no words of its own is told of", () => {
  assert.deepEqual(fit({ type: "paragraph", content: [...text("Se "), { type: "equation", tex: "x^2" }] }).dropped, ["something in the text"]);
});

test("a part of a line keeps only what a field stores of it, at every depth", () => {
  const hidden = { internal_note: WORD, createdBy: WORD };
  const parts = [{ type: "text", value: "a", marks: [{ type: "strong", ...hidden }] }, { type: "code", value: "b" }, { type: "strong", children: [{ type: "text", value: "c", ...hidden }] },
    { type: "link", href: "https://e.com", children: [{ type: "em", children: text("d") }] }].map((part) => ({ ...part, ...hidden }));
  for (const block of [{ type: "paragraph", content: parts }, { type: "list", items: [parts, { content: parts, children: [{ type: "list", items: [parts] }] }] }, { type: "blockquote", content: parts }, { type: "callout", content: parts }]) {
    const fitted = fit(block, "full");
    assert.ok(!saysIt(fitted.blocks), JSON.stringify(fitted.blocks));
    assert.ok(JSON.stringify(fitted.blocks).includes("https://e.com"));
  }
});

test("what a mark says in its attrs, as the page reads it there, stays: where it leads, and what it names", () => {
  const hidden = { internal_note: WORD, createdBy: WORD };
  const all = parseVocabulary({ styles: ["normal"], lists: ["bullet"], marks: ["strong", "em"], annotations: ["link", "internalLink", "blockref", "tag", "valueref"].map((name) => ({ name })) });
  for (const [type, attrs] of [["link", { href: "https://e.com" }], ["wikilink", { target: "side", alias: "Vist", docId: "p-1" }], ["wikilink", { target: "side", doc_id: "p-1" }], ["blockref", { target: "p", anchor: "b" }],
    ["tag", { name: "emne" }], ["valueref", { target: "p", field: "pris", as: "x", fallback: "42", label: "Pris" }], ["bold", undefined], ["italic", undefined]]) {
    const line = [{ type: "text", value: "Ord", marks: [{ type, ...hidden, ...(attrs ? { attrs: { ...attrs, ...hidden } } : { attrs: hidden }) }] }];
    for (const block of [{ type: "paragraph", content: line }, { type: "list", items: [line, { content: line }] }, { type: "section", blocks: [{ type: "paragraph", content: line }] }, { type: "steps", steps: [{ blocks: [{ type: "paragraph", content: line }] }] }]) {
      const said = JSON.stringify(fitBlocksToVocabulary([{ id: "b", ...block }], all, false).blocks);
      assert.ok(said.includes(JSON.stringify([{ type: "text", value: "Ord", marks: [{ type, ...(attrs ? { attrs } : {}) }] }])), `${type} in a ${block.type}: ${said}`);
      assert.ok(!saysIt(said), said);
    }
  }
  const links = parseVocabulary({ styles: ["normal"], annotations: [{ name: "internalLink" }] });
  const part = { type: "wikilink", target: "side", doc_id: "p-1", children: text("Vist") };
  assert.deepEqual(fitBlocksToVocabulary([{ id: "b", type: "paragraph", content: [{ ...part, ...hidden }] }], links, false).blocks[0].content, [part]);
});

test("a mark on a text that the field lacks goes, and the text stays; one it holds stays, however it is spelled", () => {
  const spelled = { strong: ["strong", "bold"], em: ["em", "italic"], strikethrough: ["strikethrough", "strike", "s"], underline: ["underline"], code: ["code"], link: ["link"], novelty: ["novelty"] };
  for (const [name, spellings] of Object.entries(spelled)) for (const type of spellings) for (const mark of [type, { type }, { type, href: "https://e.com" }]) for (const key of ["value", "text"]) {
    const line = [{ type: "text", [key]: "Ord", marks: [mark] }];
    const holder = parseVocabulary({ styles: ["normal"], marks: [name], annotations: name === "link" ? [{ name }] : [] });
    const marksIn = (vocab) => fitBlocksToVocabulary([{ id: "b", type: "paragraph", content: line }], vocab, false).blocks[0].content.map((n) => [n.value, n.marks?.length ?? 0]);
    assert.deepEqual(marksIn(FIELDS.bare), [["Ord", 0]], JSON.stringify(mark));
    if (holder.marks.includes(name) || holder.annotations.includes(name)) assert.deepEqual(marksIn(holder), [["Ord", 1]], JSON.stringify(mark));
  }
});

test("a text or code under a list item, where the field shows only lists, is told of and not stored", () => {
  for (const [child, name] of [[P, "block:Paragraph"], [{ type: "code", value: WORD }, "block:Code"]]) {
    const list = { type: "list", items: [{ content: text("En"), children: [child, { type: "list", items: [text("To")] }] }] };
    const held = fit(list, "full");
    assert.deepEqual([saysIt(held.blocks), held.dropped, JSON.stringify(held.blocks).includes("To")], [false, [name], true]);
    assert.deepEqual([landed(fit(list)), fit(list).dropped], [["En", WORD, "To"], []]);
  }
});

test("a block the table does not know is always told of, and nothing of it lands", () => {
  for (const block of [{ type: "novelty", title: "Navn", text: "Hei" }, { type: "novelty" }, { type: "h7", text: "Hei" }, { type: "bpStep", blocks: [P] }, { type: "constructor", text: "Hei" }]) {
    const fitted = fit(block);
    assert.deepEqual([fitted.blocks, fitted.dropped], [[], ["an unknown block"]], block.type);
  }
});

test("a block under an older name is read as the one it is now, held or not", () => {
  const full = (block) => fit(block, "full").blocks;
  assert.deepEqual(full({ type: "h2", text: "Topp" }), [{ id: "b", type: "heading", level: 2, text: "Topp" }]);
  assert.equal(full({ type: "quote", text: "Ord" })[0].type, full({ type: "blockquote", text: "Ord" })[0].type);
  assert.deepEqual(landed(fit({ type: "quote", text: "Ord", cite: "Ibsen" })), ["Ord", "Ibsen"]);
  assert.deepEqual([full({ type: "bulleted_list", items: ["En"] })[0].type, landed(fit({ type: "numbered_list", items: ["En", "To"] }))], ["list", ["En", "To"]]);
});

test("the one text that lands though the page leaves it blank: a cell or a list item whose content is a bare text", () => {
  assert.deepEqual(landed(fit({ type: "table", rows: [["Nord", { content: "12", align: "right", note: "skjult" }]] })), ["Nord", "12"]);
  assert.deepEqual(landed(fit({ type: "list", items: [{ content: "En", note: "skjult" }] })), ["En"]);
});

test("a block is told of by a name people know", () => {
  const dropped = PAGE.kinds.flatMap(({ block }) => fit(block).dropped);
  assert.ok(dropped.length > 25);
  for (const said of [...dropped, ...Object.keys(SHOWN).map((type) => `block:${nameOf(type)}`)]) {
    assert.match(said, /^(an image|a video|an embed|a diagram|an unknown block|something in the text|the name on a quote|block:[A-Z][A-Za-z ]+)$/);
    assert.ok(!/bp[A-Z]|undefined|null/.test(said), said);
  }
  const said = JSON.parse(readFileSync(new URL("../../../../priv/portable_doc/goldens/i18n/paper-canvas.nb-NO.json", import.meta.url), "utf8"));
  const strings = said.strings ?? said;
  for (const [type, row] of Object.entries(SHOWN)) if (row.unsaid && !["Image", "Video", "Embed", "Diagram"].includes(row.name)) assert.ok(row.name in strings, `${type}: "${row.name}" is said in the reader's language`);
  for (const each of ["an unknown block", "something in the text", "the name on a quote"]) assert.ok(each in strings, each);
  assert.match(droppedNotice(fit({ type: "chart", series: [{ label: "A", points: [1] }] }).dropped), /Left out: a Chart block\./);
});

test("a field that points at something else gives the title that was looked up, never the id", () => {
  for (const [type, key] of [["field-reference", "_ref_title"], ["codelist", "_code_label"]]) {
    for (const value of ["person-123", { _type: "reference", _ref: "person-123" }]) {
      const fitted = fit({ type, label: "Forfatter", value });
      assert.deepEqual(landed(fitted), ["Forfatter"]);
      if (typeof value === "string") assert.deepEqual(fitted.dropped, ["block:Field"]);
    }
    assert.deepEqual([landed(fit({ type, label: "Forfatter", value: "person-123", [key]: "Kari" })), fit({ type, label: "Forfatter", value: "person-123", [key]: "Kari" }).dropped], [["Forfatter", "Kari"], []]);
  }
  const image = fit({ type: "field-image", label: "Bilde", value: { url: "https://e.com/a.png", assetId: "image-1" } });
  assert.deepEqual([landed(image), image.dropped], [["Bilde"], ["an image"]]);
});

test("the name on a pullquote, which nobody sees, is told of when the copy reached it; the one under a quote lands", () => {
  const quote = (type) => ({ type, content: text("Ord"), cite: "Ibsen" });
  assert.deepEqual([landed(fit(quote("pullquote"))), fit(quote("pullquote")).dropped], [["Ord"], ["the name on a quote"]]);
  assert.deepEqual([landed(fit(quote("pullquote"), "bare", 0, 1)), fit(quote("pullquote"), "bare", 0, 1).dropped], [["Ord"], []]);
  assert.deepEqual([landed(fit(quote("blockquote"))), fit(quote("blockquote")).dropped], [["Ord", "Ibsen"], []]);
  assert.deepEqual([landed(fit(quote("blockquote"), "bare", 0, 1)), fit(quote("blockquote"), "bare", 0, 1).dropped], [["Ord"], []]);
});

test("a copy from inside a card, a note or a terminal brings none of what stands over and under it", () => {
  const card = { type: "card", slots: { media: [{ type: "image", src: "https://x.no/a.png", alt: "Alt" }], title: [{ type: "heading", text: "Tittel" }], body: [P], action: [{ type: "action", label: "Knapp", href: "https://x.no" }] } };
  assert.deepEqual([landed(fit(card, "bare", 1, 1)), fit(card, "bare", 1, 1).dropped], [[WORD], []]);
  assert.deepEqual([landed(fit(card)), fit(card).dropped], [["Tittel", WORD, "Knapp"], ["an image", "block:Button"]]);
  assert.deepEqual(landed(fit({ type: "note", label: "Merk", lead: "Kort", text: "Hei" }, "bare", 1, 1)), ["Hei"]);
  assert.deepEqual(landed(fit({ type: "terminal", title: "Topp", children: [P], footer: "Bunn" }, "bare", 2, 2)), [WORD]);
});

test("boxes in boxes, a hundred deep, take no time", () => {
  let block = P;
  for (let i = 0; i < 100; i++) block = { type: "callout", content: text("a"), slots: { body: [block] } };
  const start = Date.now();
  assert.equal(landed(fit(block)).length, 101);
  assert.ok(Date.now() - start < 1000);
});

console.log(`\n${passed} passed`);
