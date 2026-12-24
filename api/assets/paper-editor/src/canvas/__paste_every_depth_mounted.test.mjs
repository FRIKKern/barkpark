// What is pasted follows the field at every depth, keeps its words, and only a real table is read as one.
// Run: node src/canvas/__paste_every_depth_mounted.test.mjs
import assert from "node:assert/strict";
import { Transform } from "@tiptap/pm/transform";
import { plainNodes } from "./plain-paste.js";
import { leaves, mount, paragraph, paste, press, run, select, tick, type } from "./__mounted_canvas.mjs";

const cases = [];
const test = (name, check) => cases.push([name, check]);
const field = (over) => ({ "data-vocabulary": JSON.stringify({ styles: ["normal"], lists: [], marks: ["em"], annotations: [{ name: "link" }], of: [], ...over }) });
const live = (canvas) => canvas.recoverySnapshot().blocks;
const text = (blocks) => leaves(blocks).map((leaf) => leaf.text).join("").replace(/\s+/g, "");
const BULLETS = [{ id: "l-1", type: "list", ordered: false, items: [[{ type: "text", value: "Alpha" }], []] }, paragraph("p-1", "Last")];
const notice = (canvas) => [...canvas.querySelectorAll("[data-bp-paste-notice], [data-bp-text-boundary]")].map((node) => node.textContent).join(" | ");
async function pasted(attributes, html, plain, { blocks, at = 1 } = {}) {
  const canvas = await mount(attributes, blocks);
  select(canvas, ...[at].flat());
  paste(canvas, html, plain);
  await tick(20);
  return canvas;
}
// Every list of the canvas, outermost first: "bullet", "number" or "task".
function kinds(canvas) {
  const found = [];
  canvas._editor.state.doc.descendants((node) => {
    const kind = { bulletList: "bullet", orderedList: "number", taskList: "task" }[node.type.name];
    if (kind) found.push(kind);
  });
  return found;
}

// ── lists in lists ───────────────────────────────────────────────────────────
const MIXED = "<ol><li>Coat<ul><li>Wool<ol><li>Red dye</li></ol></li></ul></li><li>Boots</li></ol>";
for (const kind of ["bullet", "number"]) {
  test(`a field with ${kind} lists alone: a pasted list is one at every level`, async () => {
    const canvas = await pasted(field({ lists: [kind] }), MIXED, "Coat\nWool\nRed dye\nBoots");
    assert.deepEqual(kinds(canvas), [kind, kind, kind]);
    assert.equal(text(live(canvas)), "CoatWoolReddyeBoots");
    assert.equal(canvas.undo(), true);
    assert.equal(text(live(canvas)), "", "one undo takes it back");
  });
}
test("a field with both kinds, and a paper, keep each level as it was", async () => {
  for (const attributes of [field({ lists: ["bullet", "number"] }), {}]) {
    const canvas = await pasted(attributes, MIXED, "");
    assert.deepEqual(kinds(canvas), ["number", "bullet", "number"]);
    canvas.remove();
  }
});

const NESTED = (ordered) => [{ id: "l-1", type: "list", ordered: false, items: [
  { content: [{ type: "text", value: "Coat" }], children: [{ type: "list", ordered, items: [[{ type: "text", value: "Wool" }]] }] },
] }];
test("undo and redo go back to a list the field does not hold, when the document came with it", async () => {
  const task = { id: "l-1", type: "list", ordered: false, task: true, items: [{ content: [{ type: "text", value: "Milk" }], checked: true }] };
  for (const [held, blocks] of [["bullet", [...NESTED(true), paragraph("p-1", "Boots")]], ["number", [task, paragraph("p-1", "Boots")]]]) {
    const canvas = await mount(field({ lists: [held] }), blocks);
    const came = [text(live(canvas)), kinds(canvas)];
    canvas._editor.commands.selectAll();
    canvas._editor.commands.deleteSelection();
    assert.equal(text(live(canvas)), "");
    for (const step of ["first", "second"]) {
      canvas.undo();
      assert.deepEqual([text(live(canvas)), kinds(canvas)], came, `${step} undo`);
      canvas.redo();
      assert.equal(text(live(canvas)), "", `${step} redo`);
    }
    canvas.remove();
  }
});

// ── items with more than a line and lists ────────────────────────────────────
// The stored form has no place for the rest of such an item, so it stands on its own after it, and the list goes on.
const CELLS = "<table><tr><td>North</td><td>South</td></tr></table>";
const PARAS = "<li><p>Coat</p><p>Wool</p></li>";
const LABEL = "A number or label in a list was changed or left out.";
// Every line, with the number its list shows.
function numbered(canvas) {
  const found = [];
  canvas._editor.state.doc.descendants((node, _pos, parent, index) => {
    if (node.type.name === "orderedList") node.forEach((item, _offset, i) => found.push([item.firstChild.textContent, (node.attrs.start ?? 1) + i]));
    else if (node.isTextblock && !(parent.type.name === "listItem" && index === 0)) found.push([node.textContent, null]);
    else if (node.type.name === "bulletList") node.forEach((item) => found.push([item.firstChild.textContent, null]));
  });
  return found;
}
// `numbers`: the numbers the clipboard shows.
for (const [name, html, want, numbers] of [
  ["two paragraphs in an inner item", `<ul><li>Outer<ol>${PARAS}</ol></li><li>Last</li></ul>`, "OuterCoatWoolLast", { Coat: 1 }],
  ["two paragraphs before an inner list", "<ul><li><p>Coat</p><p>Wool</p><ol><li>Red</li></ol></li></ul>", "CoatWoolRed", { Red: 1 }],
  ["two paragraphs in an item", `<ol>${PARAS}<li>Boots</li></ol>`, "CoatWoolBoots", { Coat: 1, Boots: 2 }],
  ["a heading as the item", "<ul><li><h3>Coat</h3><p>Wool</p></li><li>Boots</li></ul>", "CoatWoolBoots", {}],
  ["a line with italic before such a list", `<p><i>Red</i></p><p>Dye</p><ul>${PARAS}</ul>`, "RedDyeCoatWool", {}],
  ["a newsletter around such a list", `<!--[if mso]><table><tr><td><![endif]--><ol><li>Red<ol>${PARAS}</ol></li><li>Boots</li></ol>`, "RedCoatWoolBoots", { Red: 1, Coat: 1, Boots: 2 }],
]) {
  test(`${name}: every word lands, in order`, async () => {
    for (const lists of [["bullet"], ["number"], ["bullet", "number"], []]) for (const [blocks, at, before, after] of [[[paragraph("p-1", "A")], 2, "A", ""], [BULLETS, 8, "Alpha", "Last"], [BULLETS, 12, "Alpha", "Last"]]) {
      if (blocks === BULLETS && !lists.includes("bullet")) continue;
      const canvas = await pasted(field({ lists }), html, "x", { blocks, at });
      assert.equal(text(live(canvas)), before + want + after, `${lists} at ${at}`);
      assert.ok(kinds(canvas).every((kind) => lists.includes(kind)), `${lists}: ${kinds(canvas)}`);
      // The first item may be a part of the line it lands in, where no number is looked for.
      const lost = Object.entries(numbers).some(([item, number]) => numbered(canvas).some(([line, shown]) => line === item && shown !== number));
      assert.equal(lost, Object.keys(numbers).length > 0 && numbered(canvas).some(([line, shown]) => line in numbers && shown === null), "a number is here as it was, or not at all");
      assert.equal(notice(canvas), lost ? LABEL : "", `${lists} at ${at}: no word is missing, and a number that is, is told`);
      canvas.undo();
      assert.equal(text(live(canvas)), before + after, "one undo takes it back");
      canvas.remove();
    }
  });
}
test("a numbered list that is split goes on with its numbers", async () => {
  const canvas = await pasted(field({ lists: ["number"] }), `<ol start="3">${PARAS}<li>Boots</li></ol>`, "x");
  assert.deepEqual(live(canvas).filter((block) => block.type === "list").map((block) => block.start), [3, 4]);
});
test("a list with nothing in it does not keep the rest out", async () => {
  const canvas = await pasted(field({ lists: ["bullet"] }), "<p>Coat</p><ul></ul><ol></ol>", "x");
  assert.equal(text(live(canvas)), "Coat");
});

