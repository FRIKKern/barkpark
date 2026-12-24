// When a paste lost something, the page says so once, when the paste is through.
// Run: node src/canvas/__paste_says_mounted.test.mjs
import assert from "node:assert/strict";
import { leaves, mount, paragraph, paste, run, select, tick, type, window } from "./__mounted_canvas.mjs";
import { readFileSync } from "node:fs";
import { StepMap } from "@tiptap/pm/transform";
import { loadStringsFrom } from "../i18n.js";
import { leadsTo, leftOut, lost, placesOf, plainPasteKeys, textIn } from "./paste-says.js";
import { readHTML } from "./plain-paste.js";

const cases = [];
const test = (name, check) => cases.push([name, check]);
const words = (value) => [{ type: "text", value }];
const field = (over) => ({ "data-vocabulary": JSON.stringify({ styles: ["normal", "h2"], lists: ["bullet"], marks: ["strong", "em"], annotations: [{ name: "link" }], of: [], ...over }) });
const BARE = field({ lists: [], marks: [], annotations: [] });
const FULL = field({ styles: ["normal", "h1", "h2", "blockquote"], lists: ["bullet", "number"], marks: ["strong", "em", "code", "strikethrough"], of: ["code", "table"] });
const SIGNS = "Read as Markdown: some signs became formatting.";
const NUMBER = "Read as Markdown: a number changed.";
const BOTH = "Read as Markdown: some signs became formatting, and a number changed.";
const SOME = "Some of the text was left out.";
const INSTEAD = "To paste it as plain text: undo the paste, then Ctrl+Shift+V.";
const doc = (canvas) => canvas._editor.state.doc;
const said = (canvas) => canvas.querySelector("[data-bp-paste-notice]");
const lines = (canvas) => doc(canvas).textBetween(0, doc(canvas).content.size, "\n", "\n");
const all = (canvas) => leaves(canvas.recoverySnapshot().blocks).map((leaf) => leaf.text).join("");
const solid = (text) => text.replace(/\s/g, "");
async function pasted(attributes, html, plain, { blocks = [paragraph("p-1", "Zq")], at = [3] } = {}) {
  const canvas = await mount(attributes, blocks);
  select(canvas, ...at);
  paste(canvas, html, plain);
  await tick(2);
  return canvas;
}

// What the notice says can be done, done: undo, then paste with Shift. Everything stands as it is written, and nothing in
// it became formatting. Answers whether the notice said so.
async function asPlain(canvas, html, plain, name) {
  if (!said(canvas)?.textContent.endsWith(INSTEAD)) return false;
  const { input } = canvas._editor.view;
  const kinds = () => {
    const found = [];
    doc(canvas).descendants((node) => { found.push(...node.marks.map((mark) => mark.type.name), ...(["paragraph", "text", "hardBreak"].includes(node.type.name) ? [] : [node.type.name])); });
    return [...new Set(found)].sort().join();
  };
  canvas.undo();
  const { from, to } = canvas._editor.state.selection;
  const over = solid(doc(canvas).textBetween(from, to)).length; // what the paste takes the place of
  const [before, was] = [solid(lines(canvas)), kinds()];
  Object.assign(input, { shiftKey: true, lastKeyCode: 86 });
  paste(canvas, html, plain);
  await tick(2);
  Object.assign(input, { shiftKey: false });
  const now = solid(lines(canvas));
  assert.ok(now.includes(solid(plain)), `${name}: ${now}`);
  assert.equal(now.length, before.length - over + solid(plain).length, name);
  assert.equal(kinds(), was, name);
  assert.equal(said(canvas), null, name);
  return true;
}

// ── signs and numbers in plain text ──────────────────────────────────────────
// Each stands as it is written, or the page says that signs went. (A sign that makes a block of a line is there to see.)
const ROWS = ["C:\\new\\test", "my_file_name.txt", "2*3*4", "a == b and c == d", "SELECT * FROM a; SELECT * FROM b", "__init__.py", "def __init__(self):", '__name__ == "__main__"', "src/__tests__/a.js", "*.js,*.ts", "SELECT a.*, b.* FROM t", "?q=_a_&b", "x**2 + y**2",
  "src/**/*.js and test/**/*.js", "if (a==b && c==d)", "S*** happens, f*** it", "Name: ____________", "un*believ*able", "handlers[i](event)", "see [x](https://e.com) here", "[[1,2],[3,4]]", "if [[ -f a ]]", "page#top", "color: #ff0000;", "C:\\.git", "C:\\(old)", "echo \\$HOME",
  "¯\\_(ツ)_/¯", "\\\\server\\share", "Kurs i C #", "C# and F#", "~/a and ~~b~~", "https://e.com/a_b_c", "100% & <b>", "👍🏽 🎉", "`a_b`", "**bold**", "x < y > z"];
const PLACES = {
  alone: (row) => row, "after a list": (row) => `- Rod\n\n${row}`, "in a list": (row) => `- ${row}`, "in a checklist": (row) => `- [x] ${row}`, "in a heading": (row) => `## ${row}`, "in a callout's title": (row) => `> [!note] ${row}\n> body`,
  "in a table": (row) => `| a | b |\n| --- | --- |\n| ${row} | x |`, "in a cell too many": (row) => `| a | b |\n| --- | --- |\n| 1 | 2 | ${row} |`, twice: (row) => `${row}\n\n${row}`,
};
for (const [place, around] of Object.entries(PLACES)) test(`signs ${place}: they stay, or the page says that they went`, async () => {
  let [stayed, told, again] = [0, 0, 0];
  for (const attributes of [{}, field(), BARE, FULL]) for (const row of ROWS) {
    const canvas = await pasted(attributes, "", around(row));
    let has = solid(lines(canvas));
    doc(canvas).descendants((node) => { has += solid(node.attrs.title ?? node.attrs.value ?? ""); });
    const kept = has.split(solid(row)).length - 1 >= (place === "twice" ? 2 : 1);
    if (kept) stayed += 1;
    else told += 1;
    assert.equal(said(canvas) !== null, !kept, `${row}: ${has}: ${said(canvas)?.textContent}`);
    if (!kept) again += await asPlain(canvas, "", around(row), `${place}: ${row}`);
    canvas.remove();
  }
  assert.ok(stayed && told, `${stayed} stayed, ${told} told`);
  assert.equal(again, told, "every one of them says how to paste it as plain text, and that is true");
});
test("a link's address is not missing where a link has it: only its signs went", async () => {
  for (const [row, attributes, tells] of [["see [x](https://e.com) here", {}, SIGNS], ["see [x](https://e.com) here", BARE, undefined], ["- a\n\nhandlers[i](event)", {}, undefined], ["- a\n\nhandlers[i](/event)", {}, SIGNS]]) {
    const canvas = await pasted(attributes, "", row);
    assert.equal(said(canvas)?.textContent, tells && `${tells} ${INSTEAD}`, `${row}: ${lines(canvas)}`);
    canvas.remove();
  }
});
test("a list that gets other numbers than it had is told; one that keeps them is not", async () => {
  for (const [markdown, tells] of [["1. a\n\nb\n\n2. c", NUMBER], ["2024. A year", NUMBER], ["3. a\n4. b", NUMBER], ["2024. A *good* year", BOTH], ["1. a *b*\n2. c", SIGNS], ["1. a\n2. b"], ["1. a\n1. b"]]) {
    const canvas = await pasted({}, "", markdown);
    assert.equal(said(canvas)?.textContent, tells && `${tells} ${INSTEAD}`, markdown);
    canvas.remove();
  }
  const cell = await pasted({}, "", "2024. A year\n\n| a |\n| --- |\n| b | Hat |");
  assert.equal(said(cell)?.textContent, `${SOME} ${INSTEAD}`, "words are missing too, and that is what is said");
  const bullets = await pasted(field(), "", "1. a\n2. b");
  assert.equal(said(bullets)?.textContent, `${SOME} ${INSTEAD}`, "the numbers became bullets");
  const none = await pasted(BARE, "", "2024. A year");
  assert.deepEqual([said(none), all(none)], [null, "Zq2024. A year\n"]);
});

