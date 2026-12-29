// A canvas whose vocabulary holds only paragraphs, italic and links (one paragraph on a host's page).
//
//   1. A pasted table or nested list keeps every word, once and in order, as paragraphs, and one undo
//      takes the paste back. __fixtures/paste-table-cases.json holds the clipboards; `judge` holds the rule.
//   2. Block shortcuts and Markdown typing change nothing, and the typed characters stay.
// Run: node src/canvas/__italic_link_only_mounted.test.mjs
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { leaves, mount, paragraph, paste, press, run, select, tick, type } from "./__mounted_canvas.mjs";

const VOCABULARY = JSON.stringify({ styles: ["normal"], lists: [], marks: ["em"], annotations: [{ name: "link" }], of: [] });
const { cases: PASTES } = JSON.parse(readFileSync(new URL("./__fixtures/paste-table-cases.json", import.meta.url), "utf8"));
const only = (blocks) => mount({ "data-vocabulary": VOCABULARY }, blocks);
const cases = [];
const test = (name, check) => cases.push([name, check]);

// ── 1. pasted tables and lists ───────────────────────────────────────────────
const GUIDE = "https://example.org/guide";
const SENTENCE = [paragraph("p-1", "Before the table and after it.")];
const PLACES = {
  alone: { blocks: [paragraph("p-1", "")], at: [1, 1], before: "", after: "" },
  middle: { blocks: SENTENCE, at: [18, 18], before: "Before the table ", after: "and after it." },
  "over selection": { blocks: SENTENCE, at: [12, 17], before: "Before the ", after: " and after it." },
  "in italic link": {
    blocks: [paragraph("p-1", "A lamp. ", { type: "em", children: [{ type: "link", href: GUIDE, children: [{ type: "text", value: "Read the guide" }] }] }, " first.")],
    at: [14, 14], before: "A lamp. Read ", after: "the guide first.",
  },
};
const live = (canvas) => canvas.recoverySnapshot().blocks;
const bare = (text) => text.replace(/\s+/g, "");
const textOf = (all) => all.map((leaf) => leaf.text).join("");
const inOrder = (list) => new RegExp(list.map((each) => each.trim().replace(/[.*+?^${}()|[\]\\]/g, "\\$&").replace(/\s+/g, "\\s+")).join("\\s+"));
const withoutIds = (blocks) => blocks.map(({ id: _id, ...block }) => block);

// The runs that paint `target`.
function look(all, target) {
  const at = textOf(all).indexOf(target);
  assert.ok(at >= 0, `"${target}" is there`);
  let from = 0;
  return all.filter((leaf) => {
    const start = from;
    from += leaf.text.length;
    return start < at + target.length && from > at;
  });
}

assert.equal(PASTES.length, 27, "every paste case is here");
for (const each of PASTES) {
  test(`paste: ${each.name}`, async () => {
    const place = PLACES[each.where];
    const canvas = await only(place.blocks);
    select(canvas, ...place.at);
    const start = live(canvas);
    paste(canvas, each.html, each.plain);
    await tick(20);
    const pasted = live(canvas);
    const all = leaves(pasted);
    const text = textOf(all);
    const notice = canvas.querySelector("[data-bp-paste-notice]")?.textContent ?? "";
    assert.equal(bare(text), bare(place.before + each.words.join("") + place.after), `none lost, none twice, in order (notice: "${notice}")`);
    assert.match(text, inOrder(each.words), "no two cells or lines run together");
    assert.ok(pasted.every((block) => block.type === "paragraph"), "only paragraphs");
    assert.equal(new Set(pasted.map((block) => block.id)).size, pasted.length, "each block has its own id");
    // This field has no lists, so the numbers of one are left out, and told.
    assert.equal(notice !== "", /<img|<ol/.test(each.html), `a notice only when something was left out: "${notice}"`);
    for (const mark of each.marks) for (const leaf of look(all, mark.words)) {
      assert.deepEqual([!!leaf.italic, leaf.href, !!leaf.bold], [!!mark.italic, mark.href, false], mark.words);
    }
    if (each.where === "in italic link") for (const old of ["Read ", "the guide"]) for (const leaf of look(all, old)) {
      assert.deepEqual([leaf.italic, leaf.href], [true, GUIDE], `"${old}" keeps its formatting`);
    }
    assert.equal(canvas.undo(), true, "there is a step to undo");
    assert.deepEqual(live(canvas), start, "one undo takes the whole paste back");
    assert.equal(canvas.can("undo"), false, "and nothing is left to undo");
    assert.equal(canvas.redo(), true);
    assert.deepEqual(withoutIds(live(canvas)), withoutIds(pasted), "redo brings all of it back");
  });
}