test("an item that starts with a list, as a browser copies an inner one, keeps its words", async () => {
  for (const outer of ["ol", "ul"]) for (const inner of ["ol", "ul"]) for (const lists of [["bullet"], ["number"], []]) {
    const canvas = await pasted(field({ lists }), `<${outer}><li><${inner}><li>Coat</li><li>Boots</li></${inner}></li></${outer}>`, "x", { blocks: [paragraph("p-1", "A")], at: 2 });
    assert.equal(text(live(canvas)), "ACoatBoots", `${outer} ${inner} in ${lists}`);
    assert.ok(kinds(canvas).every((kind) => lists.includes(kind)), `${outer} ${inner} in ${lists}: ${kinds(canvas)}`);
    canvas.remove();
  }
});
test("an inner list that becomes bulleted has no first number", async () => {
  const canvas = await pasted(field({ lists: ["bullet"] }), '<ol><li>Coat<ol><li>Wool</li></ol></li></ol>', "x");
  assert.equal(JSON.stringify(live(canvas)).includes('"start"'), false);
});

// ── checklists ───────────────────────────────────────────────────────────────
test("a checklist is no ordinary list: it goes in as it did", async () => {
  for (const lists of [["bullet"], ["number"]]) assert.deepEqual(kinds(await pasted(field({ lists }), "", "- [x] Coat\n- [ ] Boots")), ["task"]);
});

// ── a table in name only ─────────────────────────────────────────────────────
for (const [name, html] of [
  ["a comment", "<!-- <table> --><p>new</p>"],
]) {
  test(`the word table in ${name}: the text goes into the line`, async () => {
    const canvas = await pasted(field(), html, "new", { blocks: [paragraph("p-1", "A lamp")], at: 3 });
    assert.deepEqual(live(canvas).map((block) => text([block])), ["Anewlamp"]);
  });
}
test("a real table beside such a comment is still read cell by cell", async () => {
  const canvas = await pasted(field(), "<!-- <table> --><table><tr><td>North</td><td>South</td></tr></table>", "North\tSouth");
  assert.deepEqual(live(canvas).map((block) => text([block])), ["North", "South"]);
});

test("the word table in a comment beside more than ordinary text: it lands as it did", async () => {
  const mail = "<!--[if mso]><table><tr><td><![endif]--><p>Red <b>Blue</b></p><p>Yellow</p>";
  const canvas = await pasted(field({ lists: ["bullet"] }), mail, "x", { blocks: BULLETS, at: 6 });
  assert.equal(text(live(canvas)), "AlphaRedBlueYellowLast");
  assert.equal(notice(canvas), "");
  const inner = await pasted(field({ lists: ["bullet"] }), "<!-- <table> --><ul><li><ul><li><b>Coat</b></li></ul></li></ul><p>Boots</p>", "x");
  assert.equal(text(live(inner)), "CoatBoots", "with every word");
});

// ── a table over a selection ─────────────────────────────────────────────────
test("a table pasted over a selection that starts in a list goes in, wherever the selection ends", async () => {
  const blocks = [...NESTED(false), paragraph("p-1", "Last")];
  const attributes = field({ lists: ["bullet"] });
  const spots = [];
  const first = await mount(attributes, blocks);
  first._editor.state.doc.descendants((node, pos) => { if (node.isText) spots.push(pos, pos + 2, pos + node.nodeSize); });
  first.remove();
  assert.equal(spots.length, 9);
  for (const from of spots.slice(0, 6)) for (const to of spots) {
    if (to <= from) continue;
    const canvas = await pasted(attributes, "<table><tr><td>North</td><td>South</td></tr></table>", "", { blocks, at: [from, to] });
    assert.match(text(live(canvas)), /North.*South/, `${from} to ${to}`);
    canvas.remove();
  }
});

test("what is not ordinary text keeps the way it had: inner lists as they were, and nothing taken apart", async () => {
  for (const extra of ["<blockquote>Hat</blockquote>", "<p><b>Hat</b></p>", '<p title="t">Hat</p>', CELLS]) {
    const canvas = await pasted(field({ lists: ["bullet"] }), MIXED + extra, "x");
    assert.deepEqual(kinds(canvas), ["bullet", "bullet", "number"], extra);
    canvas.remove();
    const item = await pasted(field({ lists: ["bullet"] }), `<ol>${PARAS}</ol>${extra}`, "x");
    assert.deepEqual(live(item).filter((block) => block.type === "list").map((block) => block.items.length), [1], extra);
    assert.equal(live(item).some((block) => text([block]) === "Wool"), false, extra);
    item.remove();
  }
});
test("a heading loses only the formatting the field lacks", async () => {
  const canvas = await pasted(field({ styles: ["normal", "h2"], marks: ["em"] }), "", "## Coat **2**");
  assert.equal(text(live(canvas)), "Coat**2**");
});