test("pasted with Shift, what the notice was about stands as it is written, wherever the caret is", async () => {
  const list = (ordered) => [{ id: "l-1", type: "list", ordered, items: [words("Alfa"), words("Beta")] }, paragraph("p-2", "Siste")];
  const PLACE = [[[paragraph("p-1", "")], [1]], [[paragraph("p-1", "Zqxj")], [3]], [[paragraph("p-1", "Zqxj")], [2, 4]], [list(false), [5]], [list(true), [5]],
    [[{ id: "q-1", type: "blockquote", content: words("Zqxj") }], [3]], [[{ id: "c-1", type: "callout", tone: "note", content: words("Zqxj") }], [3]], [[{ id: "t-1", type: "table", rows: [[words("A"), words("B")]] }], [4]]];
  const TEXT = ["a == b and c == d", "def __init__(self):", "A. Hansen wrote", "1. first", "2024. A *good* year", "`a_b` **c** ~~d~~", "- Rod\n\nC:\\new\\test", "1. Kok\n\nVent\n\n2. Hell", "[[1,2],[3,4]]", "see [x](https://e.com) here"];
  const HTML = [["<p>def __init__(self):</p>", "def __init__(self):"], ["<ol start=3><li>Kok</li><li>Hell</li></ol>", "3. Kok\n4. Hell"]];
  let [told, again] = [0, 0];
  for (const attributes of [{}, field(), BARE, FULL, field({ styles: ["h2"], lists: [], of: ["table"] })]) for (const [blocks, at] of PLACE) for (const [html, plain] of [...TEXT.map((text) => ["", text]), ...HTML]) {
    const canvas = await pasted(attributes, html, plain, { blocks, at });
    if (said(canvas)) told += 1;
    again += await asPlain(canvas, html, plain, JSON.stringify([attributes, blocks[0].type, at, plain]));
    canvas.remove();
  }
  assert.ok(again > 100, `${told} told, ${again} say how`);
});

