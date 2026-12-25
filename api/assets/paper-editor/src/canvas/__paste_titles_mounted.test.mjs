// What a field cannot hold as a block is pasted as its words: a title first, the name under a quote last.
// Run: node src/canvas/__paste_titles_mounted.test.mjs
import assert from "node:assert/strict";
import { mount, paragraph, paste, press, run, select, tick, words } from "./__mounted_canvas.mjs";

const cases = [];
const test = (name, check) => cases.push([name, check]);
const field = (over) => ({ "data-vocabulary": JSON.stringify({ styles: ["normal", "h2"], lists: ["bullet"], marks: ["strong", "em"], annotations: [{ name: "link" }], of: [], ...over }) });
const BARE = field({ styles: ["normal"], lists: [], marks: [], annotations: [] });
const FULL = field({ styles: ["normal", "h1", "h2", "blockquote"], lists: ["bullet", "number"], marks: ["strong", "em", "code", "strikethrough"], of: ["code", "table"] });
const doc = (canvas) => canvas._editor.state.doc;
const said = (canvas) => canvas.querySelector("[data-bp-paste-notice]");
const lines = (canvas) => doc(canvas).textBetween(0, doc(canvas).content.size, "\n", "\n");
const solid = (text) => text.replace(/\s/g, "");
async function pasted(attributes, html, plain) {
  const canvas = await mount(attributes, [paragraph("p-1", "Zq")]);
  select(canvas, 3);
  paste(canvas, html, plain);
  await tick(2);
  return canvas;
}