// ── where it lands ──────────────────────────────────────────────────────────
// Every word in order, or refused in words.
const words = (value) => [{ type: "text", value }];
const at = (canvas, word, end = true) => {
  let spot = null;
  canvas._editor.state.doc.descendants((node, pos) => { if (node.isText && node.text === word) spot = pos + (end ? word.length : 0); });
  return spot;
};
const INNER = [{ id: "l-1", type: "list", ordered: false, items: [{ content: words("Alpha"), children: [{ type: "list", ordered: false, items: [words("Deep"), words("Deeper")] }] }, words("Next")] }, paragraph("p-1", "Last")];
const REFUSED = /^Multiple paragraphs per list item[^|]*not applied\.$/;
async function pastedAt(attributes, blocks, word, html, plain = "x") {
  const canvas = await mount(attributes, blocks);
  select(canvas, at(canvas, word));
  paste(canvas, html, plain);
  await tick(20);
  return canvas;
}
test("on an inner item, two lines land after the whole list, and so does a list with a line after it", async () => {
  const two = await pastedAt(field({ lists: ["bullet"] }), INNER, "Deep", "<p>Coat</p><p>Boots</p>");
  assert.equal(text(live(two)), "AlphaDeepDeeperNextCoatBootsLast");
  assert.deepEqual(live(two).map((block) => block.type), ["list", "paragraph", "paragraph", "paragraph"]);
  const list = await pastedAt(field({ lists: ["bullet"] }), INNER, "Deeper", "<ul><li>Coat</li><li>Boots</li></ul><p>Pack</p>");
  assert.equal(text(live(list)), "AlphaDeepDeeperNextCoatBootsPackLast");
  assert.deepEqual(live(list).map((block) => block.type), ["list", "list", "paragraph", "paragraph"], "the first bullet is still one");
});
test("a list at each end of the paste joins the list it is pasted into", async () => {
  const canvas = await pasted(field({ lists: ["bullet"] }), "<ul><li>Red</li></ul><p>Dye</p><ul><li>Coat</li></ul>", "x", { blocks: [{ id: "l-1", type: "list", ordered: false, items: [words("Alpha"), words("Beta")] }], at: 8 });
  assert.deepEqual(lines(canvas), ["- AlphaRed", "Dye", "- Coat", "- Beta"]);
  assert.equal(live(canvas).length, 3, "one list after the line");
});
const COLUMNS = (type) => [type === "columns" ? { id: "c-1", type, columns: [[{ id: "l-1", type: "list", ordered: false, items: [words("Alpha"), words("Beta")] }], [paragraph("p-2", "Right")]] }
  : { id: "c-1", type, title: "Part", blocks: [{ id: "l-1", type: "list", ordered: false, items: [words("Alpha"), words("Beta")] }, paragraph("p-2", "Right")] }, paragraph("p-1", "Last")];
for (const type of ["columns", "section"]) test(`on a list item in ${type}, every word lands in there or the paste is refused`, async () => {
  for (const html of ["<p>Coat</p><p>Boots</p>", "<p>Run this</p><pre>npm install\nnpm start</pre>", "<p>Run</p><pre>npm install</pre><p>Done</p>"]) {
    const canvas = await pastedAt({}, COLUMNS(type), "Beta", html);
    const all = text(live(canvas));
    const pastedWords = html.replace(/<[^>]*>|\s/g, "");
    if (all.includes("Beta" + pastedWords)) assert.equal(notice(canvas), "", html);
    else {
      assert.match(notice(canvas), REFUSED, html);
      assert.deepEqual(["Coat", "Boots", "Run", "npm", "Done"].filter((word) => all.includes(word)), [], html);
      assert.notEqual(html, "<p>Coat</p><p>Boots</p>", "two lines fit");
    }
    canvas.remove();
  }
});
test("on a list item in a column, what the column cannot hold is refused, and the columns stay whole", async () => {
  const from = await mount({}, [paragraph("p-8", "Coat"), { id: "s-9", type: "section", title: "Part", blocks: [paragraph("p-9", "In")] }]);
  from._editor.commands.selectAll();
  for (const html of [copy(from), `<p>Coat</p>${PRICES}`, `<ul><li>Coat</li></ul>${PRICES}`]) {
    const canvas = await pastedAt({}, COLUMNS("columns"), "Beta", html);
    assert.equal(text(live(canvas)), "AlphaBetaRightLast", html.slice(0, 60));
    assert.equal(live(canvas).length, 2);
    assert.match(notice(canvas), REFUSED);
    canvas.remove();
  }
});
test("a paste that would lose a block on its way after the list is refused", async () => {
  const canvas = await mount(field({ lists: ["bullet"] }), BULLETS);
  select(canvas, 8);
  const { replace } = Transform.prototype;
  Transform.prototype.replace = function (from, to, slice) { // a place that takes all but the last block
    return replace.call(this, from, to, slice?.content.childCount > 1 ? new slice.constructor(slice.content.cut(0, slice.content.size - slice.content.lastChild.nodeSize), 0, 0) : slice);
  };
  try { paste(canvas, "<p>Red</p><p>Coat</p><p>Boots</p>", "x"); } finally { Transform.prototype.replace = replace; }
  assert.deepEqual(lines(canvas), ["- Alpha", "- ", "Last"]);
  assert.match(notice(canvas), REFUSED);
});
test("Markdown and the editor's own copy land after the list too", async () => {
  const md = await pasted(field({ styles: ["normal", "h2"], lists: ["bullet"] }), "", "## Coat\n\nBoots", { blocks: BULLETS, at: 8 });
  assert.deepEqual(lines(md), ["- Alpha", "- ", "Coat", "Boots", "Last"]);
  const from = await mount(field({ lists: ["bullet"] }), [paragraph("p-8", "Coat"), paragraph("p-9", "Boots")]);
  from._editor.commands.selectAll();
  const own = await pasted(field({ lists: ["bullet"] }), copy(from), "x", { blocks: BULLETS, at: 8 });
  assert.deepEqual(lines(own), ["- Alpha", "- ", "Coat", "Boots", "Last"]);
});
test("a selection inside one list goes; one that reaches out of it is refused", async () => {
  const inside = await pasted(field({ lists: ["bullet"] }), "<p>Coat</p><p>Boots</p>", "x", { blocks: BULLETS, at: [5, 7] });
  assert.deepEqual(lines(inside), ["- Ala", "- ", "Coat", "Boots", "Last"]);
  const items = await pasted(field({ lists: ["bullet"] }), NEWSLETTER, "x", { blocks: INNER, at: [5, 14] });
  assert.match(text(live(items)), /^Al.*NextCoatBootsLast$/);
  for (const html of ["<p>Coat</p><p>Boots</p>", "<p>Coat</p><blockquote>Boots</blockquote>"]) {
    const across = await pasted(field({ lists: ["bullet"] }), html, "x", { blocks: BULLETS, at: [5, 18] });
    assert.deepEqual(lines(across), ["- Alpha", "- ", "Last"]);
    assert.match(notice(across), REFUSED);
  }
});
test("an id in HTML from elsewhere does not take the id of a block that is there", async () => {
  const canvas = await pasted(field(TABLES), `<ol data-bp-type="list" data-bp-id="l-1"><li><p>Coat</p></li></ol>${PRICES}`, "x", { blocks: [paragraph("p-1", "Top"), ...BULLETS.slice(0, 1)], at: 4 });
  assert.deepEqual(live(canvas).filter((block) => text([block]) === "Alpha").map((block) => block.id), ["l-1"], "the list that was there keeps it");
});
test("the rest of an item lands after it, whatever stands before the list", async () => {
  const canvas = await pasted(field({ lists: ["bullet"] }), "<p>Pack</p><p>For Friday</p><ol><li><p>Coat</p><p>Wool, size 38</p></li><li><p>Boots</p></li></ol>", "x", { blocks: BULLETS, at: 8 });
  assert.deepEqual(lines(canvas), ["- Alpha", "- ", "Pack", "ForFriday", "- Coat", "Wool,size38", "- Boots", "Last"]);
});
for (const attributes of [field(), field({ marks: ["strong"] }), {}]) test(`a link in Markdown that the reader would not follow stays as it was written (${JSON.stringify(attributes).length})`, async () => {
  const canvas = await pasted(attributes, "", "**[x](javascript:alert)** [y](https://example.com) [z](data:text/html,a)");
  const all = JSON.stringify(live(canvas));
  assert.equal(all.includes('"href":"javascript'), false);
  assert.equal(all.includes('"href":"data'), false);
  assert.ok(all.includes('"href":"https://example.com"'));
  assert.ok(all.includes("[x](javascript:alert)") && all.includes("[z](data:text/html,a)"), all);
});

