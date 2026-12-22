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
    assert.equal(notice !== "", each.html.includes("<img"), `a notice only when something was left out: "${notice}"`);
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
  for (const [html, text] of [
    ["", "- [ ] Coat\n- [x] Boots"],
    ['<ul data-type="taskList"><li data-type="taskItem" data-checked="true"><p>Coat</p></li><li data-type="taskItem"><p>Boots</p></li></ul>', "Coat\nBoots"],
  ]) {
    const canvas = await only();
    select(canvas, 1);
    paste(canvas, html, text);
    assert.deepEqual(plainLines(canvas), ["Coat", "Boots"]);
    canvas.remove();
  }
  const canvas = await only([paragraph("p-1", "Coat")]);
  select(canvas, 2);
  for (const kind of ["task", "bullet", "number"]) canvas.toggleList(kind);
  canvas._editor.commands.toggleTaskList();
  assert.deepEqual(plainLines(canvas), ["Coat"]);
});
test("typed *italic* is still italic: the vocabulary holds it", async () => {
  const canvas = await only();
  select(canvas, 1);
  type(canvas, "*lamp*");
  assert.deepEqual(live(canvas)[0].content, [{ type: "em", children: [{ type: "text", value: "lamp" }] }]);
});

await run(cases);