const TITLED = [
  ["a callout", { id: "c", type: "callout", tone: "note", title: "Husk dette", content: words("Ta med nok vann.") }, ["Husk dette", "Ta med nok vann."]],
  ["a callout without text", { id: "c", type: "callout", tone: "note", title: "Husk dette", content: [] }, ["Husk dette"]],
  ["a collapsible box", { id: "e", type: "expandable", summary: "Mer", blocks: [paragraph("x", "Inni"), paragraph("y", "Til slutt")] }, ["Mer", "Inni", "Til slutt"]],
  ["a section", { id: "s", type: "section", title: "Del", blocks: [paragraph("x", "Inni")] }, ["Del", "Inni"]],
  ["a callout with an empty title", { id: "c", type: "callout", tone: "note", title: "", content: words("Kropp") }, ["Kropp"]],
  ["a section with an empty title", { id: "s", type: "section", title: "", blocks: [paragraph("x", "Inni")] }, ["Inni"]],
  ["a collapsible box with a list and code", { id: "e", type: "expandable", summary: "Mer", blocks: [{ id: "l", type: "list", ordered: false, items: [words("Melk"), words("Egg")] }, { id: "k", type: "code", value: "a_b()", lang: "js" }] }, ["Mer", "Melk", "Egg", "a_b()"]],
  ["a callout in a collapsible box", { id: "e", type: "expandable", summary: "Mer", blocks: [{ id: "c", type: "callout", tone: "note", title: "Husk dette", content: words("Kropp") }] }, ["Mer", "Husk dette", "Kropp"]],
];
for (const how of ["copied", "cut"]) for (const [name, block, want] of TITLED) test(`${name}, ${how} and pasted where it is not held: its title lands first, on its own`, async () => {
  const from = await mount({}, [paragraph("a", "Hei"), block, paragraph("b", "Ha det")]);
  from._editor.commands.selectAll();
  const { view } = from._editor;
  const { dom, text } = view.serializeForClipboard(view.state.selection.content());
  if (how === "cut") from._editor.commands.deleteSelection();
  assert.equal(JSON.stringify(from.recoverySnapshot().blocks).includes(want[0]), how === "copied");
  const FIELD = field({ styles: ["normal", "h1", "h2", "h3", "blockquote"], lists: ["bullet", "number"], of: ["image"] });
  for (const attributes of [BARE, FIELD]) {
    const canvas = await pasted(attributes, dom.innerHTML, text);
    assert.deepEqual(lines(canvas).split("\n"), ["ZqHei", ...want, "Ha det"]);
    if (attributes === BARE) assert.deepEqual([...new Set(canvas.recoverySnapshot().blocks.map((each) => each.type))], ["paragraph"]);
    canvas.undo();
    assert.equal(solid(lines(canvas)), "Zq");
    canvas.remove();
  }
});
test("a diagram that a field does not hold is told of as a diagram, and its caption stays", async () => {
  const SAID = /^Pasted the text\. Left out: a diagram\./;
  const inside = { id: "e", type: "expandable", summary: "Mer", blocks: [{ id: "d", type: "diagram", source: "graph TD", caption: "Kart" }] };
  for (const cut of [false, true]) for (const [block, want] of [[inside.blocks[0], ["Kart"]], [{ ...inside.blocks[0], caption: "" }, []], [inside, ["Mer", "Kart"]]]) {
    const from = await mount({}, [paragraph("a", "Hei"), block, paragraph("b", "Ha det")]);
    from._editor.commands.selectAll();
    const { view } = from._editor;
    const { dom, text } = view.serializeForClipboard(view.state.selection.content());
    if (cut) from._editor.commands.deleteSelection();
    for (const attributes of [BARE, FULL]) {
      const canvas = await pasted(attributes, dom.innerHTML, text);
      assert.deepEqual(lines(canvas).split("\n"), ["ZqHei", ...want, "Ha det"]);
      assert.match(said(canvas)?.textContent ?? "", SAID);
      canvas.remove();
    }
  }
});
test("a part of the text of a callout, or of a collapsible box, comes without the title nobody copied", async () => {
  for (const [block, first, last, want] of [[TITLED[0][1], "Ta", "vann.", "Tamednokvann."], [TITLED[2][1], "Inni", "slutt", "InniTilslutt"]]) {
    const from = await mount({}, [block]);
    const at = {};
    doc(from).descendants((node, pos) => {
      if (node.text?.includes(first)) at.from = pos + node.text.indexOf(first);
      if (node.text?.includes(last)) at.to = pos + node.text.indexOf(last) + last.length;
    });
    select(from, at.from, at.to);
    const { view } = from._editor;
    const { dom, text } = view.serializeForClipboard(view.state.selection.content());
    const canvas = await pasted(BARE, dom.innerHTML, text);
    assert.deepEqual(solid(lines(canvas)), `Zq${want}`);
  }
});
const NAME_SAID = /^(Pasted the text|Some of the text was left out)\. Left out: the name on a quote\./;
test("a quote keeps the name under it, copied or cut; where no quote is held it is a line after it, or, on a pullquote, where nobody sees it, told of", async () => {
  for (const type of ["pullquote", "blockquote"]) for (const cut of [false, true]) {
    const from = await mount({}, [paragraph("a", "Hei"), { id: "q", type, content: words("Ord"), cite: "Ibsen" }, paragraph("b", "Ha det")]);
    assert.equal(from.recoverySnapshot().blocks[1].cite, "Ibsen");
    from._editor.commands.selectAll();
    const { view } = from._editor;
    const { dom, text } = view.serializeForClipboard(view.state.selection.content());
    const stamped = dom.innerHTML;
    if (cut) from._editor.commands.deleteSelection();
    const canvas = await pasted({}, stamped, text);
    assert.equal(canvas.recoverySnapshot().blocks.find((block) => block.type === type)?.cite, "Ibsen", type);
    const bare = await pasted(BARE, stamped, text);
    const seen = type === "blockquote";
    assert.deepEqual(lines(bare).split("\n"), ["ZqHei", "Ord", ...(seen ? ["Ibsen"] : []), "Ha det"], type);
    assert.equal(NAME_SAID.test(said(bare)?.textContent ?? ""), !seen);
    const full = await pasted(FULL, stamped, text);
    assert.equal(JSON.stringify(full.recoverySnapshot().blocks).includes("Ibsen"), seen, type);
    assert.equal(NAME_SAID.test(said(full)?.textContent ?? ""), !seen);
  }
});