// ── what it says ─────────────────────────────────────────────────────────────
test("a paste nothing can place is refused in the words that say why, and never said to be pasted", async () => {
  for (const [attributes, html] of [
    [field({ styles: [], lists: ["bullet"] }), "<p>Coat</p><p>Boots</p>"],
    [field({ styles: ["h2"], lists: ["bullet"] }), "<p>Coat</p><p>Boots</p>"],
    [field({ styles: ["h2"], lists: ["bullet"] }), `<p>Coat</p><img src="/x.png"><p>Boots</p>`],
    [field({ styles: ["h2"], lists: ["bullet"] }), "<p>\u{1F44D}</p><p>\u{1F389}</p>"],
    [field({ styles: ["h2"], lists: ["bullet"] }), "<ul><li><p>Coat</p><p>Wool</p></li></ul>"],
    [field({ styles: ["h2"], lists: ["bullet"] }), "<h2>Coat</h2><p>Boots</p>"],
    [field({ styles: ["h2"], lists: ["bullet"] }), "<ul><li><p>Coat</p><p>Wool</p></li></ul><ol><li>Boots</li></ol>"],
  ]) for (const at of [5, 8]) {
    const canvas = await pasted(attributes, html, "x", { blocks: BULLETS.slice(0, 1), at });
    assert.equal(text(live(canvas)), "Alpha", html);
    assert.match(notice(canvas), REFUSED, `${html} at ${at}`);
    canvas.remove();
  }
});
test("a paste the field has no place for leaves the selection as it was, also with the editor's own stamp", async () => {
  const item = "<ul><li><p>Coat</p><p>Wool</p></li></ul>";
  const stamp = JSON.stringify([{ type: "bulletList", content: [{ type: "listItem", content: ["Coat", "Wool"].map((word) => ({ type: "paragraph", content: [{ type: "text", text: word }] })) }] }]);
  for (const [html, lands] of [[item], [`<ul data-pm-slice="0 0 []" data-bp-fragment='${stamp}'><li>Coat</li></ul>`], ["<ul><li><p>Coat</p><h2>Wool</h2></li></ul>", true]]) {
    const canvas = await pasted(field({ styles: ["h2"], lists: ["bullet"] }), html, "x", { blocks: [{ id: "h-1", type: "heading", level: 2, text: "Alpha" }], at: [2, 4] });
    if (lands) assert.match(text(live(canvas)), /Coat/, html);
    else {
      assert.equal(text(live(canvas)), "Alpha", html);
      assert.match(notice(canvas), REFUSED, html);
    }
    canvas.remove();
  }
});
// Each of these holds something that is not ordinary text, and is refused on a list item as it always was.
const quoted = { id: "q-1", type: "pullquote", cite: "Ibsen", content: words("Body") };
for (const [name, html, plain, blocks] of [
  ["a quote", "<p>Coat</p><blockquote>Boots</blockquote>"], ["a quote with a name under it", "<p>Hei</p><blockquote><p>ord</p><cite>Ibsen</cite></blockquote>"],
  ["an answer in a mail", "<div>Hei</div><blockquote class='gmail_quote'><div>ord</div><ol><li>punkt</li></ol></blockquote>"],
  ["a quote in a list item", "<p>Coat</p><ul><li>Wool<blockquote>ord<cite>Ibsen</cite></blockquote></li></ul>"],
  ["a table", "<p>Coat</p><p>Wool</p><table><tr><td>Size</td></tr></table>"], ["a table in Markdown", "", "Coat\n\nWool\n\n| A | B |\n|---|---|\n| 1 | 2 | 3 |"],
  ["a picture", `<p>Coat</p><img src="https://example.com/a.png" alt="A"><p>Boots</p>`], ["code", "<p>Coat</p><pre>npm start</pre>"],
  ["a field to fill in", `<p>Coat</p><p>Size <input value="42"></p>`], ["a title nobody sees", `<p title="Hat">Coat</p><p>Boots</p>`], ["an element nobody knows", "<p>Coat</p><x-note>Hat</x-note><p>Boots</p>"],
  ["marks the field lacks", "<p><b>Coat</b></p><p>Boots</p>"], ["a list that begins at 2024", "", "Coat\n\nWool\n\n2024. Et godt ar"], ["a checklist", "", "Coat\n\nWool\n\n- [x] Boots"],
  ["a list that begins at 5", '<p>Coat</p><p>Wool</p><ol start="5"><li>Boots</li></ol>'], ["words in the mark Word ends a line with", "<p>Coat<o:p>Hat</o:p></p><p>Boots</p>"],
  ["our own stamp, on something else", `<div data-bp-fragment='[{"type":"nope"}]'><p>Coat</p><p>Boots</p></div>`],
  ["our own copy of a callout", null, "", [paragraph("p-8", "Coat"), { id: "c-1", type: "callout", tone: "info", title: "Title", content: words("Body") }]],
  ["our own copy of a quote", null, "", [paragraph("p-8", "Coat"), quoted]],
  ["our own copy of a section", null, "", [paragraph("p-8", "Coat"), { id: "s-1", type: "section", title: "Title", blocks: [{ id: "l-9", type: "list", ordered: false, task: true, items: [{ content: words("Body"), checked: true }] }] }]],
  ["our own copy of a line with a link of ours", null, "", [{ id: "p-7", type: "paragraph", content: [{ type: "wikilink", target: "n-1", alias: "Coat", children: words("Coat") }] }, paragraph("p-8", "Boots")]],
  ["our own copy of an item that holds something more", null, "", [paragraph("p-8", "Coat"), { id: "l-9", type: "list", ordered: false, items: [{ content: words("Boots"), note: "Hat" }] }]],
  ["our own copy of a line with a role", null, "", [{ id: "p-7", type: "ingress", content: words("Coat") }, paragraph("p-8", "Boots")]],
]) test(`on a list item, ${name} is refused as before`, async () => {
  let source = html;
  if (blocks) {
    const from = await mount({}, blocks);
    from._editor.commands.selectAll();
    source = copy(from);
    from.remove();
  }
  // A field without tables reads one as lines, and always put those after the list.
  const held = field({ lists: ["bullet"], ...(name.startsWith("a table") && { of: ["table"] }) });
  for (const attributes of [...(name === "a table in Markdown" ? [] : [held]), ...(name.startsWith("marks") || name.endsWith("at 5") ? [] : [{}])]) {
    const canvas = await pasted(attributes, source, plain || "x", { blocks: BULLETS, at: 5 });
    assert.deepEqual(lines(canvas), ["- Alpha", "- ", "Last"]);
    assert.match(notice(canvas), REFUSED);
    canvas.remove();
  }
});
const guid = (inner) => `<meta charset='utf-8'><b style="font-weight:normal;" id="docs-internal-guid-1">${inner}</b>`;
for (const [name, html, plain, blocks] of [
  ["Word", "<html><head><style>p { margin: 0 }</style></head><body lang=NO-BOK><p class=MsoNormal><span lang=NO-BOK style='font-size:12.0pt'>Coat<o:p></o:p></span></p><p class=MsoNormal>Boots<o:p>&nbsp;</o:p></p></body></html>"],
  ["Google Docs", guid('<p dir="ltr" style="line-height:1.38"><span style="font-size:11pt">Coat</span></p><ul><li dir="ltr" aria-level="1"><p dir="ltr" role="presentation"><span>Boots</span></p></li></ul>')],
  ["a web page", `<h2 class="t">Coat</h2><p>Boots <a href="https://example.com" rel="noopener" target="_blank">here</a></p>`], ["a mail", `<div dir="ltr"><div>Coat</div><div>Boots</div></div>`],
  ["plain text", "", "Coat\n\nBoots"], ["Markdown", "", "## Coat\n\n- Boots with *wool*"], ["the editor itself", null, "", [{ id: "h-9", type: "heading", level: 2, text: "Coat", content: words("Coat") }, { id: "l-9", type: "list", ordered: false, items: [words("Boots")] }]],
]) test(`on a list item, ordinary text from ${name} lands after the list`, async () => {
  let source = html;
  if (blocks) {
    const from = await mount({}, blocks);
    from._editor.commands.selectAll();
    source = copy(from);
    from.remove();
  }
  for (const attributes of [field({ styles: ["normal", "h2"], lists: ["bullet"] }), {}]) {
    const canvas = await pasted(attributes, source, plain || "x", { blocks: BULLETS, at: 5 });
    assert.match(text(live(canvas)), /^Al(pha)?.*Coat.*Boots.*Last$/);
    assert.equal(notice(canvas), name === "Markdown" ? "Read as Markdown: some signs became formatting. To paste it as plain text: undo the paste, then Ctrl+Shift+V." : "");
    canvas.remove();
  }
});
test("on a list item in a column, a line the column does not hold leaves the columns whole", async () => {
  const canvas = await pastedAt({}, COLUMNS("columns"), "Beta", '<h2>Coat</h2><p>Boots</p>');
  assert.equal(live(canvas)[0].columns.length, 2);
  assert.equal(live(canvas)[0].type, "columns");
  assert.ok(text(live(canvas)).startsWith("AlphaBeta") && text(live(canvas)).endsWith("RightLast"));
});
// Markdown is read without its numbers. On a list item, a paste that would get others than it has is refused, as before.
const STEPS = { "steps with text between": "1. Boil\n\nWait.\n\n2. Pour\n\nWait.\n\n3. Serve", "a list with air in it": "1. one\n\n2. two\n\n3. three\n\nafter", "an answer in a chat": "Do this:\n\n1. **Open** it\n   It is here.\n\n2. **Save**\n   Done.",
  "text right between": "1. one\nbetween\n2. two", "a list that goes on under the next heading": "## Step\n1. one\n2. two\n\n## More\n3. three", "a list from 0": "0. none\n1. one\n\nafter", "a number that is left out": "1. one\n3. three\n\nafter", "a list that begins again": "1. one\n2. two\n1. three\n\nafter",
  "a number inside an item": "1. one\n   2. two\n3. three" };
