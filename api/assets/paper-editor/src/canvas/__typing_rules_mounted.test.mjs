// What typed characters turn into, rule by rule: today's result, `typing-rules="off"` (what is stored is
// what was typed), and a vocabulary of paragraphs, italic and links (a refused rule leaves the characters).
//
// SAMPLES has to match every input rule the editor registers. A new one fails here until it is listed,
// so it cannot slip past the switch.
// Run: node src/canvas/__typing_rules_mounted.test.mjs
import assert from "node:assert/strict";
import { getExtensionField } from "@tiptap/core";
import { mount, press, run, select, tick, type } from "./__mounted_canvas.mjs";

const SAMPLES = {
  bold: ["**lamp**", "__lamp__"],
  bulletList: ["- ", "* ", "+ "],
  code: ["`lamp`"],
  heading: ["# ", "## ", "### ", "#### ", "##### ", "###### "],
  highlight: ["==lamp=="],
  italic: ["*lamp*", "_lamp_"],
  orderedList: ["1. "],
  strike: ["~~lamp~~"],
  taskItem: ["[ ] ", "[] ", "[x] "],
  typography: [
    "--", "...", '"', 'a"', "'", "a'", "<-", "->", "(c)", "(tm)", "(sm)", "(r)", "1/2 ", "1/4 ", "3/4 ", "+/-", "!=", "<<", ">>",
    "2*3", "2x3", "^2", "^3",
  ],
};
// The canvas's own, and Tiptap's links: no input rules, so nothing can count them. The value is what the
// vocabulary leaves when that is not the typed text.
const OTHERS = { "> ": null, "```": null, "``` ": null, "> [!note] ": null, "---": "—-", "example.com ": "a link" };
const HELD = ["italic", "typography"];

const VOCABULARY = JSON.stringify({ styles: ["normal"], lists: [], marks: ["em"], annotations: [{ name: "link" }], of: [] });
const cases = [];
const test = (name, check) => cases.push([name, check]);
const shape = (canvas) => canvas._editor.getJSON().content.map((node) => ({
  type: node.type,
  text: (node.content ?? []).map((leaf) => [leaf.text ?? leaf.type, ...(leaf.marks ?? []).map((mark) => mark.type)]),
}));
const plain = (text) => [{ type: "paragraph", text: [[text]] }];
async function typed(text, attributes) {
  const canvas = await mount(attributes);
  select(canvas, 1);
  type(canvas, text);
  return canvas;
}

test("every input rule of the editor is listed here, and nothing else handles typed text", async () => {
  const canvas = await mount();
  const { extensionManager, extensionStorage, schema, state } = canvas._editor;
  const listed = [];
  for (const extension of extensionManager.extensions) {
    const { name, options } = extension;
    const context = { name, options, storage: extensionStorage[name], editor: canvas._editor, type: schema.nodes[name] ?? schema.marks[name] };
    const rules = getExtensionField(extension, "addInputRules", context)?.() ?? [];
    if (rules.length) listed.push(name);
    for (const { find } of rules) {
      const matches = (text) => (typeof find === "function" ? find(text) : find.exec(text)) !== null;
      assert.ok((SAMPLES[name] ?? []).some(matches), `add a sample for ${name}'s rule ${find}`);
    }
  }
  assert.deepEqual(listed.sort(), Object.keys(SAMPLES).sort());
  const handlers = state.plugins.filter((plugin) => plugin.props.handleTextInput);
  assert.equal(handlers.filter((plugin) => plugin.spec.isInputRules).length, listed.length, "one plugin for each extension with rules");
  // block-boundary.js, card-menu.js and inline-object.js guard a selected block or object; wikilink-input.js links [[Title]];
  // table-keys.js keeps the cells when a letter is typed over several.
  assert.equal(handlers.filter((plugin) => !plugin.spec.isInputRules).length, 5, "a new handler of typed text belongs in this test");
});

const EVERY = [...Object.entries(SAMPLES).flatMap(([name, list]) => list.map((text) => [name, text])), ...Object.keys(OTHERS).map((text) => ["canvas", text])];
for (const [name, text] of EVERY) {
  test(`${name} ${JSON.stringify(text)}`, async () => {
    const today = await typed(text);
    const made = shape(today);
    assert.notDeepEqual(made, plain(text), "with no switch it turns into something");
    today.remove();

    for (const attributes of [{ "typing-rules": "off" }, { "typing-rules": "off", "data-vocabulary": VOCABULARY }, { helpers: "off" }]) {
      const off = await typed(text, attributes);
      assert.deepEqual(shape(off), plain(text), `as typed with ${Object.keys(attributes)}`);
      type(off, "x");
      assert.deepEqual(shape(off), plain(`${text}x`));
      off.remove();
    }

    const field = await typed(text, { "data-vocabulary": VOCABULARY });
    const left = OTHERS[text];
    assert.deepEqual(shape(field), HELD.includes(name) || left === "a link" ? made : plain(left ?? text), "a refused rule leaves the characters");
  });
}

// Inputs measured in real Chrome, each with more text after it, as an author writes on.
const WRITTEN = [
  "[]", "-", "*it*", "_it_", "`it`", "==it==", "example.com", "https://example.com", "me@example.com", '"it"', "'it'", "it's",
  "--", "---", "->", "<-", "...", "1/2", "2x3", "(c)", "(r)", "(tm)", "+/-",
];
for (const text of WRITTEN.map((each) => `${each} and more`)) {
  test(`written on: ${JSON.stringify(text)}`, async () => {
    const today = await typed(text);
    assert.notDeepEqual(shape(today), plain(text), "with no switch it is changed");
    today.remove();
    for (const attributes of [{ "typing-rules": "off" }, { helpers: "off", "data-vocabulary": VOCABULARY }]) {
      const off = await typed(text, attributes);
      assert.deepEqual(shape(off), plain(text), `as typed with ${Object.keys(attributes)}`);
      const [block, ...rest] = off.recoverySnapshot().blocks;
      assert.deepEqual([block.type, block.content, rest], ["paragraph", [{ type: "text", value: text }], []], "and stored so");
      off.remove();
    }
  });
}

test("Enter runs no rule either while they are off", async () => {
  for (const text of ["#", "-", "1."]) {
    const canvas = await typed(text, { "typing-rules": "off" });
    press(canvas, "Enter", { code: "Enter", keyCode: 13 });
    assert.deepEqual(shape(canvas), [...plain(text), { type: "paragraph", text: [] }]);
    canvas.remove();
  }
});

test("a typed [[Title]] is a link only while the rules are on", async () => {
  for (const [attributes, want] of [[{}, [["Lamp", "wikilink"]]], [{ "typing-rules": "off" }, [["[[Lamp]]"]]]]) {
    const canvas = await mount(attributes);
    canvas.wikilinkSource = async () => [{ title: "Lamp", id: "page-1", type: "paper" }];
    select(canvas, 1);
    type(canvas, "[[Lamp]]");
    await tick(20);
    assert.deepEqual(shape(canvas)[0].text, want);
    canvas.remove();
  }
});

test("the `:` emoji menu opens only while the rules are on, and closes when they go off", async () => {
  const canvas = await typed(":smi");
  assert.equal(canvas._emoji.isOpen(), true);
  canvas.setAttribute("typing-rules", "off");
  type(canvas, "l");
  assert.equal(canvas._emoji.isOpen(), false);
  canvas.remove();
  const off = await typed(":smi", { "typing-rules": "off" });
  assert.equal(off._emoji?.isOpen() ?? false, false);
});

await run(cases);
