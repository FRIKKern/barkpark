// A copy that begins or ends anywhere in a list in a list in a list, pasted in a field: every word of it lands, in order.
// Run: node src/canvas/__paste_list_depth_mounted.test.mjs
import assert from "node:assert/strict";
import { mount, paragraph, paste, run, select, tick, words } from "./__mounted_canvas.mjs";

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

// Every stretch from the start of one word to the end of another in `blocks`, as our clipboard has it.
async function* stretches(blocks) {
  const from = await mount({}, blocks);
  const at = [];
  doc(from).descendants((node, pos) => { for (const m of node.text?.matchAll(/\p{L}+/gu) ?? []) at.push([m[0], pos + m.index]); });
  for (let i = 0; i < at.length; i++) for (let j = i; j < at.length; j++) {
    select(from, at[i][1], at[j][1] + at[j][0].length);
    const { dom, text } = from._editor.view.serializeForClipboard(from._editor.state.selection.content());
    yield [at.slice(i, j + 1).map(([word]) => word), dom.innerHTML, text];
  }
  from.remove();
}
test("every stretch of a list three deep, alone and in every box, whatever follows it: each word lands, in order", async () => {
  const wrong = [];
  let count = 0;
  let told = 0;
  const table = { id: "t", type: "table", head: [words("Hode")], rows: [[words("Celle")]] };
  const after = [paragraph("e", "Etter"), table, { id: "c", type: "callout", tone: "info", content: words("Kropp") }, { id: "k", type: "blockquote", content: words("Sitat") }];
  const list = (kind) => {
    const of = (items) => ({ type: "list", ordered: kind === "number", ...(kind === "task" ? { task: true } : {}), items: items.map((item) => (kind === "task" ? { checked: false, ...item } : item)) });
    return { id: "l", ...of([{ content: words("Aa") }, { content: words("Bb"), children: [of([{ content: words("Cc"), children: [of([{ content: words("Dd") }, { content: words("Ee") }])] }, { content: words("Ff") }])] }, { content: words("Gg") }]) };
  };
  for (const kind of ["bullet", "number", "task"]) for (const next of after) for (const [box, wrap] of Object.entries({
    alone: (inner) => inner, section: (blocks) => [{ id: "s", type: "section", title: "", blocks }], toggle: (blocks) => [{ id: "s", type: "expandable", summary: "", blocks }],
    step: (blocks) => [{ id: "s", type: "steps", steps: [{ title: "", blocks }] }], tab: (blocks) => [{ id: "s", type: "tabs", tabs: [{ label: "", blocks }] }],
  })) {
    if (kind !== "bullet" && !(["alone", "step"].includes(box) && next.type === "table")) continue;
    if (box !== "alone" && !["paragraph", "table"].includes(next.type)) continue;
    for await (const [want, html, plain] of stretches([...wrap([list(kind), next]), paragraph("z", "Slutt")])) for (const [name, attributes] of Object.entries({ BARE, field: field(), FULL })) {
      count++;
      const canvas = await pasted(attributes, html, plain);
      // As it is stored: a table of nothing but a heading is no text in the editor's document.
      const stored = [...JSON.stringify(canvas.recoverySnapshot().blocks.map(({ rows, ...block }) => ({ ...block, rows }))).matchAll(/"(?:value|text)":"([^"]*)"/g)].map((match) => match[1]).join(" ");
      const got = stored.replace(/^\s*Zq/, "").match(/\p{L}+/gu) ?? [];
      // Refused whole, and in words: numbers where only bullets are held.
      const refused = !got.length && /^Nothing was pasted\./.test(said(canvas)?.textContent ?? "") && next.type === "table" && kind === "number" && name === "field";
      if (refused) told++;
      else if (got.join() !== want.join()) wrong.push(`${kind} ${box} ${next.type} ${name}: ${want} > ${got} "${said(canvas)?.textContent ?? ""}"`);
      canvas.remove();
    }
  }
  assert.ok(count > 1000, String(count));
  assert.equal(told, 15);
  assert.deepEqual(wrong.slice(0, 12), [], `${wrong.length} of ${count}`);
});

test("an item of a list from a web page, whatever it begins with: its words land, or the page says so", async () => {
  const silent = [];
  // Not yet, and not before either: code first in an item, and what stands after a quote, code or a table, or in a quote after a line.
  const known = (word, name, rest) => (word === "Si" ? name === "code" : word === "Mer" && (/quote|code|table/.test(name) || (rest.includes("blockquote") && name !== "nothing")));
  const BULLETS = field({ styles: [], lists: ["bullet"], marks: [], annotations: [] });
  const starts = { quote: "<blockquote>Si</blockquote>", "a quote with a line": "<blockquote><p>Si</p></blockquote>", line: "<p>Si</p>", heading: "<h3>Si</h3>", code: "<pre><code>Si</code></pre>", table: "<table><tr><td>Si</td></tr></table>", box: "<div>Si</div>", list: "<ul><li>Si</li></ul>", nothing: "" };
  for (const [name, start] of Object.entries(starts)) for (const [rest, also] of [["", []], ["<p>Mer</p>", ["Mer"]], ["<blockquote>Mer</blockquote>", ["Mer"]]]) for (const tag of ["ul", "ol"]) for (const [where, attributes] of Object.entries({ BARE, field: field(), FULL, BULLETS })) {
    const html = `<${tag}><li>${start}${rest}</li><li>To</li></${tag}>`;
    const canvas = await pasted(attributes, html, [start && "Si", ...also, "To"].filter(Boolean).join("\n"));
    const got = lines(canvas);
    const missing = [start && "Si", ...also, "To"].filter((word) => word && !got.includes(word) && !known(word, name, rest));
    if (missing.length && !canvas.querySelector("[data-bp-paste-notice], [data-bp-text-boundary]")) silent.push(`${tag} ${name} + ${rest || "-"} ${where}: ${missing} gone, ${JSON.stringify(got)}`);
    canvas.remove();
  }
  assert.deepEqual(silent, []);
});

await run(cases);