// ── words ────────────────────────────────────────────────────────────────────
const LOSES = "<ul><li><b>Coat</b><blockquote>Boots</blockquote></li></ul>";
test("words that did not land are told, whatever the paste looked like, and never as signs", async () => {
  for (const html of [LOSES, "<ul><li><b>Coat</b><pre>npm start</pre></li></ul>", "<ul><li><b>Coat</b><p>👍</p></li></ul>", "<ul><li><b>Coat</b><p>Coat</p></li></ul>", `<ul><li><b>a</b><p title="t">_x_</p></li></ul>`]) {
    const canvas = await pasted(field({ marks: [] }), html, "");
    assert.equal(said(canvas)?.textContent, SOME, html);
    canvas.remove();
  }
});
test("signs that were left out, and became no formatting, are not told as formatting", async () => {
  for (const line of ["***", "???", "+ -"]) {
    const canvas = await pasted(field({ marks: [] }), `<ul><li><b>Coat</b><p>${line}</p></li></ul>`, "");
    assert.equal(said(canvas)?.textContent, SOME, line);
    canvas.remove();
  }
  const cell = await pasted({}, "", "| a |\n| --- |\n| b | ??? |");
  assert.equal(said(cell)?.textContent, `${SOME} ${INSTEAD}`, "no sign of Markdown");
  const from = await mount({}, [paragraph("a", "Hei"), { id: "c", type: "callout", tone: "note", title: "**", content: words("Kropp") }]);
  from._editor.commands.selectAll();
  const { dom, text } = from._editor.view.serializeForClipboard(from._editor.state.selection.content());
  const title = await pasted(BARE, dom.innerHTML, text);
  assert.deepEqual([solid(lines(title)), said(title)], ["ZqHei**Kropp", null], "a title in our own copy, which lands");
  const code = await pasted({}, "<div><span>import</span> <span>__init__</span></div>", "import __init__");
  assert.equal(said(code)?.textContent, `${SIGNS} ${INSTEAD}`, "from a code editor, where they did");
});
test("one notice: what was left out beside the words stands in the same one", async () => {
  const canvas = await pasted(field({ marks: [] }), `${LOSES}<p>Hat</p><img src="/x.png">`, "Coat Boots Hat");
  assert.equal(canvas.querySelectorAll("[data-bp-paste-notice]").length, 1);
  assert.match(said(canvas).textContent, /^Some of the text was left out\. Left out: an image\./);
  assert.ok(said(canvas).textContent.endsWith(INSTEAD));
  const alone = await pasted(field(), `<p>Hat</p><img src="/x.png">`, "");
  assert.match(said(alone).textContent, /^Pasted the text\. Left out: an image\./);
});
test("a paste that was refused in silence is told, and one refused in words says no more than that", async () => {
  const table = [{ id: "t-1", type: "table", rows: [[words("A"), words("B")]] }];
  const silent = await pasted(field({ styles: ["h2"], of: ["table"] }), "", "- [x] Coat", { blocks: table, at: [4] });
  assert.match(said(silent).textContent, /^Nothing was pasted\./);
  const list = [{ id: "l-1", type: "list", ordered: false, items: [words("Alpha")] }];
  const nobody = await pasted(field({ marks: [] }), "<h2><code>Hat</code></h2>", "Hat", { blocks: list, at: [5] });
  assert.equal(solid(lines(nobody)), "Alpha");
  assert.match(said(nobody)?.textContent ?? "", /^Nothing was pasted\./, "no rule of ours had anything to say of this one");
  const refused = await pasted(field(), "<p>Coat</p><blockquote>Boots</blockquote>", "Coat", { blocks: list, at: [5] });
  assert.equal(said(refused), null);
  assert.match(refused.querySelector("[data-bp-text-boundary]").textContent, /not applied\.$/);
});
// Our own copy of these blocks, as the clipboard has it.
async function copyOf(blocks, change) {
  const from = await mount({}, blocks);
  change?.(from);
  from._editor.commands.selectAll();
  const { dom, text } = from._editor.view.serializeForClipboard(from._editor.state.selection.content());
  from.remove();
  return [dom.innerHTML, text];
}
const linked = (href, text = "kartet") => [{ type: "text", value: "Se " }, { type: "link", href, children: words(text) }, { type: "text", value: " her" }];
const NO_HEADINGS = field({ styles: ["normal"], lists: [] });
test("our own copy: the address of a link is told where it went with the block around it, and only there", async () => {
  const at = "https://e.com/kart";
  const COPIES = {
    "a heading": [{ type: "heading", level: 1, content: linked(at) }], "a heading of another level": [{ type: "heading", level: 3, content: linked(at) }],
    "a heading between texts": [{ type: "paragraph", content: words("F\u00f8r") }, { type: "heading", level: 2, content: linked(at) }, { type: "paragraph", content: words("Etter") }],
    "a mail address": [{ type: "heading", level: 1, content: linked("mailto:kari@e.com", "Kari") }], "a page link": [{ type: "heading", level: 1, content: [{ type: "text", value: "Se " }, { type: "wikilink", target: "Plan", children: words("planen") }] }],
  };
  for (const [name, parts] of Object.entries(COPIES)) {
    const blocks = parts.map((part, i) => ({ id: `b-${i}`, ...part }));
    const copy = await copyOf(blocks);
    const lost = await pasted(NO_HEADINGS, ...copy);
    assert.equal(said(lost)?.textContent, "The address of a link was left out.", `${name}: ${lines(lost)}`);
    const kept = await pasted({}, ...copy);
    assert.equal(said(kept)?.textContent, undefined, `${name}, in a paper`);
  }
  // It can still be read; the field has no links at all; the block lands whole; or its text is one the field takes.
  const shown = await pasted(NO_HEADINGS, ...await copyOf([{ id: "h", type: "heading", level: 1, content: linked(at, at) }]));
  assert.deepEqual([solid(lines(shown)), said(shown)], [`ZqSe${at}her`, null]);
  const none = await pasted(field({ styles: ["normal"], annotations: [] }), ...await copyOf([{ id: "h", type: "heading", level: 1, content: linked(at) }]));
  assert.deepEqual([solid(lines(none)), said(none)], ["ZqSekartether", null]);
  for (const block of [{ type: "list", ordered: false, items: [linked(at)] }, { type: "blockquote", content: linked(at) }, { type: "table", rows: [[linked(at), words("x")]] }]) {
    const canvas = await pasted(field(), ...await copyOf([{ id: "b", ...block }]));
    assert.deepEqual([said(canvas)?.textContent, solid(lines(canvas)).includes("Sekartether")], [undefined, true], block.type);
  }
  const unknown = await pasted(NO_HEADINGS, ...await copyOf([{ id: "g", type: "gauge", caption: linked(at) }]));
  assert.match(said(unknown).textContent, /^Nothing was pasted\./, "a block nobody knows");
  const button = await pasted({}, ...await copyOf([{ id: "a", type: "action", label: "Trykk", href: at }]));
  assert.equal(said(button), null);
});
test("our own copy: an address that was changed since the list came is the one that counts", async () => {
  const copy = await copyOf([{ id: "l", type: "list", ordered: false, items: [linked("https://e.com/gammel")] }], (from) => {
    const { state, view } = from._editor;
    let at = 0;
    state.doc.descendants((node, pos) => { if (node.text === "kartet") at = pos; });
    view.dispatch(state.tr.removeMark(at, at + 6).addMark(at, at + 6, state.schema.marks.link.create({ href: "https://e.com/ny" })));
  });
  assert.ok(copy[0].includes("https://e.com/ny") && copy[0].includes("https://e.com/gammel"), "the list still has its old source");
  const canvas = await pasted({}, ...copy);
  assert.equal(said(canvas)?.textContent, undefined);
});
test("our own copy: where a picture or a film lies is no text of the page", async () => {
  for (const [media, name] of [[{ type: "image", src: "https://e.com/k.png" }, "an image"], [{ type: "image", src: "https://e.com/k.png", alt: "Kart" }, "an image"], [{ type: "video", src: "https://e.com/f.mp4", poster: "https://e.com/f.jpg" }, "a video"]]) {
    const canvas = await pasted(field(), ...await copyOf([paragraph("a", "F\u00f8r"), { id: "m", ...media }, paragraph("e", "Etter")]));
    assert.ok(said(canvas).textContent.startsWith(`Pasted the text. Left out: ${name}.`), said(canvas).textContent);
  }
});
test("our own copy: words that a block stores and nobody sees are no text of its (unseen-text.js)", async () => {
  for (const type of ["ingress", "pullquote", "blockquote", "callout"]) {
    const old = { id: "b", type, content: words("Kropp"), text: "Gammel tekst", ...(type === "callout" ? { tone: "note" } : {}) };
    const copy = await copyOf([paragraph("a", "Hei"), old]);
    assert.ok(copy[0].includes("Gammel tekst"), `${type}: the copy carries them`);
    const canvas = await pasted(BARE, ...copy);
    assert.deepEqual([solid(lines(canvas)), said(canvas)?.textContent], ["ZqHeiKropp", undefined], type);
    assert.equal(said(await pasted({}, ...copy)), null, `${type}, in a paper`);
  }
  // What can be seen lands, as a callout's title, or is told of all the same, as the name on a pullquote.
  const titled = await pasted(BARE, ...await copyOf([paragraph("a", "Hei"), { id: "b", type: "callout", tone: "note", title: "Tittel", content: words("Kropp"), text: "Gammel tekst" }]));
  assert.deepEqual([solid(lines(titled)), said(titled)?.textContent], ["ZqHeiTittelKropp", undefined]);
  const named = await pasted(BARE, ...await copyOf([paragraph("a", "Hei"), { id: "b", type: "pullquote", cite: "Ibsen", content: words("Kropp"), text: "Gammel tekst" }]));
  assert.equal(solid(lines(named)), "ZqHeiKropp");
  assert.match(said(named)?.textContent ?? "", /the name on a quote/);
  for (const canvas of [titled, named]) assert.equal(JSON.stringify(canvas.recoverySnapshot().blocks).includes("Gammel"), false);
});
test("our own copy: a title the field has no place for lands as a line, and nothing is told", async () => {
  const blocks = [paragraph("a", "Hei"), { id: "c", type: "callout", tone: "note", title: "Tittel", content: words("Kropp") }, { id: "k", type: "code", value: "a_b()", lang: "js" }, { id: "e", type: "expandable", summary: "Mer", blocks: [paragraph("x", "Inni")] }];
  const from = await mount({}, blocks);
  const copied = (...range) => {
    if (range.length) select(from, ...range);
    else from._editor.commands.selectAll();
    const { view } = from._editor;
    const { dom, text } = view.serializeForClipboard(view.state.selection.content());
    return [dom.innerHTML, text];
  };
  assert.equal(said(await pasted({}, ...copied())), null);
  const whole = await pasted(BARE, ...copied());
  assert.deepEqual([solid(lines(whole)), said(whole)], ["ZqHeiTittelKroppa_b()MerInni", null]);
  // The title stands in the copy's own stamp alone, and not in the text of its HTML.
  const one = await mount({}, blocks.slice(0, 2));
  one._editor.commands.selectAll();
  const { dom, text } = one._editor.view.serializeForClipboard(one._editor.state.selection.content());
  assert.equal(dom.textContent.includes("Tittel"), false);
  const titled = await pasted(BARE, dom.innerHTML, text);
  assert.deepEqual([solid(lines(titled)), said(titled)], ["ZqHeiTittelKropp", null]);
  const code = await mount({}, blocks.slice(2, 3));
  code._editor.commands.selectAll();
  const of = code._editor.view.serializeForClipboard(code._editor.state.selection.content());
  const lands = await pasted(BARE, of.dom.innerHTML, of.text);
  assert.deepEqual([solid(lines(lands)), said(lands)?.textContent], ["Zqa_b()", undefined], "the name of a code block's language is no text of its");
  let body = 0;
  doc(from).descendants((node, pos) => { if (node.text === "Kropp") body = pos; });
  assert.equal(said(await pasted(BARE, ...copied(body + 1, body + 4))), null, "words from inside a callout come without its title");
});