test("paste: at the edges of a paragraph a table leaves no empty line", async () => {
  for (const [at, want] of [[1, ["North", "South", "Here"]], [5, ["Here", "North", "South"]]]) {
    const canvas = await only([paragraph("p-1", "Here")]);
    select(canvas, at);
    paste(canvas, "<table><tr><td>North</td></tr><tr><td>South</td></tr></table>", "North\nSouth");
    assert.deepEqual(live(canvas).map((block) => textOf(leaves([block])).trim()), want);
    canvas.remove();
  }
});

test("paste: a table and a list a paper's canvas copied keep their words too", async () => {
  const nested = { type: "list", ordered: false, items: ["Wool"] };
  const paper = await mount({}, [
    { id: "t-1", type: "table", head: ["Wing", "Rooms"], rows: [["North", { content: "12", align: "right" }]] },
    { id: "l-1", type: "list", ordered: false, items: [{ content: [{ type: "text", value: "Coat" }], children: [nested] }, "Boots"] },
  ]);
  const { view } = paper._editor;
  const { dom, text } = view.serializeForClipboard(paper._editor.state.doc.slice(0, paper._editor.state.doc.content.size));
  const canvas = await only(SENTENCE);
  select(canvas, 18);
  paste(canvas, dom.innerHTML, text);
  assert.match(textOf(leaves(live(canvas))), /Before the table\s+Wing\s+Rooms\s+North\s+12\s+Coat\s+Wool\s+Boots\s+and after it\./);
});

test("paste: in a list, a table lands after the list", async () => {
  const canvas = await mount(
    { "data-vocabulary": JSON.stringify({ styles: ["normal"], lists: ["bullet"], marks: ["em"], annotations: [], of: [] }) },
    [{ id: "l-1", type: "list", ordered: false, items: [[{ type: "text", value: "Coat" }]] }],
  );
  select(canvas, 5);
  paste(canvas, "<table><tr><td>North</td><td>South</td></tr></table>", "North\tSouth");
  assert.deepEqual(live(canvas).map((block) => block.type), ["list", "paragraph", "paragraph"]);
  assert.equal(bare(textOf(leaves(live(canvas)))), "CoatNorthSouth");
});

test("paste: a Google Docs table", async () => {
  const cell = (text, style = "") => `<td style="border:solid #000 1pt;vertical-align:top"><p dir="ltr" style="line-height:1.2"><span style="font-size:11pt;font-family:Arial;${style}">${text}</span></p></td>`;
  const canvas = await only();
  select(canvas, 1);
  paste(canvas, `<meta charset="utf-8"><b style="font-weight:normal;" id="docs-internal-guid-1"><div dir="ltr" align="left"><table style="border:none"><colgroup><col width="300" /><col width="300" /></colgroup><tbody>` +
    `<tr style="height:0pt">${cell("Wing", "font-weight:700")}${cell("Rooms")}</tr><tr style="height:0pt">${cell("North", "font-style:italic")}${cell("12")}</tr></tbody></table></div></b>`, "Wing\tRooms\nNorth\t12");
  assert.deepEqual(live(canvas).map((block) => block.content), [
    [{ type: "text", value: "Wing" }], [{ type: "text", value: "Rooms" }],
    [{ type: "em", children: [{ type: "text", value: "North" }] }], [{ type: "text", value: "12" }],
  ]);
});

