// The commonest pastes from a paper into a field, beside what main did with them before the page's own table decided
// (paste-shown.js): never worse. PASTE_MAIN=write writes down what THIS source does; run it on main's source.
// Run: node src/canvas/__paste_like_main_mounted.test.mjs
import assert from "node:assert/strict";
import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { mount, paragraph, paste, select, tick, words } from "./__mounted_canvas.mjs";

const FILE = new URL("../../../../test/support/fixtures/paper-editor/paste-main.json", import.meta.url);
const field = (over) => ({ "data-vocabulary": JSON.stringify({ styles: ["normal", "h2"], lists: ["bullet"], marks: ["strong", "em"], annotations: [{ name: "link" }], of: [], ...over }) });
const FIELDS = {
  bare: field({ styles: ["normal"], lists: [], marks: [], annotations: [] }), field: field(),
  heads: field({ styles: ["h2"], lists: [], marks: [], annotations: [] }), bullets: field({ styles: [], lists: ["bullet"], marks: [], annotations: [] }),
  full: field({ styles: ["normal", "h1", "h2", "blockquote"], lists: ["bullet", "number"], marks: ["strong", "em", "code", "strikethrough"], of: ["code", "table"] }),
};
const ONE = "Alfa beta gamma";
const TWO = "Delta epsilon";
const [A, B] = [paragraph("a", ONE), paragraph("b", TWO)];
const FROM = {
  paragraph: [A, B], heading: [{ id: "h", type: "heading", level: 2, text: ONE }, B], blockquote: [{ id: "q", type: "blockquote", content: words(ONE), cite: "Ibsen" }, B],
  pullquote: [{ id: "q", type: "pullquote", content: words(ONE), cite: "Ibsen" }, B], ingress: [{ id: "i", type: "ingress", content: words(ONE) }, B],
  callout: [{ id: "c", type: "callout", tone: "info", title: "Husk", content: words(ONE) }, B],
  list: [{ id: "l", type: "list", ordered: false, items: [words(ONE), words(TWO)] }], tasks: [{ id: "l", type: "list", ordered: false, task: true, items: [{ content: words(ONE), checked: false }, { content: words(TWO), checked: true }] }],
  "list in a list": [{ id: "l", type: "list", ordered: false, items: [{ content: words("Over"), children: [{ type: "list", ordered: false, items: [words(ONE), words(TWO)] }] }] }],
  table: [{ id: "t", type: "table", head: [words("Hode"), words("Pris")], rows: [[words(ONE), words(TWO)]] }], section: [{ id: "s", type: "section", title: "Del", blocks: [A, B] }],
  "table in a section": [{ id: "s", type: "section", title: "Del", blocks: [{ id: "t", type: "table", head: [words("Hode"), words("Pris")], rows: [[words(ONE), words(TWO)]] }] }],
  toggle: [{ id: "e", type: "expandable", summary: "Mer", blocks: [A, B] }], steps: [{ id: "s", type: "steps", steps: [{ title: "Steg", blocks: [A, B] }] }], tabs: [{ id: "s", type: "tabs", tabs: [{ label: "Fane", blocks: [A, B] }] }],
  "table in a step": [{ id: "s", type: "steps", steps: [{ title: "Steg", blocks: [{ id: "t", type: "table", head: [words("Hode"), words("Pris")], rows: [[words(ONE), words(TWO)]] }] }] }],
};
const TO = {
  text: [["bare", "field", "full"], paragraph("p", "Foran ETTER")], heading: [["field", "heads", "full"], { id: "h", type: "heading", level: 2, text: "Foran ETTER" }],
  item: [["field", "bullets", "full"], { id: "l", type: "list", ordered: false, items: [words("Foran ETTER"), words("Neste")] }], quote: [["full"], { id: "q", type: "pullquote", content: words("Foran ETTER") }],
};
const HOW = { "one word": ["beta", "beta"], "part of a line": ["Alfa", "beta"], "one line": ["Alfa", "gamma"], "two lines": ["Alfa", "epsilon"], "from the middle of one into the next": ["gamma", "Delta"] };

const place = (canvas, word, end) => {
  let at = null;
  canvas._editor.state.doc.descendants((node, pos) => { const i = node.text?.indexOf(word) ?? -1; if (at === null && i >= 0) at = pos + i + (end ? word.length : 0); });
  return at;
};
const now = {};
for (const [source, blocks] of Object.entries(FROM)) for (const [how, [first, last]] of Object.entries(HOW)) {
  const from = await mount({}, blocks);
  select(from, place(from, first), place(from, last, true));
  const { dom, text } = from._editor.view.serializeForClipboard(from._editor.state.selection.content());
  from.remove();
  for (const [target, [fields, block]] of Object.entries(TO)) for (const name of fields) {
    const canvas = await mount(FIELDS[name], [block]);
    select(canvas, place(canvas, "ETTER"));
    paste(canvas, dom.innerHTML, text);
    await tick(3);
    const { doc } = canvas._editor.state;
    const told = canvas.querySelector("[data-bp-paste-notice], [data-bp-text-boundary]") ? " (told)" : "";
    now[`${how}: ${source} > ${target}, ${name}`] = doc.textBetween(0, doc.content.size, " / ") + told;
    canvas.remove();
  }
}
if (process.env.PASTE_MAIN === "write") {
  writeFileSync(FILE, `${JSON.stringify(now, null, 1)}\n`);
  process.exit(0);
}
assert.ok(existsSync(FILE), "main's answers are written down");
const main = JSON.parse(readFileSync(FILE, "utf8"));
assert.deepEqual(Object.keys(now), Object.keys(main));
assert.ok(Object.keys(main).length > 700);
const PLACE = new Set(["Foran", "ETTER", "Neste"]);
const landed = (answer) => (answer.replace(" (told)", "").match(/\p{L}+/gu) ?? []).filter((word) => !PLACE.has(word)).sort();
const holdsAll = (some, all) => { const left = [...all]; return some.every((word) => { const i = left.indexOf(word); return i >= 0 && left.splice(i, 1); }); };
const worse = [];
for (const [name, was] of Object.entries(main)) {
  const is = now[name];
  if (is === was) continue;
  if (!holdsAll(landed(was), landed(is))) worse.push(`${name}: fewer words. ${was} -> ${is}`);
  else if (is.split(" / ").length > was.split(" / ").length && landed(is).length === landed(was).length) worse.push(`${name}: more lines. ${was} -> ${is}`);
  else if (was.includes("(told)") && !is.includes("(told)") && landed(is).length === landed(was).length) worse.push(`${name}: not told. ${was} -> ${is}`);
}
// One word, or a part of a line, stands in the sentence it was pasted in, whatever main did.
for (const [name, is] of Object.entries(now)) if (/^(one word|part of a line): /.test(name) && !/^Foran (beta|Alfa beta)ETTER/.test(is)) worse.push(`${name}: not in the sentence. ${is}`);
assert.deepEqual(worse.slice(0, 25), [], `${worse.length} worse`);
console.log(`${Object.keys(main).length} pastes, none worse than main's`);
process.exit(0);