// ── everyday pastes ──────────────────────────────────────────────────────────
const word = (inner) => `<html xmlns:o="urn:o"><head><title>Doc</title><style>p.MsoNormal {margin:0}</style></head><body lang=NO-BOK><!--StartFragment-->${inner}<!--EndFragment--></body></html>`;
const bullet = (sign, text) => `<p class=MsoListParagraph style='mso-list:l0 level1 lfo1'><![if !supportLists]><span style='mso-list:Ignore'>${sign}<span style='font:7.0pt "Times New Roman"'>&nbsp;&nbsp; </span></span><![endif]>${text}<o:p></o:p></p>`;
const EVERYDAY = {
  "a line": ["", "Hei på deg. 🎉"], "two paragraphs": ["", "Hei – der\r\n\r\nHa det"], "a quoted mail": ["", "> Hei du\n> Takk\n\nHilsen Kari"], "a phone number": ["", "+47 123 45 678"], "an address": ["", "https://example.com/a?x=1&y=2"], "a recipe": ["", "Pannekaker\n\n- 3 egg\n- 1/2 ts salt\n\nStek."], "a checklist": ["", "- [ ] Melk\n- [x] Brød"], "code": ["", "```js\nconst a_b = 1 * 2;\n```"],
  "a table": ["", "| Navn | By |\n| --- | --- |\n| Kari | Oslo |"], Word: [word("<p class=MsoNormal>Hei <b>på</b> deg.<o:p></o:p></p>"), "x"], "a list from Word": [word(bullet("·", "Melk") + bullet("·", "Brød")), "x"], "soft hyphens": ["<p>sam&shy;arbeid&nbsp;og e\u0301n</p>", "x"],
  "Google Docs": [`<meta charset='utf-8'><b style="font-weight:normal;" id="docs-internal-guid-1"><p dir="ltr"><span>Hei</span></p><ul><li dir="ltr"><p dir="ltr"><span>Melk</span></p></li></ul></b>`, "x"], "a spreadsheet": [`<style><!--td {border: 0}--></style><table><tbody><tr><td>Navn</td><td>12,5</td></tr></tbody></table>`, "Navn\t12,5"],
  "a web page": [`<h2>Tittel</h2><p>Tekst med <a href="/a?b=1&amp;c=2" title="Les">lenke</a> og <code>kode_her</code>.<span style="display:none">skjult</span><span hidden>borte</span></p><script>x()</script>`, "x"], "a mail": [`<div dir="ltr"><div>Hei Kari,</div><div><br></div><div>Takk!</div></div>`, "x"],
};
for (const [name, [html, plain]] of Object.entries(EVERYDAY)) test(`nothing is said of ${name}, which lands whole`, async () => {
  for (const attributes of name === "a spreadsheet" ? [{}, field(), BARE] : [{}, field(), BARE, FULL]) {
    const canvas = await pasted(attributes, html, plain);
    assert.equal(said(canvas)?.textContent, undefined);
    assert.notEqual(all(canvas), "Zq");
    canvas.remove();
  }
});
// A paste that keeps everything is silent, also when it becomes a link, a picture or a block. `made`: what it became.
const linkHTML = (href, text = href) => `<meta charset='utf-8'><a href="${href}">${text}</a>`;
const OVER = { blocks: [paragraph("p-1", "Se kartet her")], at: [4, 10] };
const linkTo = (href) => (canvas) => { const found = []; doc(canvas).descendants((node) => { for (const mark of node.marks) if (mark.type.name === "link") found.push([node.text, mark.attrs.href]); }); assert.deepEqual(found, [["kartet", href]]); assert.equal(lines(canvas), "Se kartet her"); };
const holds = (type) => (canvas) => { let there = false; doc(canvas).descendants((node) => { there ||= node.type.name === type; }); assert.ok(there, type); };
const KEPT = {
  "an address from a page, over words": ["<meta charset='utf-8'><span>https://e.com/a</span>", "https://e.com/a", OVER, linkTo("https://e.com/a")],
  "an address from a mail, over words": ['<div dir="ltr"><div>https://e.com/a?b=1&amp;c=2</div></div>', "https://e.com/a?b=1&c=2", OVER, linkTo("https://e.com/a?b=1&c=2")],
  "a copied link that shows its address, over words": [linkHTML("https://e.com/a"), "https://e.com/a", OVER, linkTo("https://e.com/a")],
  "an address from the address bar, over words": ["", "https://e.com/", OVER, linkTo("https://e.com/")],
  "an e-mail address from a mail, over words": ["<span>kari@example.com</span>", "kari@example.com", OVER, linkTo("mailto:kari@example.com")],
  "the same address over the link it made": ["<span>https://e.com/a</span>", "https://e.com/a", { blocks: [{ id: "p-1", type: "paragraph", content: [{ type: "text", value: "Se " }, { type: "link", href: "https://e.com/a", children: words("kartet") }, { type: "text", value: " her" }] }], at: [4, 10] }, linkTo("https://e.com/a")],
  "an address in a line": [linkHTML("https://e.com/a"), "https://e.com/a", {}],
  "a link in a line": [`<p>Se ${linkHTML("https://e.com/a", "kartet")} her</p>`, "Se kartet her", {}],
  "an address that is code, where it can be read": ['<p>Se <code><a href="https://e.com/a">https://e.com/a</a></code></p>', "Se https://e.com/a", {}],
  "a picture in Markdown": ["", "![Kart over byen](https://e.com/k.png)", {}, holds("bpImage")],
  "a picture between texts, in Markdown": ["", "Slik:\n\n![Kart over byen](https://e.com/k.png)\n\nFerdig", {}, holds("bpImage")],
  "a picture without a text": ["", "- a\n\n![](https://e.com/k.png)", {}, holds("bpImage")],
  "a callout": ["", "> [!note] Husk dette\n> Ta med vann.", {}, holds("callout")],
  "a divider between texts": ["", "En\n\n---\n\nTo", {}],
  "a checklist": ["", "- [ ] Melk\n- [x] Egg", {}, holds("taskList")],
  "code": ["", "```js\nconst a_b = 1 * 2;\n```", {}, holds("bpCode")],
  "a table": ["", "| Navn | By |\n| :--- | ---: |\n| Kari | Oslo |", {}, holds("bpTable")],
  "numbered steps": ["", "1. Kok\n2. Hell", {}, holds("orderedList")],
};
for (const [name, [html, plain, options, made]] of Object.entries(KEPT)) test(`nothing is said when all of it is kept: ${name}`, async () => {
  const canvas = await pasted({}, html, plain, options);
  made?.(canvas);
  assert.equal(said(canvas)?.textContent, undefined, lines(canvas));
  canvas.remove();
});
// Every kind of block that Markdown has, beside every kind of formatting. What a block stores may stand in another order
// than it is written: a picture keeps its address before its text. An address that becomes a link is there twice.
const BESIDE = {
  "a picture": "![Kart over byen](https://e.com/k.png)", "two pictures": "![Kart](https://e.com/k.png)\n\n![By](https://e.com/b.png)", "a callout": "> [!note] Husk dette\n> Ta med vann", "code": "```js\nconst x = 1;\n```", "a diagram": "```mermaid caption=Kart%20her\ngraph TD\n```",
  "a table": "| Navn | By |\n| --- | --- |\n| Kari | Oslo |", "a checklist": "- [x] Egg\n- [ ] Melk", "an address first": "https://e.com/a/b er kartet", "an address in a line": "Se https://e.com/a/b her", "an address last": "Se https://e.com/a/b", "a mail address": "Skriv til kari@e.com",
};
const FORMATTING = [["**fet** tekst", true], ["Se *her*:", true], ["kj\u00f8r `npm start` n\u00e5", true], ["~~gammel~~ ny", true], ["- [x](https://e.com/x)", true], ["# Hei"], ["- a\n- b"], ["1. Kok\n2. Hell"], ["Se https://e.com/z"]];
for (const [name, block] of Object.entries(BESIDE)) test(`nothing but signs went, in Markdown with ${name} beside every kind of formatting`, async () => {
  for (const attributes of [{}, field({ styles: ["normal", "h1"], lists: ["bullet", "number"], marks: ["strong", "em", "code", "strikethrough"], of: ["code", "table", "image", "callout", "diagram"] })]) for (const [line, signs] of FORMATTING) for (const text of [`${block}\n\n${line}\n\n- a`, `# Hei\n\n${line}\n\n${block}`]) {
    const canvas = await pasted(attributes, "", text);
    assert.equal(said(canvas)?.textContent, signs && `${SIGNS} ${INSTEAD}`, `${text}: ${lines(canvas)}`);
    canvas.remove();
  }
});
test("a list shows the number of a line that came in from the edge", async () => {
  const cell = [{ id: "t", type: "table", rows: [[words("Zq"), words("B")]] }];
  for (const [blocks, at] of [[[paragraph("p-1", "Zq")], [3]], [[paragraph("p-1", "")], [1]], [cell, [6]]]) {
    for (const line of ["   1. Kok", "\t1. Kok", " 2. Kok", "   3) Kok"]) {
      const canvas = await pasted({}, "", line, { blocks, at });
      let start = null;
      doc(canvas).descendants((node) => { if (node.type.name === "orderedList") ({ start } = node.attrs); });
      assert.deepEqual([start, said(canvas)?.textContent], [Number(/\d/.exec(line)[0]), undefined], line);
    }
    const letter = await pasted({}, "", "   C. Hansen", { blocks, at });
    assert.equal(said(letter)?.textContent, `${SOME} ${INSTEAD}`, "it shows 3, and no C");
  }
});
test("an address that was refused, or that made no link of the words, is still told", async () => {
  const canvas = await pasted(BARE, "<span>https://e.com/a</span>", "https://e.com/a", OVER);
  const all = lines(canvas);
  assert.equal(said(canvas) !== null, !all.includes("https://e.com/a"), `${all}: ${said(canvas)?.textContent}`);
});
test("a page link with words of its own loses its signs, and no words", async () => {
  const canvas = await pasted({}, "", "- Rod\n\nSe [[Lamper|lampene]] her");
  assert.equal(said(canvas)?.textContent, `${SIGNS} ${INSTEAD}`, lines(canvas));
});
test("what is compared: characters in their order, spaces aside", () => {
  assert.equal(lost("a\u00a0\u200b b", "ab"), null);
  assert.equal(lost("e\u0301", "\u00e9"), null);
  assert.equal(lost("ab", "xaby"), null);
  assert.equal(lost("aaa", "aa"), "words");
  assert.equal(lost("ab", "bxa"), "words", "the same characters in another order are not the same text");
  assert.equal(lost("Sum3x1", "x1Sum3"), null, "but where there are no others, it was only moved");
  assert.equal(lost("*a*", "a"), "signs");
  assert.equal(lost("*a* b", "a"), "words");
  assert.equal(lost("\ud83c\udf89", ""), "words", "an emoji is no sign");
});
test("where it is looked for: the places the steps wrote, as they stand when the last of them is through", () => {
  const maps = (...ranges) => ranges.map((range) => new StepMap(range));
  assert.deepEqual(placesOf([]), []);
  assert.deepEqual(placesOf(maps([3, 0, 5])), [[3, 8]]);
  assert.deepEqual(placesOf(maps([3, 0, 5], [4, 2, 0])), [[3, 6]], "a rule took two signs away in it");
  assert.deepEqual(placesOf(maps([3, 0, 5], [1, 0, 2])), [[1, 3], [5, 10]], "something was put in before it");
  assert.deepEqual(placesOf(maps([3, 0, 5], [8, 0, 2])), [[3, 10]], "and right after it");
  assert.deepEqual(placesOf(maps([3, 0, 5, 9, 0, 1])), [[3, 8], [14, 15]], "one step that writes at two places");
});
test("what is read there: the letters in it, and the title of a block only when the block itself is new", async () => {
  const canvas = await mount({}, [{ id: "c", type: "callout", tone: "note", title: "Tittel", content: words("Kropp") }, paragraph("p", "Hale")]);
  const page = doc(canvas);
  let body = 0;
  page.descendants((node, pos) => { if (node.text === "Kropp") body = pos; });
  assert.equal(textIn(page, [[body + 1, body + 3]]), "ro");
  assert.equal(textIn(page, [[0, page.content.size]]), "TittelKroppHale");
  assert.equal(textIn(page, [[body + 4, body + 4]]), "");
});
test("words that are lost beside a link, or hidden text, with the same letters are told all the same", async () => {
  const canvas = await pasted(field({ marks: [] }), `<ul><li><b>Coat</b><blockquote>objtext</blockquote></li></ul><p><a href="https://example.com/objtextHat">Hat</a></p>`, "");
  assert.equal(said(canvas)?.textContent, SOME);
});
test("a link whose address the field does not take is told; one in a field without links is not", async () => {
  const html = '<p><a href="gopher://example.com/a">Hat</a> and <a href="https://example.com/b">Coat</a></p>';
  assert.equal(said(await pasted(field(), html, "Hat and Coat"))?.textContent, "The address of a link was left out.");
  assert.equal(said(await pasted(BARE, html, "Hat and Coat")), null);
  assert.equal(said(await pasted(field(), '<p><a href="#top">Hat</a> <a href="/b">Coat</a> <a href="javascript:void(0)">Boots</a> <a href="x-apple-data-detectors://0">i dag</a></p>', "x")), null);
});
const linkOver = (href, text) => pasted({}, `<a href="${href}">${text}</a>`, text, OVER);
test("a link pasted over words: one address may be written in more than one way, and another address is told", async () => {
  for (const [href, text] of [["https://e.com/", "https://e.com"], ["https://e.com", "https://e.com/"], ["http://e.com/a", "https://e.com/a"], ["https://e.com/a/", "https://e.com/a"], ["https://E.com/a", "https://e.com/a"],
    ["https://e.com/bokm%C3%A5l", "https://e.com/bokm\u00e5l"], ["https://e.com/a", "e.com/a"], ["https://e.com/bokm%C3%A5l", "e.com/bokm\u00e5l"], ["mailto:kari@e.com", "kari@e.com"]]) {
    const canvas = await linkOver(href, text);
    assert.equal(lines(canvas), "Se kartet her", href);
    assert.equal(said(canvas)?.textContent, undefined, `${href} as ${text}`);
    canvas.remove();
  }
  for (const [href, text] of [["https://e.com/?utm=1", "https://e.com"], ["https://e.com/b", "https://e.com/a"], ["https://e.com/a#del", "https://e.com/a"]]) {
    const canvas = await linkOver(href, text);
    assert.equal(lines(canvas), "Se kartet her", href);
    assert.equal(said(canvas)?.textContent, "The address of a link was left out.", `${href} as ${text}`);
    canvas.remove();
  }
  assert.notEqual(leadsTo("/b"), leadsTo("https://b"), "an address on the page's own site is one of its own");
});
test("an address that was left out is told, also when it stands elsewhere in the paper", async () => {
  const there = [{ id: "p-0", type: "paragraph", content: [{ type: "link", href: "gopher://e.com/a", children: words("Hatt") }] }, paragraph("p-1", "Zq")];
  const canvas = await pasted(field(), '<p><a href="gopher://e.com/a">Hat</a></p>', "Hat", { blocks: there, at: [doc(await mount(field(), there)).content.size - 1] });
  assert.match(lines(canvas), /ZqHat$/);
  assert.equal(said(canvas)?.textContent, "The address of a link was left out.");
});
test("pasted over the same words, or over others, nothing is missing", async () => {
  for (const [at, html] of [[[1, 6], "<p>Alpha</p>"], [[1, 14], "<p>Hat</p>"], [[3, 5], "<b>phph</b>"]]) {
    const canvas = await pasted(field(), html, "x", { blocks: [paragraph("p-1", "Alpha"), paragraph("p-2", "Beta")], at });
    assert.equal(said(canvas), null, html);
    canvas.remove();
  }
});