for (const [name, html, text, want] of [
  ["two levels", "<ul><li>Coat <b>warm</b><ul><li><b>Wool</b> <em>soft</em></li></ul></li><li>Boots</li></ul>", "Coat warm\nWool soft\nBoots", "Coat warm Wool soft Boots"],
  ["three levels", "<ol><li><b>Coat</b><ul><li>Wool<ul><li>Red <b>dye</b></li></ul></li></ul></li><li>Boots</li></ol>", "Coat\nWool\nRed dye\nBoots", "Coat Wool Red dye Boots"],
  ["a checklist", "", "- [ ] **Coat** warm\n- [x] Boots", "**Coat** warm Boots"],
]) {
  test(`paste: a list with bold in it where lists are allowed and bold is not: ${name}`, async () => {
    const canvas = await mount({ "data-vocabulary": JSON.stringify({ styles: ["normal"], lists: ["bullet", "number"], marks: ["em"], annotations: [], of: [] }) });
    select(canvas, 1);
    paste(canvas, html, text);
    const [block, ...rest] = live(canvas);
    const all = leaves([block]);
    assert.deepEqual([block.type, rest.length], ["list", 0], "still one list");
    assert.equal(bare(textOf(all)), bare(want));
    assert.ok(!all.some((leaf) => leaf.bold), "without the bold");
    if (html.includes("<em>")) assert.ok(look(all, "soft").every((leaf) => leaf.italic), "the italic stays");
    assert.equal(canvas.undo(), true);
    assert.equal(bare(textOf(leaves(live(canvas)))), "", "one undo takes it back");
  });
}

test("paste: without a vocabulary a table is still a table, and an odd one is still refused", async () => {
  const canvas = await mount();
  select(canvas, 1);
  paste(canvas, "<table><tr><td>North</td><td>South</td></tr></table>", "North\tSouth");
  assert.equal(live(canvas)[0].type, "table");
  canvas.remove();
  const other = await mount();
  select(other, 1);
  paste(other, "<table><caption>Rooms</caption><tr><td>North</td></tr></table>", "Rooms\nNorth");
  assert.equal(bare(textOf(leaves(live(other)))), "");
  assert.match(other.querySelector("[data-bp-paste-notice]").textContent, /Nothing was pasted/);
});

// ── 2. block shortcuts and Markdown typing ───────────────────────────────────
const MOD = { ctrlKey: true };
const digit = (canvas, n, held) => press(canvas, String(n), { code: `Digit${n}`, keyCode: 48 + n, ...MOD, ...held });
const CHORDS = [
  ...[0, 1, 2, 3, 4, 5, 6, 7, 8].map((n) => [`Mod+Shift+${n}`, (canvas) => digit(canvas, n, { shiftKey: true })]),
  ...[1, 2, 3, 4, 5, 6].map((n) => [`Mod+Alt+${n}`, (canvas) => digit(canvas, n, { altKey: true })]),
  ["Mod+Alt+C", (canvas) => press(canvas, "c", { code: "KeyC", keyCode: 67, altKey: true, ...MOD })],
];
for (const [name, chord] of CHORDS) {
  test(`${name} changes nothing`, async () => {
    const canvas = await only([paragraph("p-1", "A lamp")]);
    select(canvas, 3);
    const before = canvas._editor.getJSON();
    chord(canvas);
    assert.deepEqual(canvas._editor.getJSON(), before);
  });
}

const plainLines = (canvas) => canvas._editor.getJSON().content.map((node) => {
  assert.equal(node.type, "paragraph");
  return (node.content ?? []).map((leaf) => {
    assert.deepEqual([leaf.type, leaf.marks], ["text", undefined]);
    return leaf.text;
  }).join("");
});
for (const typed of ["# ", "## ", "- ", "* ", "1. ", "[ ] ", "[] ", "[x] ", "> ", "```", "``` ", "**bold**", "__bold__", "`code`", "==mark==", "~~gone~~"]) {
  test(`typed "${typed}" stays as typed`, async () => {
    const canvas = await only();
    select(canvas, 1);
    type(canvas, typed);
    assert.deepEqual(plainLines(canvas), [typed]);
    type(canvas, "x");
    assert.deepEqual(plainLines(canvas), [`${typed}x`], "and typing goes on after it");
  });
}
for (const typed of ["#", "-", "1."]) {
  test(`Enter after "${typed}" still starts a new line`, async () => {
    const canvas = await only();
    select(canvas, 1);
    type(canvas, typed);
    press(canvas, "Enter", { code: "Enter", keyCode: 13 });
    assert.deepEqual(plainLines(canvas), [typed, ""]);
  });
}
test("a checklist is refused by every way in: pasted, by command, turned into", async () => {
  for (const [html, text, want = ["Coat", "Boots"]] of [
    ["", "- [ ] Coat\n- [x] Boots", ["- [ ] Coat", "- [x] Boots"]],
    ['<ul data-type="taskList"><li data-type="taskItem" data-checked="true"><p>Coat</p></li><li data-type="taskItem"><p>Boots</p></li></ul>', "Coat\nBoots"],
  ]) {
    const canvas = await only();
    select(canvas, 1);
    paste(canvas, html, text);
    assert.deepEqual(plainLines(canvas), want);
    canvas.remove();
  }
  const canvas = await only([paragraph("p-1", "Coat")]);
  select(canvas, 2);
  for (const kind of ["task", "bullet", "number"]) canvas.toggleList(kind);
  canvas._editor.commands.toggleTaskList();
  assert.deepEqual(plainLines(canvas), ["Coat"]);
});