// Copies `from`..`to` (from the first letter of one word to the last of another) out of a paper with these blocks.
async function copied(blocks, from, to) {
  const canvas = await mount({}, blocks);
  const at = {};
  doc(canvas).descendants((node, pos) => {
    if (at.from == null && node.text?.includes(from)) at.from = pos + node.text.indexOf(from);
    if (node.text?.includes(to)) at.to = pos + node.text.indexOf(to) + to.length;
  });
  if (from) select(canvas, at.from, at.to);
  else canvas._editor.commands.selectAll();
  const { view } = canvas._editor;
  const { dom, text } = view.serializeForClipboard(view.state.selection.content());
  canvas.remove();
  return [dom.innerHTML, text];
}
test("a box that begins with a quote, copied from the quote: no title, and only what is left out is named", async () => {
  const quote = { id: "q", type: "blockquote", content: words("Ord"), cite: "Ibsen" };
  const box = (...blocks) => [{ id: "e", type: "expandable", summary: "Mer", blocks }, paragraph("b", "Slutt")];
  const tabs = { id: "t", type: "tabs", tabs: [{ label: "Fane", blocks: [paragraph("x", "Inni")] }] };
  for (const [blocks, from, want] of [[box(quote, paragraph("y", "Etter")), "Ord", ["Ord", "Ibsen", "Etter", "Slutt"]], [box(tabs), null, ["Mer", "Fane", "Inni", "Slutt"]]]) {
    const canvas = await pasted(BARE, ...(await copied(blocks, from, "Slutt")));
    assert.equal(solid(lines(canvas)), "Zq" + want.join(""));
    assert.equal(said(canvas), null, "the first reading of the copy, as HTML, says nothing of what then lands");
    canvas.remove();
  }
});
test("the name under a quote comes when the copy runs past it, and only then", async () => {
  for (const type of ["blockquote", "pullquote"]) {
    const blocks = [paragraph("a", "Hei"), { id: "q", type, content: words("Et ord her"), cite: "Ibsen" }, paragraph("b", "Slutt")];
    for (const [from, to, want] of [["Et", "Slutt", ["ZqEt ord her", "Ibsen", "Slutt"]], ["ord", "Slutt", ["Zqord her", "Ibsen", "Slutt"]],
      ["Hei", "ord", ["ZqHei", "Et ord"]], ["Hei", "her", ["ZqHei", "Et ord her"]], ["Et", "ord", ["ZqEt ord"]]]) {
      const [html, text] = await copied(blocks, from, to);
      for (const attributes of [BARE, FULL]) {
        const canvas = await pasted(attributes, html, text);
        const seen = type === "blockquote";
        assert.deepEqual(lines(canvas).split("\n"), want.filter((each) => seen || each !== "Ibsen"), `${type}, ${from} to ${to}`);
        assert.equal(JSON.stringify(canvas.recoverySnapshot().blocks).split("Ibsen").length - 1, seen && want.includes("Ibsen") ? 1 : 0, "a name is not kept where nobody sees it");
        assert.equal(NAME_SAID.test(said(canvas)?.textContent ?? ""), !seen && want.includes("Ibsen"), "it is told of when the copy reached it");
        canvas.remove();
      }
    }
  }
});
test("a title above the words is not copied when the copy began in them, whatever else the section holds", async () => {
  const table = { id: "t", type: "table", head: [words("H")], rows: [[words("C")]] };
  const quote = { id: "q", type: "blockquote", content: words("Ord"), cite: "Ibsen" };
  for (const [held, inside] of [[table, ["H", "C"]], [quote, ["Ord", "Ibsen"]]]) for (const [from, want] of [["Inni", ["Inni", ...inside, "Slutt"]], [null, ["Del", "Inni", ...inside, "Slutt"]]]) {
    const blocks = [{ id: "s", type: "section", title: "Del", blocks: [paragraph("x", "Inni"), held] }, paragraph("b", "Slutt")];
    const canvas = await pasted(BARE, ...(await copied(blocks, from, "Slutt")));
    assert.equal(solid(lines(canvas)), "Zq" + want.join(""));
    canvas.remove();
  }
});
test("a block with a title or a name, pasted in a list item, lands after the list, all of it", async () => {
  const LIST = [{ id: "l", type: "list", ordered: false, items: [words("Alfa"), words("Beta")] }, paragraph("z", "Omega")];
  const named = (type) => ({ id: "q", type, content: words("Ord"), cite: "Ibsen" });
  const ALONE = [
    [{ id: "c", type: "callout", tone: "note", title: "Husk", content: words("Kropp") }, ["Husk", "Kropp"]],
    [{ id: "c", type: "callout", tone: "note", title: "Husk", slots: { body: [paragraph("x", "Kropp")] } }, ["Husk", "Kropp"]],
    [{ id: "s", type: "section", title: "Del", blocks: [paragraph("x", "Inni")] }, ["Del", "Inni"]],
    [{ id: "e", type: "expandable", summary: "Mer", blocks: [paragraph("x", "Inni")] }, ["Mer", "Inni"]],
    [{ id: "n", type: "note", label: "Merk", lead: "Kort", content: words("Tekst") }, ["Merk", "Kort", "Tekst"]],
    [named("blockquote"), ["Ord", "Ibsen"]],
  ];
  for (const [block, want] of ALONE) {
    const [html, text] = await copied([block], null);
    for (const attributes of [field({}), FULL]) {
      const canvas = await mount(attributes, LIST);
      select(canvas, 7);
      paste(canvas, html, text);
      await tick(2);
      assert.deepEqual(lines(canvas).split("\n"), ["Alfa", "Beta", ...want, "Omega"], block.type);
      assert.equal(said(canvas), null);
      canvas.undo();
      assert.deepEqual(lines(canvas).split("\n"), ["Alfa", "Beta", "Omega"]);
      canvas.remove();
    }
  }
  const [html, text] = await copied([{ ...ALONE[0][0], title: "" }], null);
  const canvas = await mount(field({}), LIST);
  select(canvas, 7);
  paste(canvas, html, text);
  assert.deepEqual(lines(canvas).split("\n"), ["AlfaKropp", "Beta", "Omega"], "one line flows into the item, as before");
});
test("Enter in the middle of a named quote leaves the name on one half; at either end the quote keeps it", async () => {
  for (const type of ["pullquote", "blockquote"]) for (const [at, want] of [["ord", [[type, "Et ", "Ibsen"], [type, "ord her", undefined]]],
    ["Et", [["paragraph", "", undefined], [type, "Et ord her", "Ibsen"]]], [null, [[type, "Et ord her", "Ibsen"], ["paragraph", "", undefined]]]]) {
    const canvas = await mount({}, [{ id: "q", type, content: words("Et ord her"), cite: "Ibsen" }]);
    select(canvas, at ? 1 + "Et ord her".indexOf(at) : 11);
    press(canvas, "Enter", { code: "Enter", keyCode: 13 });
    const now = () => canvas.recoverySnapshot().blocks.map((block) => [block.type, (block.content ?? []).map((n) => n.value).join(""), block.cite]);
    assert.deepEqual(now(), want, `${type}, ${at}`);
    canvas.undo();
    assert.deepEqual(now(), [[type, "Et ord her", "Ibsen"]]);
    canvas.remove();
  }
});