// ── the rest of the page is not the paste ────────────────────────────────────
const HEAD = "M\u00f8te i prosjektgruppen\n\nTil stede: Kari, Ola, Per, Anne og Siri\n\nReferat fra forrige m\u00f8te ble godkjent uten merknader.\n\nSaker: \u00f8konomi, framdrift, bemanning, lokaler og neste milep\u00e6l i prosjektet, med frist og ansvarlig for hver sak. Alle som var til stede, fikk ordet i tur og orden, og ingen hadde innvendinger.\n\n";
const note = (rest) => `${HEAD}${rest}`;
const html = (text) => text.split("\n\n").map((line) => `<p>${line}</p>`).join("");
const paper = (text) => text.split("\n\n").map((line, i) => paragraph(`p-${i}`, line));
test("nothing is said of a note from the same template as one that stands there, wherever it goes in", async () => {
  const [old, now] = [note("Vi ble ferdige i tide."), note("Leveransen ble utsatt en uke.")];
  assert.ok(solid(HEAD).length > 200);
  const size = doc(await mount({}, paper(old))).content.size;
  for (const at of [[1], [8], [size - 1], [Math.floor(size / 2)], [1, size - 1], [8, 60]]) for (const attributes of [{}, field(), BARE]) for (const [rich, plain] of [["", now], [html(now), now], ["", old], [html(old), old]]) {
    const canvas = await pasted(attributes, rich, plain, { blocks: paper(old), at });
    assert.ok(solid(lines(canvas)).length >= solid(plain).length);
    assert.equal(said(canvas)?.textContent, undefined, `${at}: ${rich ? "HTML" : "text"}`);
    canvas.remove();
  }
  const many = await pasted({}, "", "a".repeat(5000), { blocks: [paragraph("p-1", "a".repeat(5000))], at: [2500] });
  assert.equal(said(many), null);
});
test("a line that is lost is told, though the very same line stands right beside", async () => {
  const lose = (rest) => `${html(HEAD.trim())}<ul><li><b>Coat</b><blockquote>${rest}</blockquote></li></ul>`;
  const blocks = [...paper(HEAD.trim()), { id: "l-1", type: "list", ordered: false, items: [words("Coat"), words("Boots")] }, paragraph("p-9", "Boots")];
  const size = doc(await mount(field({ marks: [] }), blocks)).content.size;
  for (const at of [[1], [size - 1]]) {
    const canvas = await pasted(field({ marks: [] }), lose("Boots"), "", { blocks, at });
    assert.equal(said(canvas)?.textContent, SOME, `${at}`);
    canvas.remove();
  }
});