test("numbered steps in Markdown land on a list item only with the numbers they have", async () => {
  const all = field({ styles: ["normal", "h2"], lists: ["bullet", "number"], marks: ["strong", "em"] });
  for (const attributes of [all, {}]) {
    for (const [name, markdown] of Object.entries(STEPS)) for (const spot of [5, 8]) {
      const canvas = await pasted(attributes, "", markdown, { blocks: BULLETS, at: spot });
      assert.equal(text(live(canvas)), "AlphaLast", name);
      assert.match(notice(canvas), REFUSED, name);
      canvas.remove();
    }
    for (const markdown of ["1. one\n2. two\n\nafter", "1) one\n2) two\n\nafter", "1. one\n1. two\n\nafter", "1. one\n2. two\n\n1. three\n\nafter"]) {
      const canvas = await pasted(attributes, "", markdown, { blocks: BULLETS, at: 5 });
      assert.equal(text(live(canvas)), `Alpha${markdown.replace(/\d[.)]|\s/g, "")}Last`, markdown);
      assert.deepEqual(live(canvas).filter((block) => block.ordered).map((block) => block.start ?? 1).filter((start) => start !== 1), [], markdown);
      canvas.remove();
    }
  }
});
const wordStep = (marker, text, level = 1) => `<p class=MsoListParagraph style='mso-list:l0 level${level} lfo1'><![if !supportLists]><span style='mso-list:Ignore'>${marker}<span style='font:7.0pt "Times New Roman"'>&nbsp;&nbsp; </span></span><![endif]>${text}<o:p></o:p></p>`;
const wordLine = (text) => `<p class=MsoNormal>${text}<o:p></o:p></p>`;
const numbers = (canvas) => {
  const found = [];
  canvas._editor.state.doc.descendants((node) => { if (node.type.name === "orderedList") node.forEach((item, _at, index) => found.push(`${(node.attrs.start ?? 1) + index}. ${item.firstChild.textContent}`)); });
  return found;
};
test("numbered steps from Word keep their numbers, with text between them too", async () => {
  const both = field({ styles: ["normal", "h2"], lists: ["bullet", "number"] });
  for (const attributes of [both, {}]) for (const [html, want] of [
    [wordLine("So:") + wordStep("1.", "Boil") + wordLine("Wait") + wordStep("2.", "Pour"), ["1. Boil", "2. Pour"]],
    [wordLine("So:") + wordStep("4.", "Boil") + wordStep("5.", "Pour") + wordLine("Done"), ["4. Boil", "5. Pour"]],
    [wordLine("So:") + wordStep("0.", "Boil") + wordStep("1.", "Pour") + wordLine("Done"), ["0. Boil", "1. Pour"]],
  ]) for (const [blocks, at] of [[BULLETS, 5], [BULLETS, 8], [[paragraph("p-1", "Alpha")], 6]]) {
    const canvas = await pasted(attributes, html, "x", { blocks, at });
    assert.deepEqual(numbers(canvas), want, html.replace(/<[^>]*>/g, "|"));
    assert.deepEqual(live(canvas).filter((block) => block.ordered).map((block) => block.start ?? 1), want.filter((line, k) => k === 0 || (want.length === 2 && html.includes("Wait"))).map((line) => parseInt(line, 10)), "and so they are stored");
    canvas.remove();
  }
  // A paste that starts with a step goes on with the list it is pasted in, and the step after the text has its number.
  const first = await pasted(both, wordStep("1.", "Boil") + wordLine("Wait") + wordStep("2.", "Pour"), "x", { blocks: BULLETS, at: 8 });
  assert.equal(text(live(first)), "AlphaBoilWaitPourLast");
  assert.equal(numbers(first)[0], "2. Pour");
});
test("steps from Word that would get other numbers, or bullets for them, are refused on a list item, as before", async () => {
  const both = field({ lists: ["bullet", "number"] });
  for (const [attributes, html] of [[both, wordLine("So:") + wordStep("a)", "Boil") + wordStep("b)", "Pour") + wordLine("Done")], [{}, wordLine("So:") + wordStep("1.", "Boil") + wordStep("3.", "Pour") + wordLine("Done")], [both, wordLine("So:") + wordStep("i.", "Boil") + wordLine("Done")],
    [field({ lists: ["bullet"] }), wordLine("So:") + wordStep("1.", "Boil") + wordLine("Wait") + wordStep("2.", "Pour")]]) {
    const canvas = await pasted(attributes, html, "x", { blocks: BULLETS, at: 5 });
    assert.equal(text(live(canvas)), "AlphaLast", html.replace(/<[^>]*>/g, "|"));
    assert.match(notice(canvas), REFUSED);
    canvas.remove();
  }
});
test("a marker from Word that a list here does not show is refused on a list item, as before, and a bullet lands", async () => {
  const both = field({ lists: ["bullet", "number"] });
  const around = (...steps) => wordLine("So:") + steps.join("") + wordLine("Done");
  const OTHER = ["1.1", "1.1.", "(1)", "(a)", "1", "1-", "1.)", "aa)", "Step 1:", "\u00a7 1", "a", "A.1", "01.", ""].map((marker) => around(wordStep(marker, "Boil"), wordStep(marker, "Pour")));
  OTHER.push(around(wordStep("1.", "Boil"), wordStep("1.1.", "Salt", 2)), around(wordStep("\u00b7", "Boil"), wordStep("2.", "Pour")), around(wordStep("1.", "Boil"), wordStep("\u00b7", "Pour")),
    around(wordStep("1.", "Boil"), wordLine("Wait"), wordStep("\u00b7", "Salt", 2), wordStep("2.", "Pour")));
  for (const attributes of [both, {}]) for (const at of [5, 8]) for (const html of OTHER) {
    const canvas = await pasted(attributes, html, "x", { blocks: BULLETS, at });
    assert.equal(text(live(canvas)), "AlphaLast", html.replace(/<[^>]*>/g, "|"));
    assert.match(notice(canvas), REFUSED);
    canvas.remove();
  }
  for (const marker of ["\u00b7", "o", "\u00a7", "\u2022", "-", "\u2013", "\uf0b7"]) {
    const canvas = await pasted(both, around(wordStep(marker, "Boil"), wordStep(marker, "Pour")), "x", { blocks: BULLETS, at: 5 });
    assert.deepEqual(lines(canvas), ["- Alpha", "- ", "So:", "- Boil", "- Pour", "Done", "Last"], marker);
    canvas.remove();
  }
});
test("an attribute that is simply true is more than ordinary text", () => {
  const one = (attrs) => plainNodes({ descendants: (look) => look({ type: { name: "listItem" }, attrs, marks: [] }) }, null);
  assert.deepEqual([one({ locked: null }), one({ locked: true })], [true, false]);
});
test("a link of ours is no ordinary mark, wherever it came from", async () => {
  const { schema } = (await mount())._editor;
  const line = (marks) => schema.nodeFromJSON({ type: "doc", content: [{ type: "paragraph", content: [{ type: "text", text: "Coat", marks }] }] }).content;
  assert.equal(plainNodes(line([{ type: "bold" }]), null), true);
  assert.equal(plainNodes(line([{ type: "wikilink", attrs: { target: "n-1" } }]), null), false);
});
test("a paste that a rule of this page refuses is refused in words", async () => {
  const cell = [{ id: "t-1", type: "table", head: [words("Name")], rows: [[words("Ann")]] }];
  for (const [attributes, blocks, word, html, want] of [
    [{ ...field({ lists: ["bullet"] }), "data-locked-tail": "true" }, BULLETS, "Alpha", "<p>Coat</p><p>Boots</p>", REFUSED],
    [{ "data-locked-tail": "true" }, BULLETS, "Alpha", "<ul><li><p>Coat</p><p>Boots</p></li></ul>", null],
    [{ ...field({ lists: ["bullet"] }), "data-locked-tail": "true" }, BULLETS, "Alpha", "<ul><li><p>Coat</p><p>Boots</p></li></ul>", REFUSED],
    [field({ styles: ["h2"], of: ["table"] }), cell, "Ann", "<p><b>Rod</b> <u>Bla</u></p><h3>Gronn</h3><div>Gul<div>Hvit</div></div>", /^Nothing was pasted\. This clipboard content cannot be represented here/],
    [field({ styles: ["h2"], lists: ["bullet"] }), BULLETS.slice(0, 1), "Alpha", "<ul><li>Coat</li></ul><p>Boots</p>", /^Nothing was pasted\. This clipboard content cannot be represented here/],
  ]) {
    const canvas = await pastedAt(attributes, structuredClone(blocks), word, html);
    if (want) assert.match(notice(canvas), want, html);
    else assert.notEqual(notice(canvas), "", html);
    assert.equal(/Coat|Boots|Rod/.test(text(live(canvas))), false, html);
    canvas.remove();
  }
});
test("what a paste left out is said to be left out of a paste only when the paste landed", async () => {
  const PICTURE = `<img src="https://example.com/a.png">`;
  for (const [html, at, want] of [
    [`<p>Coat</p>${PICTURE}<p>Boots</p>`, 5, REFUSED],
    [`<p>Coat</p>${PICTURE}`, 17, /^Pasted the text\. Left out: an image\./],
    [`<p>${PICTURE}</p>`, [18, 20], /^Left out: an image\. Add it separately/],
    [`<p>${PICTURE}</p>`, 5, /^Left out: an image\. Add it separately/],
  ]) {
    const canvas = await pasted(field({ lists: ["bullet"] }), html, "x", { blocks: BULLETS, at });
    assert.match(notice(canvas), want, `${html} at ${at}`);
    canvas.remove();
  }
});
test("a paste refused beside a selected block is refused once, in the words that say why", async () => {
  const canvas = await mount({}, [{ id: "d-1", type: "divider" }]);
  canvas._editor.commands.setNodeSelection(0);
  paste(canvas, "<ul><li><p>Coat</p><p>Wool</p></li></ul>", "x");
  assert.match(notice(canvas), REFUSED);
});