// ── 3. a mark shortcut with nothing selected ─────────────────────────────────
// Each marks what is typed next. A mark the field refuses would take those letters with it.
const MARK_CHORDS = [
  ["Mod+B", "bold", "b", 66], ["Mod+U", "underline", "u", 85], ["Mod+E", "code", "e", 69],
  ["Mod+Shift+S", "strike", "S", 83, true], ["Mod+Shift+H", "highlight", "H", 72, true],
  ["Mod+,", "subscript", ",", 188], ["Mod+.", "superscript", ".", 190],
];
const marked = (canvas) => canvas._editor.getJSON().content.flatMap((node) => (node.content ?? []).map((leaf) => [leaf.text, ...(leaf.marks ?? []).map((mark) => mark.type)]));
const BOLD = [paragraph("p-1", "A ", { type: "strong", children: [{ type: "text", value: "lamp" }] })];
for (const [name, mark, key, keyCode, shiftKey = false] of MARK_CHORDS) {
  const chord = (canvas) => press(canvas, key, { keyCode, shiftKey, ...MOD });
  test(`${name} and then a word: the word stays, without the mark`, async () => {
    const canvas = await only([paragraph("p-1", "A lamp ")]);
    select(canvas, 8);
    chord(canvas);
    type(canvas, "word");
    assert.deepEqual(marked(canvas), [["A lamp word"]]);
    canvas.remove();

    const legacy = await only(BOLD);
    select(legacy, 5);
    chord(legacy);
    type(legacy, "xx");
    assert.deepEqual(marked(legacy), mark === "bold" ? [["A "], ["la", "bold"], ["xx"], ["mp", "bold"]] : [["A "], ["laxxmp", "bold"]], "inside bold text the document came with");
    select(legacy, 2);
    chord(legacy);
    type(legacy, "yy");
    assert.equal(marked(legacy)[0][0], "Ayy ", "and beside it");
    legacy.remove();

    const paper = await mount({}, [paragraph("p-1", "A lamp ")]);
    select(paper, 8);
    assert.equal(chord(paper).prevented, true);
    type(paper, "word");
    assert.deepEqual(marked(paper), [["A lamp "], ["word", mark]], "without a vocabulary it marks the word");
  });
}
test("Mod+I and then a word is italic, in bold text the document came with too", async () => {
  const canvas = await only(BOLD);
  select(canvas, 2);
  press(canvas, "i", { keyCode: 73, ...MOD });
  type(canvas, "x");
  assert.deepEqual(marked(canvas).slice(0, 2), [["A"], ["x", "italic"]]);
  select(canvas, 6);
  press(canvas, "i", { keyCode: 73, ...MOD });
  type(canvas, "y");
  assert.deepEqual(marked(canvas).find(([text]) => text === "y").slice(1).sort(), ["bold", "italic"]);
});
test("a word typed where the last bold text was deleted stays", async () => {
  const canvas = await only(BOLD);
  select(canvas, 7);
  const { view, schema } = canvas._editor;
  // As ProseMirror reads a deletion off the page: the deleted text's marks wait for the next letter.
  view.dispatch(view.state.tr.delete(3, 7).ensureMarks([schema.marks.bold.create()]));
  type(canvas, "bulb");
  assert.deepEqual(marked(canvas), [["A bulb"]]);
});

test("typed *italic* is still italic: the vocabulary holds it", async () => {
  const canvas = await only();
  select(canvas, 1);
  type(canvas, "*lamp*");
  assert.deepEqual(live(canvas)[0].content, [{ type: "em", children: [{ type: "text", value: "lamp" }] }]);
});

await run(cases);