const quote = (type, id = "q") => ({ id, type, content: words("Et ord"), cite: "Ibsen" });
test("two lines from one step, tab, column, or row of a table land, without its title; the name under the last follows where the copy ended", async () => {
  const two = [paragraph("p1", "Forste"), quote("blockquote")];
  const HOLDERS = {
    steps: { id: "s", type: "steps", steps: [{ id: "s1", title: "Tittel", blocks: two }, { id: "s2", title: "Neste", blocks: [paragraph("p3", "Siste")] }] },
    tabs: { id: "s", type: "tabs", tabs: [{ id: "s1", label: "Tittel", blocks: two }, { id: "s2", label: "Neste", blocks: [paragraph("p3", "Siste")] }] },
    columns: { id: "s", type: "columns", columns: [[paragraph("p1", "Forste"), paragraph("p2", "Et ord")], [paragraph("p3", "Siste")]] },
    table: { id: "s", type: "table", head: [words("Hode"), words("Annet")], rows: [[words("Forste"), words("Et ord")], [words("Siste"), words("Rad")]] },
  };
  for (const [name, holder] of Object.entries(HOLDERS)) {
    const blocks = [paragraph("a", "Hei"), holder, paragraph("b", "Slutt")];
    const named = ["steps", "tabs"].includes(name);
    for (const attributes of [BARE, field({})]) for (const [to, want] of [["Et ord", ["Forste", "Et ord"]], ["Siste", ["Forste", "Et ord", ...(named ? ["Ibsen", "Neste"] : []), "Siste"]]]) {
      const canvas = await pasted(attributes, ...(await copied(blocks, "Forste", to)));
      assert.equal(solid(lines(canvas)), solid("Zq" + want.join("")), `${name} to ${to}`);
      assert.equal(lines(canvas).split("\n").filter(Boolean).length >= want.length, true, "each on a line of its own");
      assert.equal(said(canvas), null);
      canvas.undo();
      assert.equal(solid(lines(canvas)), "Zq");
      canvas.remove();
    }
  }
});
test("steps and tabs with a quote or a table in them land all their words, and nothing is called by an inner name", async () => {
  const table = { id: "t", type: "table", head: [words("H")], rows: [[words("C")]] };
  for (const [type, key, title] of [["steps", "steps", "title"], ["tabs", "tabs", "label"]]) for (const [inside, want] of [[quote("blockquote"), ["Et ord", "Ibsen"]], [table, ["H", "C"]]]) {
    const holder = { id: "s", type, [key]: [{ [title]: "En", blocks: [paragraph("x", "Inni"), inside] }, { [title]: "To", blocks: [paragraph("y", "Andre")] }] };
    const [html, text] = await copied([paragraph("a", "Hei"), holder, paragraph("b", "Slutt")], null);
    for (const attributes of [BARE, FULL]) {
      const canvas = await pasted(attributes, html, text);
      assert.deepEqual(lines(canvas).split("\n").filter((each) => each !== "Zq").map((each) => each.replace(/^Zq/, "")), ["Hei", "En", "Inni", ...want, "To", "Andre", "Slutt"], type);
      assert.equal(said(canvas), null);
      canvas.remove();
    }
    // The stamp refused, for a link in it that runs something: the HTML is read, and no word is lost.
    const unsafe = html.replace('data-bp-fragment="[', 'data-bp-fragment="[{&quot;type&quot;:&quot;paragraph&quot;,&quot;attrs&quot;:{&quot;bpId&quot;:&quot;javascript:x&quot;}},');
    assert.notEqual(unsafe, html);
    const canvas = await pasted(BARE, unsafe, text);
    for (const word of ["En", "Inni", ...want, "To", "Andre", "Slutt"]) assert.ok(solid(lines(canvas)).includes(solid(word)), `${type}: ${word}`);
    assert.ok(!/bp[A-Z]/.test(said(canvas)?.textContent ?? ""));
    canvas.remove();
  }
});
test("what a block holds and the page does not show stays out of a real copy too; a field lands its chosen value, never an id", async () => {
  const more = { internal_note: "HEMMELIG", createdBy: "HEMMELIG", provenance: { prompt: "HEMMELIG" } };
  const HELD = [
    [{ type: "note", label: "Merk", text: "Hei" }, ["Merk", "Hei"]], [{ type: "cards", items: [{ title: "Kt", text: "Kx", ...more }] }, ["Kt", "Kx"]],
    [{ type: "code", value: "ny()", code: "HEMMELIG" }, ["ny()"]], [{ type: "stats", items: [{ label: "Tall", value: "42", ...more }] }, ["42", "Tall"]],
    [{ type: "table", head: [words("H")], rows: [[words("C")]] }, ["H", "C"]],
    [{ type: "image", src: "https://e.com/a.png" }, [], /an image/], [{ type: "embed", target: "HEMMELIG" }, [], /an embed/],
    [{ type: "chart", kind: "bar", caption: "Kart", series: [{ name: "HEMMELIG", points: [1] }] }, ["Kart"], /a Chart block/],
    [{ type: "field-select", label: "Status", value: "b", options: [{ value: "a", label: "HEMMELIG" }, { value: "b", label: "Valgt" }, { value: "c", label: "HEMMELIG" }] }, ["Status", "Valgt"]],
    [{ type: "field-reference", label: "Ref", value: "HEMMELIG" }, ["Ref"], /a Field block/], [{ type: "codelist", label: "Kode", value: "HEMMELIG" }, ["Kode"], /a Field block/],
    [{ type: "code-tabs", tabs: [{ label: "JS", value: "", code: "HEMMELIG" }] }, ["JS"]], [{ type: "novelty", title: "HEMMELIG" }, [], /an unknown block/],
  ];
  for (const [block, want, told] of HELD) {
    const [html, text] = await copied([paragraph("a", "Hei"), { id: "k", ...block, ...more }, paragraph("b", "Slutt")], null);
    const canvas = await pasted(BARE, html, text);
    assert.equal(solid(lines(canvas)), solid(["ZqHei", ...want, "Slutt"].join("")), block.type);
    if (told) assert.match(said(canvas)?.textContent ?? "", told);
    else assert.equal(said(canvas), null, block.type);
    canvas.remove();
  }
});
const INNER = {
  quote: quote("blockquote", "r"),
  table: { id: "tt", type: "table", head: [words("Hode")], rows: [[words("Celle")]] },
  checklist: { id: "tl", type: "list", task: true, ordered: false, items: [{ content: words("Gjort"), checked: true }] },
};
const nameKept = (canvas) => JSON.stringify(canvas.recoverySnapshot().blocks.filter((block) => block.type === "pullquote")).includes("Ibsen");
test("a pullquote keeps its name in a paper, beside a section, a fold-out, a step or a tab with a quote, a table or a checklist in it", async () => {
  let count = 0;
  for (const [outer, wrap] of Object.entries({
    section: (blocks) => ({ id: "s", type: "section", title: "Del", blocks }), expandable: (blocks) => ({ id: "s", type: "expandable", summary: "Del", blocks }),
    steps: (blocks) => ({ id: "s", type: "steps", steps: [{ title: "Del", blocks }] }), tabs: (blocks) => ({ id: "s", type: "tabs", tabs: [{ label: "Del", blocks }] }),
  })) for (const [name, block] of Object.entries(INNER)) {
    const paper = [wrap([paragraph("x", "Inni"), block]), quote("pullquote"), paragraph("b", "Slutt")];
    const canvas = await pasted({}, ...(await copied(paper, null)));
    assert.ok(nameKept(canvas), `${name} in ${outer}: the name stands on the quote`);
    assert.equal(said(canvas), null, `${name} in ${outer}`);
    // Every block is what it was, and every word stands: the copy is rebuilt, and not read as text.
    assert.deepEqual(canvas.recoverySnapshot().blocks.slice(1).map((each) => each.type), [outer, "pullquote", "paragraph"], `${name} in ${outer}`);
    const textsOf = (blocks) => [...JSON.stringify(blocks).matchAll(/"(?:value|title|summary|label|cite)":"([^"]+)"/g)].map((match) => match[1]).sort();
    assert.deepEqual(textsOf(canvas.recoverySnapshot().blocks), [...textsOf(paper), "Zq"].sort(), `${name} in ${outer}`);
    canvas.remove();
    count++;
  }
  assert.equal(count, 12);
});
test("a paper that cannot take the copy as it was says so when the name kept on a pullquote is lost", async () => {
  // A checklist in columns or in a terminal cannot be rebuilt.
  const inside = [paragraph("x", "Inni"), INNER.checklist];
  for (const box of [{ id: "s", type: "columns", columns: [inside, [paragraph("y", "Ved siden")]] }, { id: "s", type: "terminal", title: "Del", children: inside }]) {
    for (const [blocks, told] of [[[box, quote("pullquote"), paragraph("b", "Slutt")], true], [[box, paragraph("b", "Slutt")], false]]) {
      const canvas = await pasted({}, ...(await copied(blocks, null)));
      assert.equal(NAME_SAID.test(said(canvas)?.textContent ?? ""), told, box.type);
      assert.equal(nameKept(canvas), false);
      for (const word of ["Inni", "Gjort", "Slutt"]) assert.ok(lines(canvas).includes(word), `${box.type}: ${word}`);
      canvas.remove();
    }
  }
  const alone = await pasted({}, ...(await copied([quote("pullquote"), paragraph("b", "Slutt")], null)));
  assert.deepEqual([nameKept(alone), said(alone)], [true, null]);
});
test("every stretch of a deep paper, word to word: what it reached lands in order, and nothing above or below it", async () => {
  const p = (id, value) => paragraph(id, value);
  const box = (id, title, value) => ({ id, type: "callout", tone: "note", title, content: words(value) });
  const named = (id, value, cite, type = "blockquote") => ({ id, type, content: words(value), cite });
  const PAPER = [p("a", "Aaa"),
    { id: "s", type: "section", title: "Tsek", blocks: [p("b", "Bbb"), box("c", "Tcal", "Ccc"), named("q", "Ddd", "Nnav"), p("e", "Eee")] },
    { id: "x", type: "expandable", summary: "Texp", blocks: [named("q2", "Fff", "Npul", "pullquote"), p("g", "Ggg")] },
    { id: "st", type: "steps", steps: [{ title: "Tst1", blocks: [p("h", "Hhh"), named("q3", "Iii", "Nst1")] }, { title: "Tst2", blocks: [box("c2", "Tca2", "Jjj")] }] },
    { id: "co", type: "columns", columns: [[p("k", "Kkk")], [p("k2", "Lll")]] },
    { id: "te", type: "terminal", title: "Tter", children: [p("m", "Mmm")], footer: "Bunn" },
    { id: "n", type: "note", label: "Tlab", lead: "Tlea", content: words("Nnn") }, p("o", "Ooo")];
  const ORDER = "Aaa Tsek Bbb Tcal Ccc Ddd Nnav Eee Texp Fff Npul Ggg Tst1 Hhh Iii Nst1 Tst2 Tca2 Jjj Kkk Lll Tter Mmm Bunn Tlab Tlea Nnn Ooo".split(" ");
  const WORDS = ORDER.filter((word) => /^(.)\1\1$/i.test(word));
  const from = await mount({}, PAPER);
  const at = {};
  doc(from).descendants((node, pos) => { for (const word of WORDS) if (node.text?.includes(word)) at[word] = pos + node.text.indexOf(word); });
  assert.equal(Object.keys(at).length, 15);
  const wrong = [];
  let count = 0;
  for (const [i, first] of WORDS.entries()) for (const last of WORDS.slice(i)) {
    select(from, at[first], at[last] + 3);
    const { dom, text } = from._editor.view.serializeForClipboard(from._editor.state.selection.content());
    const canvas = await mount(BARE, [paragraph("p-1", "")]);
    paste(canvas, dom.innerHTML, text);
    const reached = ORDER.slice(ORDER.indexOf(first), ORDER.indexOf(last) + 1);
    const got = lines(canvas).split("\n").filter(Boolean).join(" ");
    if (got !== reached.filter((word) => word !== "Npul").join(" ") || NAME_SAID.test(said(canvas)?.textContent ?? "") !== reached.includes("Npul")) wrong.push(`${first}-${last}: ${got}`);
    canvas.remove();
    count += 1;
  }
  assert.equal(count, 120);
  assert.deepEqual(wrong, []);
});
test("cut from the middle of a named quote to past its end and pasted back: the name stands once", async () => {
  // A field stores its quotes as pullquotes.
  for (const [type, attributes] of [["blockquote", {}], ["pullquote", {}], ["pullquote", FULL]]) {
    const canvas = await mount(attributes, [paragraph("a", "Hei"), { id: "q", type, content: words("Et ord her"), cite: "Ibsen" }, paragraph("b", "Slutt")]);
    let start = null;
    let end = null;
    doc(canvas).descendants((node, pos) => {
      if (node.text?.includes("ord")) start = pos + node.text.indexOf("ord");
      if (node.text?.includes("Slutt")) end = pos + 5;
    });
    select(canvas, start, end);
    const { dom, text } = canvas._editor.view.serializeForClipboard(canvas._editor.state.selection.content());
    canvas._editor.commands.deleteSelection();
    paste(canvas, dom.innerHTML, text);
    await tick(2);
    assert.equal(solid(lines(canvas)).replace("Ibsen", ""), "HeiEtordherSlutt");
    assert.equal(JSON.stringify(canvas.recoverySnapshot().blocks).split("Ibsen").length - 1, 1, type);
    canvas.remove();
  }
});
test("an older text stored beside the words that are shown, which nobody sees, stays behind and is not told of", async () => {
  for (const type of ["ingress", "pullquote", "blockquote", "callout"]) for (const cut of [false, true]) for (const attributes of [BARE, FULL, field()]) {
    const from = await mount({}, [paragraph("a", "Hei"), { id: "q", type, ...(type === "callout" ? { tone: "note" } : {}), content: words("Synlig"), text: "Gammelt" }, paragraph("b", "Slutt")]);
    from._editor.commands.selectAll();
    const { view } = from._editor;
    const { dom, text } = view.serializeForClipboard(view.state.selection.content());
    if (cut) from._editor.commands.deleteSelection();
    const canvas = await pasted(attributes, dom.innerHTML, text);
    assert.deepEqual(lines(canvas).split("\n"), ["ZqHei", "Synlig", "Slutt"], type);
    assert.equal(JSON.stringify(doc(canvas).toJSON()).includes("Gammelt"), false, `${type}: not in the field, shown or not`);
    assert.equal(said(canvas), null, type);
    canvas.remove();
    from.remove();
  }
});
const BULLETS = field({ styles: [], lists: ["bullet"], marks: [], annotations: [] });
const HEADS = field({ styles: ["h2"], lists: [], marks: [], annotations: [] });
test("a table in a box, pasted where no line of it can stand, is refused in words", async () => {
  const blocks = [{ id: "t", type: "table", head: [words("Hode")], rows: [[words("Celle")]] }];
  for (const box of [{ type: "section", title: "Del", blocks }, { type: "expandable", summary: "Mer", blocks }, { type: "steps", steps: [{ title: "Steg", blocks }] }, { type: "tabs", tabs: [{ label: "Fane", blocks }] }]) {
    const from = await mount({}, [{ id: "s", ...box }]);
    from._editor.commands.selectAll();
    const { dom, text } = from._editor.view.serializeForClipboard(from._editor.state.selection.content());
    for (const [attributes, block] of [[HEADS, { id: "h", type: "heading", level: 2, text: "Tittel" }], [BULLETS, { id: "l", type: "list", ordered: false, items: [words("Punkt")] }]]) {
      const canvas = await mount(attributes, [block]);
      const before = lines(canvas);
      select(canvas, attributes === HEADS ? 3 : 5);
      paste(canvas, dom.innerHTML, text);
      await tick(3);
      assert.ok(lines(canvas) !== before || canvas.querySelector("[data-bp-paste-notice], [data-bp-text-boundary]"), `${box.type}: silent`);
      canvas.remove();
    }
    from.remove();
  }
});
// The page reads the address of a link that is a mark from `attrs` first (inline.ex apply_mark), then from the mark.
const linked = (mark) => {
  const line = [...words("Se "), { type: "text", value: "Lenke", marks: [{ type: "link", ...mark }] }];
  const inside = [{ id: "x", type: "paragraph", content: line }];
  return [inside[0], { id: "s", type: "section", title: "Del", blocks: inside }, { id: "l", type: "list", ordered: false, items: [line, words("To")] }, { id: "t", type: "steps", steps: [{ title: "Steg", blocks: inside }] }];
};
async function landedLinks(block, attributes) {
  const from = await mount({}, [paragraph("a", "Hei"), block, paragraph("b", "Slutt")]);
  from._editor.commands.selectAll();
  const { dom, text } = from._editor.view.serializeForClipboard(from._editor.state.selection.content());
  const canvas = await pasted(attributes, dom.innerHTML, text);
  const found = [];
  const walk = (value) => { for (const [key, part] of Object.entries(value ?? {})) if (key === "href") found.push(part); else if (part && typeof part === "object") walk(part); };
  walk(canvas.recoverySnapshot().blocks);
  const letters = solid(lines(canvas));
  from.remove();
  canvas.remove();
  return { found, letters };
}
test("a link that keeps its address in attrs lands with it, from a paragraph, a section, a list and a step", async () => {
  for (const attributes of [field(), FULL]) for (const block of linked({ attrs: { href: "https://x.no/a" } })) {
    const { found, letters } = await landedLinks(block, attributes);
    assert.deepEqual(found, ["https://x.no/a"], block.type);
    assert.ok(letters.includes("SeLenke"), letters);
  }
});
test("an address in attrs passes the same check as one on the mark: a script lands from neither", async () => {
  // The one with a tab in it is stored as it is on the mark, and the page and the editor lead it nowhere (safe-url.js).
  for (const href of ["javascript:alert(1)", "JavaScript :alert(1)", "data:text/html,<b>x</b>", "java\tscript:alert(1)", "//evil.example/a"]) {
    const [inAttrs, onMark] = [linked({ attrs: { href } }), linked({ href })];
    for (let i = 0; i < inAttrs.length; i += 1) {
      const [one, other] = [await landedLinks(inAttrs[i], field()), await landedLinks(onMark[i], field())];
      assert.deepEqual(one, other, `${href} in a ${inAttrs[i].type}`);
      assert.ok(one.found.every((each) => !/^(javascript\s*:|data:)/i.test(each)), JSON.stringify(one.found));
    }
  }
});
test("a word with a mark on itself, copied from the text before a block to that word, lands or is told of where the field has no such mark", async () => {
  const lost = [];
  for (const mark of [{ type: "bold" }, "strong", { type: "em" }, "s", { type: "code" }, { type: "underline" }, { type: "link", href: "https://x.no/a" }, { type: "link", attrs: { href: "https://x.no/a" } }]) {
    const line = [...words("Se "), { type: "text", value: "Merket", marks: [mark] }, ...words(" her")];
    const inside = [{ id: "x", type: "paragraph", content: line }];
    for (const box of [inside[0], { id: "s", type: "steps", steps: [{ title: "Steg", blocks: inside }] }, { id: "s", type: "section", title: "Del", blocks: inside }, { id: "l", type: "list", ordered: false, items: [line, words("To")] }]) {
      const from = await mount({}, [paragraph("a", "Foran"), box]);
      let to = 0;
      doc(from).descendants((node, pos) => { if (node.text?.includes("Merket")) to = pos + node.text.indexOf("Merket") + 6; });
      select(from, 1, to);
      const { dom, text } = from._editor.view.serializeForClipboard(from._editor.state.selection.content());
      for (const [name, attributes, block, at] of [["bare", BARE, paragraph("p", "Zq"), 3], ["bullets", BULLETS, { id: "l", type: "list", ordered: false, items: [words("Punkt")] }, 5], ["heads", HEADS, { id: "h", type: "heading", level: 2, text: "Tittel" }, 3]]) {
        const canvas = await mount(attributes, [block]);
        select(canvas, at);
        paste(canvas, dom.innerHTML, text);
        await tick(3);
        // Several lines do not fit in a title, nor always in an item: that is said, with a mark or without.
        const told = name !== "bare" && canvas.querySelector("[data-bp-paste-notice], [data-bp-text-boundary]");
        if (!told && !/Foran.*Se\s?Merket/s.test(lines(canvas))) lost.push(`${name} ${box.type} ${JSON.stringify(mark)}: ${lines(canvas)} «${said(canvas)?.textContent ?? ""}»`);
        canvas.remove();
      }
      from.remove();
    }
  }
  assert.deepEqual(lost, []);
});

await run(cases);