// ── a mark the field lacks around one it holds ───────────────────────────────
const inline = (canvas) => live(canvas).flatMap((block) => block.content);
const link = (value) => ({ type: "link", href: "https://example.com", children: [{ type: "text", value }] });
for (const [plain, want] of [
  ["**[lamp](https://example.com)**", [{ type: "text", value: "**" }, link("lamp"), { type: "text", value: "**" }]],
  ["a **big [lamp](https://example.com) here** b", [{ type: "text", value: "a **big " }, link("lamp"), { type: "text", value: " here** b" }]],
  ["~~**[lamp](https://example.com)**~~", [{ type: "text", value: "~~**" }, link("lamp"), { type: "text", value: "**~~" }]],
  ["**bold** and [lamp](https://example.com)", [{ type: "text", value: "**bold** and " }, link("lamp")]],
]) {
  test(`Markdown "${plain}" keeps its characters and its link`, async () => {
    assert.deepEqual(inline(await pasted(field(), "", plain)), want);
  });
}
test("where links are not held, italic inside one is still italic", async () => {
  const canvas = await pasted(field({ annotations: [] }), "", "[a *lamp*](https://example.com)");
  assert.deepEqual(inline(canvas), [{ type: "text", value: "[a " }, { type: "em", children: [{ type: "text", value: "lamp" }] }, { type: "text", value: "](https://example.com)" }]);
});