// ── [[Title]], which becomes a link to its page a moment after the paste ─────
const PAGE = { title: "Plan", id: "n-plan", type: "paper" };
const LINKS = field({ marks: [], annotations: [{ name: "link" }, { name: "internalLink" }] });
const pageLinks = (canvas) => { let found = 0; doc(canvas).descendants((node) => { found += node.marks.filter((mark) => mark.attrs.docId === "n-plan").length; }); return found; };
async function withPages(attributes, blocks, source = async (query) => [PAGE].filter(({ title }) => title.toLowerCase() === query.toLowerCase())) {
  const canvas = await mount(attributes, blocks ?? [paragraph("p-1", "Zq")]);
  canvas.wikilinkSource = source;
  select(canvas, 3);
  return canvas;
}
const shiftPaste = (canvas, rich, plain) => {
  const { input } = canvas._editor.view;
  Object.assign(input, { shiftKey: true, lastKeyCode: 86 });
  paste(canvas, rich, plain);
  Object.assign(input, { shiftKey: false });
};
test("the notice stands when a page link lands, and what it says still gives the text back, once", async () => {
  for (const [attributes, rich, plain, tells] of [[{}, "", "- *Rod* og [[Plan]]", SIGNS], [{}, "", "2024. A year [[plan|planen]]", NUMBER], [LINKS, "<p>[[Plan]]</p><ul><li><b>Coat</b><blockquote>Boots</blockquote></li></ul>", "[[Plan]]\n\nCoat\n\nBoots", SOME]]) {
    const canvas = await withPages(attributes);
    const before = doc(canvas);
    paste(canvas, rich, plain);
    await tick(2);
    await tick(20);
    assert.equal(pageLinks(canvas), 1, plain);
    assert.equal(said(canvas)?.textContent, `${tells} ${INSTEAD}`, plain);
    assert.equal(canvas.querySelector("[data-bp-paste-status]").textContent, said(canvas).textContent);
    canvas.undo();
    assert.equal(pageLinks(canvas), 0, "the first gives back the brackets, as it always did");
    assert.ok(lines(canvas).includes("[[") && !doc(canvas).eq(before), "and the paste stands there for all to see");
    canvas.undo();
    assert.ok(doc(canvas).eq(before), "the second gives back the page");
    shiftPaste(canvas, rich, plain);
    await tick(20);
    assert.equal(pageLinks(canvas), 1);
    assert.equal(solid(lines(canvas)), solid(`Zq${plain}`).replace(/\[\[Plan\]\]/, "Plan").replace("[[plan|planen]]", "planen"), "all of it, once");
    assert.equal(said(canvas), null);
    canvas.remove();
  }
});
test("a page link by itself is not told of, however fast its page is found, and neither is one with no page", async () => {
  for (const source of [undefined, () => [PAGE], async () => [], () => null, () => Promise.reject(new Error("no"))]) for (const [rich, plain] of [["", "se [[Plan]] her"], ["<p>se [[Plan]] her</p>", "se [[Plan]] her"], ["", "- a [[Plan]]"], ["", "- a [[Plan|planen]]"]]) {
    const canvas = await withPages({}, undefined, source);
    paste(canvas, rich, plain);
    await tick(20);
    assert.equal(said(canvas)?.textContent, undefined, `${plain}: ${lines(canvas)}`);
    canvas.remove();
  }
});
test("pasted with Shift, [[Title]] becomes a link as before, and everything else stands as it is written", async () => {
  const canvas = await withPages({});
  shiftPaste(canvas, "<p><b>x</b></p>", "se [[Plan]], [[Ingen]] og *a* __b__ https://e.com/a");
  await tick(20);
  assert.equal(lines(canvas), "Zqse Plan, [[Ingen]] og *a* __b__ https://e.com/a");
  assert.equal(pageLinks(canvas), 1);
  assert.deepEqual([said(canvas), JSON.stringify(doc(canvas).toJSON()).includes('"link"')], [null, false]);
  const off = await withPages({ "typing-rules": "off" });
  shiftPaste(off, "", "se [[Plan]]");
  await tick(20);
  assert.equal(lines(off), "Zqse [[Plan]]", "but where the typing rules are off");
});
test("a picture that is stored, or a save, does not take the notice away; undo does", async () => {
  const canvas = await pasted({}, "", "a == b and c == d");
  canvas._editor.view.dispatch(canvas._editor.state.tr.insertText("!", 1).setMeta("addToHistory", false));
  assert.ok(said(canvas));
  canvas.undo();
  assert.equal(said(canvas), null);
});
test("beside a selected block, undo gives back the page as it was", async () => {
  const canvas = await mount({}, [{ id: "d-1", type: "divider" }, paragraph("p-1", "Zq")]);
  canvas._editor.commands.setNodeSelection(0);
  const before = doc(canvas);
  paste(canvas, "", "a == b and c == d");
  await tick(2);
  assert.equal(said(canvas)?.textContent, `${SIGNS} ${INSTEAD}`);
  canvas.undo();
  assert.ok(doc(canvas).eq(before));
});
test("the editor keeps no list of steps when the paste is through", async () => {
  const canvas = await pasted({}, "", "Hat");
  type(canvas, "x");
  assert.equal(canvas._editor.state.bpPasteSteps$, null);
});

test("pasted over the very text that it becomes, what is lost is told as it is, and what is not lost is not", async () => {
  const over = (text) => ({ blocks: [paragraph("p-1", text)], at: [1, text.length + 1] });
  assert.equal(said(await pasted({}, "", "a *b* c d == e == f", over("a b c d e f")))?.textContent, `${SIGNS} ${INSTEAD}`);
  assert.equal(said(await pasted(field({ marks: [] }), LOSES, "", over("Coat")))?.textContent, SOME);
  assert.equal(said(await pasted(BARE, "", "https://e.com/a", over("https://e.com/a")))?.textContent, undefined, "a field without links refuses the link, and the words stand there");
  assert.match(said(await pasted(BARE, "", "https://e.com/a", over("https://e.com/b")))?.textContent ?? "", /^Nothing was pasted\./);
});

// ── undo ─────────────────────────────────────────────────────────────────────
for (const [name, html, plain] of [["one line", "", "my_file_name.txt and __init__.py"], ["Markdown", "", "- Rod\n\nC:\\new\\test"], ["HTML", LOSES, "Coat\nBoots"], ["a paste that keeps everything", "", "Hat"]]) test(`one undo takes back the paste, and not what was typed right before it: ${name}`, async () => {
  for (const attributes of [{}, field()]) for (const [blocks, at] of [[[paragraph("p-1", "Alfa")], [3]], [[paragraph("p-1", "Alfa beta"), paragraph("p-2", "Gamma")], [3, 14]]]) {
    const canvas = await mount(attributes, blocks);
    select(canvas, ...at);
    type(canvas, "x");
    const before = doc(canvas);
    paste(canvas, html, plain);
    await tick(2);
    if (!doc(canvas).eq(before)) for (const step of ["first", "second"]) { // unless it was refused
      canvas.undo();
      assert.ok(doc(canvas).eq(before), `${step}: ${lines(canvas)}`);
      canvas.redo();
      assert.ok(!doc(canvas).eq(before), step);
    }
    canvas.remove();
  }
});
test("undo takes back what was pasted, and leaves what somebody else has written since", async () => {
  const canvas = await pasted({}, "", "- Rod\n\nmy_file_name.txt", { blocks: [paragraph("p-1", "Alfa"), paragraph("p-2", "Beta")] });
  const stored = structuredClone(canvas.recoverySnapshot().blocks);
  stored.push(paragraph("p-3", "Theirs"));
  await tick(400); // the save is through
  for (const blocks of [stored.slice(0, -1), stored]) { // our own save comes back first
    canvas.applyServerBlocks(blocks);
    await tick(5);
  }
  assert.ok(said(canvas), "their change does not take the notice away");
  canvas.undo();
  assert.equal(solid(lines(canvas)), "AlfaBetaTheirs");
});

// ── the notice itself ────────────────────────────────────────────────────────
test("it comes when the paste is through, takes no caret, and goes when the person writes on", async () => {
  const canvas = await mount({}, [paragraph("p-1", "Zq")]);
  canvas._editor.view.focus();
  select(canvas, 3);
  const active = window.document.activeElement;
  paste(canvas, "", "a == b and c == d");
  await tick(2);
  assert.equal(said(canvas).textContent, `${SIGNS} ${INSTEAD}`);
  assert.equal(window.document.activeElement, active);
  canvas._editor.view.dispatch(canvas._editor.state.tr.setMeta("addToHistory", false));
  assert.ok(said(canvas), "nothing was written");
  type(canvas, "x");
  assert.equal(said(canvas), null);
});
test("a notice about signs goes by itself, one about words or a number stays", async () => {
  const { setTimeout: real } = globalThis;
  const later = [];
  globalThis.setTimeout = (run, ms) => (ms > 5000 ? later.push(run) : real(run, ms));
  try {
    const signs = await pasted({}, "", "a == b and c == d");
    assert.equal(later.length, 1);
    said(signs).focus();
    later.shift()();
    assert.ok(said(signs), "not while somebody is at it");
    said(signs).blur();
    later.shift()();
    assert.equal(said(signs), null);
    await pasted(field({ marks: [] }), LOSES, "Coat Boots");
    await pasted({}, "", "2024. A *good* year");
    assert.equal(later.length, 0);
  } finally { globalThis.setTimeout = real; }
});
test("one thing is said, once, also when a rule of the page refuses", async () => {
  const canvas = await mount(field({ styles: ["h2"], of: ["table"] }), [{ id: "t-1", type: "table", rows: [[words("A"), words("B")]] }]);
  const shown = [];
  const show = canvas._showHTMLPasteNotice;
  canvas._showHTMLPasteNotice = function (message) { shown.push(message); return show.call(this, message); };
  select(canvas, 4);
  paste(canvas, "", "- [x] Coat");
  await tick(2);
  assert.equal(shown.length, 1, shown.join(" | "));
  assert.match(shown[0], /^Nothing was pasted\./);
});
test("what an earlier paste said goes with the next", async () => {
  const refused = await pasted({}, "<table><tr><td><ul><li>Hat</li></ul></td></tr></table>", "Hat");
  assert.match(said(refused).textContent, /Nothing was pasted\./);
  paste(refused, "", "Hat");
  await Promise.resolve();
  assert.equal(said(refused), null);
  const canvas = await pasted({}, "", "a == b and c == d");
  assert.ok(said(canvas));
  paste(canvas, "", "Hat");
  await tick(2);
  assert.equal(said(canvas), null);
});
test("the keys it names are the browser's own", () => {
  const nav = (platform, vendor) => ({ platform, vendor });
  assert.equal(plainPasteKeys(nav("MacIntel", "Apple Computer, Inc.")), "\u2325\u21e7\u2318V", "Safari");
  assert.equal(plainPasteKeys(nav("MacIntel", "Google Inc.")), "\u2318\u21e7V", "Chrome");
  assert.equal(plainPasteKeys(nav("MacIntel", "")), "\u2318\u21e7V", "Firefox");
  assert.equal(plainPasteKeys(nav("Win32", "Google Inc.")), "Ctrl+Shift+V");
  assert.equal(plainPasteKeys({}), "Ctrl+Shift+V");
});
test("every text it has stands in Norwegian too", async () => {
  const strings = readFileSync(new URL("../../../../priv/portable_doc/goldens/i18n/paper-canvas.nb-NO.json", import.meta.url), "utf8");
  window.document.body.setAttribute("data-strings", strings); // a canvas reads them when it mounts
  try {
    const nb = JSON.parse(strings);
    const instead = nb["To paste it as plain text: undo the paste, then %{keys}."].replace("%{keys}", "Ctrl+Skift+V");
    for (const [attributes, rich, plain, wants] of [[{}, "", "a == b and c == d", `${nb[SIGNS]} ${instead}`], [{}, "", "2024. A year", `${nb[NUMBER]} ${instead}`], [{}, "", "2024. A *good* year", `${nb[BOTH]} ${instead}`],
      [field({ marks: [] }), LOSES, "", nb[SOME]], [field(), '<a href="gopher://e.com">Hat</a>', "Hat", nb["The address of a link was left out."]]]) {
      const canvas = await pasted(attributes, rich, plain);
      assert.equal(said(canvas)?.textContent, wants);
      canvas.remove();
    }
    const held = nb["Nothing was pasted. This clipboard content cannot be represented here. Copy text or an image file to paste."];
    assert.ok(held && !/paste/i.test(held));
    const table = [{ id: "t-1", type: "table", rows: [[words("A"), words("B")]] }];
    assert.equal(said(await pasted(field({ styles: ["h2"], of: ["table"] }), "", "- [x] Coat", { blocks: table, at: [4] }))?.textContent, held);
    assert.equal(said(await pasted({}, "<div><hidden-thing></hidden-thing></div>", ""))?.textContent, held, "a clipboard with nothing to show");
  } finally {
    window.document.body.removeAttribute("data-strings");
    loadStringsFrom(null);
  }
});
test("it is read aloud from an area that stood there, empty, before", async () => {
  const canvas = await mount({}, [paragraph("p-1", "Zq")]);
  const status = canvas.querySelector('[data-bp-paste-status][aria-live="polite"]');
  assert.equal(status.textContent, "");
  select(canvas, 3);
  paste(canvas, "", "a == b and c == d");
  await tick(2);
  assert.equal(canvas.querySelector("[data-bp-paste-status]"), status);
  assert.equal(status.textContent, said(canvas).textContent);
  type(canvas, "x");
  assert.equal(status.textContent, "");
  assert.equal(canvas.querySelectorAll('[role="status"], [aria-live]').length, 1, "and once");
  assert.equal(canvas.querySelector('[role="status"]'), null, "empty, it is not in the way of others that are looked for by that role");
});
test("the paste's own scroll leaves it, the person's takes it away", async () => {
  const canvas = await pasted({}, "", "a == b and c == d");
  window.document.dispatchEvent(new window.Event("scroll"));
  assert.ok(said(canvas), "the page scrolls to what was pasted");
  await tick(60);
  assert.ok(said(canvas));
  window.document.dispatchEvent(new window.Event("scroll"));
  assert.equal(said(canvas), null);
});
test("a clipboard that gives nothing at first says nothing, and what comes in the second try counts", async () => {
  const canvas = await mount(field({ marks: [] }), [paragraph("p-1", "Zq")]);
  select(canvas, 3);
  const { view } = canvas._editor;
  paste(canvas, "", "");
  await tick(2);
  assert.equal(said(canvas), null);
  view.pasteHTML("<p>Hat</p>", new window.Event("paste"));
  await tick(2);
  assert.deepEqual([solid(lines(canvas)), said(canvas)], ["ZqHat", null]);
});
function drop(canvas, html, plain, at = { pos: 3, inside: 0 }) {
  const event = new window.Event("drop", { bubbles: true, cancelable: true });
  Object.assign(event, { clientX: 1, clientY: 1, dataTransfer: { types: ["text/html", "text/plain"], files: [], getData: (kind) => (/html/i.test(kind) ? html : plain) } });
  canvas._editor.view.posAtCoords = () => at;
  canvas._editor.view.dom.dispatchEvent(event);
}
test("text that is dropped is told of too, and what it left out is not said of the next paste", async () => {
  const canvas = await mount(field({ marks: [] }), [paragraph("p-1", "Zq"), paragraph("p-2", "End")]);
  select(canvas, 1);
  drop(canvas, `${LOSES}<img src="/x.png">`, "Coat Boots");
  await tick(2);
  assert.match(lines(canvas), /Coat/);
  assert.match(said(canvas).textContent, /^Some of the text was left out\. Left out: an image\./);
  assert.ok(!said(canvas).textContent.includes(INSTEAD), "it is not on the clipboard");
  select(canvas, doc(canvas).content.size - 1);
  paste(canvas, "", "2024. A year");
  await tick(2);
  assert.equal(said(canvas)?.textContent, `${SOME} ${INSTEAD}`);
  canvas._clearHTMLPasteNotice();
  drop(canvas, "", "Hat", null);
  await tick(2);
  assert.equal(said(canvas), null, "beside the page, nothing was dropped");
});
test("what was left out when no paste followed is not said of a later one", async () => {
  const canvas = await mount({}, [paragraph("p-1", "Zq")]);
  leftOut(canvas, ["an image"]);
  await tick(2);
  select(canvas, 3);
  paste(canvas, "", "2024. A year");
  await tick(2);
  assert.equal(said(canvas)?.textContent, `${NUMBER} ${INSTEAD}`);
});
test("a paste in a box inside a block is not about the page's text", async () => {
  const canvas = await mount({}, [paragraph("p-1", "Zq"), { id: "k-1", type: "code", value: "npm" }, { id: "c-1", type: "callout", tone: "note", title: "T", content: words("Body") }, { id: "d-1", type: "diagram", source: "graph TD" }, { id: "s-1", type: "section", title: "Part", blocks: [paragraph("p-2", "In")] }]);
  const boxes = [...canvas.querySelectorAll("input, textarea")];
  assert.ok(boxes.length >= 4);
  for (const box of boxes) {
    const event = new window.Event("paste", { bubbles: true, cancelable: true });
    Object.defineProperty(event, "clipboardData", { value: { types: ["text/plain"], files: [], getData: (kind) => (kind === "text/plain" ? "my_file_name" : "") } });
    box.dispatchEvent(event);
    await tick(2);
    assert.equal(said(canvas), null, box.className);
  }
});