// ── what a list item cannot hold ─────────────────────────────────────────────
// It holds one line and then lists. What else is pasted on one lands after the list.
const lines = (canvas) => live(canvas).flatMap((block) => (block.type === "list" ? block.items.map((item) => `- ${text([{ content: item.content ?? item }])}`) : [`${block.type === "table" ? "| " : ""}${text([block])}`]));
const NEWSLETTER = '<!--[if mso]><table role="presentation"><tr><td><![endif]--><p>Coat</p><p>Boots</p><!--[if mso]></td></tr></table><![endif]-->';
const PRICES = "<table><tr><td>Size</td></tr></table>";
const TABLES = { lists: ["bullet"], of: ["table"] };
for (const [name, over, html, plain, atEnd, inEmpty] of [
  ["a list with bold and a table", TABLES, `<ul><li>Coat, <b>wool</b></li><li>Boots</li></ul>${PRICES}`, "x", ["- AlphaCoat,wool", "- Boots", "| Size", "- ", "Last"], ["- Alpha", "- Coat,wool", "- Boots", "| Size", "Last"]],
  ["a numbered list and a table", TABLES, `<ol><li>Coat</li><li>Boots</li></ol>${PRICES}`, "x", ["- AlphaCoat", "- Boots", "| Size", "- ", "Last"], ["- Alpha", "- Coat", "- Boots", "| Size", "Last"]],
  ["a newsletter", { lists: ["bullet"] }, NEWSLETTER, "x", ["- Alpha", "- ", "Coat", "Boots", "Last"], ["- Alpha", "- ", "Coat", "Boots", "Last"]],
  ["two lines", { lists: ["bullet"] }, "<p>Coat</p><p>Boots</p>", "x", ["- Alpha", "- ", "Coat", "Boots", "Last"], ["- Alpha", "- ", "Coat", "Boots", "Last"]],
  ["two lines of plain text", { lists: ["bullet"] }, "", "Coat\n\nBoots", ["- Alpha", "- ", "Coat", "Boots", "Last"], ["- Alpha", "- ", "Coat", "Boots", "Last"]],
]) {
  test(`${name}, pasted at the end of a list item and in an empty one: every word lands`, async () => {
    for (const [at, want] of [[8, atEnd], [12, inEmpty]]) {
      const canvas = await pasted(field(over), html, plain, { blocks: BULLETS, at });
      assert.deepEqual(lines(canvas), want, `at ${at}`);
      assert.equal(canvas.querySelector("[data-bp-text-boundary]"), null, "nothing is refused");
      assert.equal(canvas._editor.state.selection.$from.parent.textContent, over === TABLES ? "Size" : "Boots", "the caret is at the end of it");
      canvas.undo();
      assert.deepEqual(lines(canvas), ["- Alpha", "- ", "Last"], "one undo takes it back");
      canvas.remove();
    }
  });
}
test("in the middle of a list item the words around the caret stay in order", async () => {
  for (const html of ["<ul><li>Coat</li></ul><p>Boots</p>", "<p>Coat</p><p>Boots</p>", NEWSLETTER]) {
    const canvas = await pasted(field({ lists: ["bullet"] }), html, "x", { blocks: BULLETS, at: 5 });
    const all = text(live(canvas));
    for (const word of ["Coat", "Boots"]) assert.ok(all.includes(word), `${word} in ${all}`);
    assert.ok(all.indexOf("Al") < all.indexOf("pha") && all.endsWith("Last"), all);
    canvas.remove();
  }
});