// ── the HTML that is read once for all (readHTML) ────────────────────────────
// Two pastes in one go, with nothing in between: what was read for the first is still there when the second comes.
const COAT = "<p>Coat</p>";
const twoPastes = async (first, second) => {
  const canvas = await mount(field({ marks: [] }), [paragraph("p-1", "Zq")]);
  select(canvas, 3);
  first(canvas);
  second(canvas);
  await tick(2);
  return said(canvas)?.textContent ?? null;
};
const pastesHTML = (value) => (canvas) => paste(canvas, value, "x");
const isStopped = (value) => (canvas) => {
  const event = new window.Event("paste", { bubbles: true, cancelable: true });
  const files = [{ type: "image/png" }, { type: "image/png" }];
  Object.defineProperty(event, "clipboardData", { value: { types: ["text/html", "Files"], files, getData: (kind) => (kind === "text/html" ? value : "") } });
  canvas._editor.view.dom.dispatchEvent(event);
  assert.match(said(canvas)?.textContent ?? "", /^Nothing was pasted\./);
};
test("a notice is about its own paste's HTML, and not the one before", async () => {
  assert.match(await twoPastes(pastesHTML(LOSES), pastesHTML(LOSES)), /^Some of the text was left out\./, "the same twice");
  assert.match(await twoPastes(pastesHTML(COAT), pastesHTML(LOSES)), /^Some of the text was left out\./, "the second loses");
  assert.equal(await twoPastes(pastesHTML(LOSES), pastesHTML(COAT)), null, "only the first lost");
});
test("a notice about a paste without HTML is not about the HTML before it", async () => {
  assert.equal(await twoPastes(pastesHTML(LOSES), (canvas) => paste(canvas, "", "Coat")), null);
  assert.match(await twoPastes(pastesHTML(COAT), (canvas) => paste(canvas, "", "2024. A year")), /^Some of the text was left out\./);
});
test("a paste that was stopped leaves nothing for the next one to be told by", async () => {
  assert.equal(await twoPastes(isStopped(LOSES), pastesHTML(COAT)), null);
  assert.match(await twoPastes(isStopped(COAT), pastesHTML(LOSES)), /^Some of the text was left out\./);
  assert.match(await twoPastes(pastesHTML(COAT), isStopped(LOSES)), /^Nothing was pasted\./);
});
test("what is hidden is not told, however it is hidden, and is taken out of nobody else's reading", async () => {
  for (const hidden of ["<noscript>Boots</noscript>", "<object>Boots</object>", "<script>Boots</script>", "<style>Boots</style>", "<template>Boots</template>", "<svg><title>Boots</title></svg>", "<span hidden>Boots</span>", "<SPAN HIDDEN>Boots</SPAN>",
    ...["display:none", "display: none", "DISPLAY:NONE", "mso-list:Ignore", "mso-list: Ignore", "mso-hide:all"].map((style) => `<span style="${style}">Boots</span>`)]) {
    const canvas = await mount(field(), [paragraph("p-1", "Zq")]);
    select(canvas, 3);
    const value = `<p>Coat</p>${hidden}<p>Hat</p>`;
    paste(canvas, value, "x");
    assert.equal(canvas._paste.came, "CoatHat", hidden);
    assert.equal(readHTML(value).innerHTML, new window.DOMParser().parseFromString(value, "text/html").body.innerHTML, `${hidden}: as it came`);
    await tick(2);
    assert.equal(said(canvas), null, hidden);
  }
  const read = readHTML(COAT);
  assert.equal(readHTML(COAT), read, "read once");
  await tick(1);
  assert.notEqual(readHTML(COAT), read, "kept no longer than the paste");
  assert.equal(readHTML(LOSES).textContent, "CoatBoots", "never another's");
});

await run(cases);