test("a block that lands after the list is one the field holds", async () => {
  for (const [at, html] of [[12, "<ul><li>Coat<p>Boots</p></li></ul>"], [8, "<ul><li>Coat<h2>Boots</h2></li></ul>"]]) {
    const canvas = await pasted(field({ lists: ["bullet"] }), html, "x", { blocks: BULLETS, at });
    assert.deepEqual(lines(canvas), html.includes("<h2>") ? ["- AlphaCoat", "Boots", "- ", "Last"] : lines(canvas), html);
    assert.equal(text(live(canvas)), "AlphaCoatBootsLast", html);
    assert.deepEqual([...new Set(live(canvas).map((block) => block.type))], ["list", "paragraph"]);
    canvas.remove();
  }
});
test("lines with a break between them, pasted in a quote, land after it", async () => {
  for (const html of ["<!-- <table> -->Coat<br>Boots", "Coat<br>Boots"]) {
    const canvas = await pasted(field({ styles: ["normal", "blockquote"] }), html, "x", { blocks: [{ id: "q-1", type: "pullquote", content: [{ type: "text", value: "Said" }] }, paragraph("p-1", "Last")], at: 3 });
    assert.deepEqual(live(canvas).map((block) => text([block])), ["Said", "CoatBoots", "Last"], html);
    canvas.undo();
    assert.deepEqual(live(canvas).map((block) => text([block])), ["Said", "Last"]);
    canvas.remove();
  }
});

// ── the editor's own copy ────────────────────────────────────────────────────
// What a copy (or cut) of the selection puts on the clipboard.
function copy(canvas, cut = false) {
  const { view } = canvas._editor;
  const html = view.serializeForClipboard(view.state.selection.content()).dom.innerHTML;
  if (cut) canvas._editor.commands.deleteSelection();
  return html;
}
test("a copy that starts in a numbered list inside a checklist and runs past it lands on a bullet", async () => {
  const from = await mount(field({ lists: ["bullet"] }), [{ id: "l-1", type: "list", ordered: false, task: true, items: [
    { content: [{ type: "text", value: "Milk" }], checked: true, children: [{ type: "list", ordered: true, items: [[{ type: "text", value: "Oat" }]] }] }, { content: [{ type: "text", value: "Egg" }], checked: false },
  ] }, paragraph("p-9", "Tail")]);
  const spots = {};
  from._editor.state.doc.descendants((node, pos) => { if (node.isText) spots[node.text] = pos; });
  select(from, spots.Oat, spots.Tail + 4);
  const html = copy(from);
  from.remove();
  for (const attributes of [field({ lists: ["bullet"] }), {}]) for (const at of [8, 12, 5]) {
    const canvas = await pasted(attributes, html, "x", { blocks: BULLETS, at });
    const all = text(live(canvas));
    for (const word of ["Oat", "Egg", "Tail"]) assert.ok(all.includes(word), `${word} at ${at}: ${all}`);
    canvas.remove();
  }
});
test("a copy from inside one list item, that reaches into its inner list, keeps its words", async () => {
  const from = await mount(field({ lists: ["bullet", "number"] }), NESTED(true));
  const spots = {};
  from._editor.state.doc.descendants((node, pos) => { if (node.isText) spots[node.text] = pos; });
  select(from, spots.Coat, spots.Wool + 4);
  const html = copy(from);
  from.remove();
  for (const lists of [["bullet"], ["number"], []]) {
    const canvas = await pasted(field({ lists }), html, "x", { blocks: [paragraph("p-1", "A")], at: 2 });
    assert.equal(text(live(canvas)), "ACoatWool", `${lists}`);
    assert.equal(notice(canvas), lists[0] === "number" ? "" : LABEL, `${lists}`);
    canvas.remove();
  }
});
const KEPT = (kind) => [paragraph("p-0", "Top"), ...NESTED(kind === "bullet"), paragraph("p-1", "Boots")];
test("a list cut and pasted back in the same document keeps its id, and so do the blocks beside it", async () => {
  const canvas = await mount(field({ lists: ["bullet"] }), KEPT("bullet"));
  canvas._editor.commands.selectAll();
  const html = copy(canvas, true);
  paste(canvas, html, "x");
  await tick(20);
  // The first line flows into the empty one that was left.
  assert.deepEqual(live(canvas).filter((block) => text([block])).map((block) => block.id).slice(1), ["l-1", "p-1"]);
  assert.deepEqual(kinds(canvas), ["bullet", "bullet"]);
  select(canvas, canvas._editor.state.doc.content.size - 1);
  paste(canvas, html, "x");
  await tick(20);
  const ids = live(canvas).map((block) => block.id);
  assert.equal(new Set(ids).size, ids.length, "a second paste is new blocks");
  canvas.remove();
});
test("a list dragged to another place in its own field stays as it is", async () => {
  const canvas = await mount(field({ lists: ["bullet"] }), KEPT("bullet"));
  const { view } = canvas._editor;
  const { doc } = view.state;
  const slice = doc.slice(5, 5 + doc.child(1).nodeSize);
  const dropped = (moves) => {
    canvas._dropMoves = moves;
    view.someProp("transformPasted", (fit) => { canvas.fitted = fit(slice, view, false); return true; });
    canvas._dropMoves = false;
    return canvas.fitted.content;
  };
  assert.deepEqual(dropped(true).toJSON(), slice.content.toJSON());
  assert.equal(dropped(false).firstChild.attrs.bpId, null, "a copy is new");
  canvas.remove();
});
for (const [plain, want] of [
  ["**Look in C:\\new\\files and [docs](https://example.com)**", ["**Look in C:\\new\\files and ", "docs", "**"]],
  ["~~a\\*b **c\\_d [docs](https://example.com)** e\\f~~", ["~~a\\*b **c\\_d ", "docs", "** e\\f~~"]],
]) {
  test(`Markdown "${plain}" keeps its backslashes`, async () => {
    assert.deepEqual(inline(await pasted(field(), "", plain)).map((node) => node.value ?? node.children[0].value), want);
  });
}

await run(cases);
