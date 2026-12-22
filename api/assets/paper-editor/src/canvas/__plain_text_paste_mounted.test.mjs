// Plain text on the clipboard. With `typing-rules="off"` it goes in character for character, a paragraph
// for each line. In a field, characters that would give a block or a mark it does not hold stay as they
// are. With neither, Markdown is read as before.
// Run: node src/canvas/__plain_text_paste_mounted.test.mjs
import assert from "node:assert/strict";
import { mount, paragraph, paste, run, select, tick, window } from "./__mounted_canvas.mjs";

const VOCABULARY = JSON.stringify({ styles: ["normal"], lists: [], marks: ["em"], annotations: [{ name: "link" }], of: [] });
const cases = [];
const test = (name, check) => cases.push([name, check]);

// Every line of the canvas, which holds only plain paragraphs. A soft break starts a line too.
const lines = (canvas) => canvas._editor.getJSON().content.flatMap((node) => {
  assert.equal(node.type, "paragraph");
  return (node.content ?? []).map((leaf) => {
    assert.equal(leaf.marks, undefined, `no mark on "${leaf.text}"`);
    return leaf.type === "hardBreak" ? "\n" : leaf.text;
  }).join("").split("\n");
});
const marks = (canvas) => canvas._editor.getJSON().content.flatMap((node) => (node.content ?? []).map((leaf) => [leaf.text, ...(leaf.marks ?? []).map((mark) => mark.type)]));
async function pasted(attributes, text, { html = "", plain = false, blocks, at = 1 } = {}) {
  const canvas = await mount(attributes, blocks);
  select(canvas, ...[at].flat());
  // Paste as plain text: Ctrl or Cmd with Shift and V.
  Object.assign(canvas._editor.view.input, plain ? { shiftKey: true, lastKeyCode: 86 } : { shiftKey: false });
  paste(canvas, html, text);
  await tick(20);
  return canvas;
}

const CASES = {
  heading: { text: "# head", made: "heading" },
  task: { text: "- [ ] task", made: "taskList" },
  bullet: { text: "- item", made: "bulletList" },
  numbered: { text: "1. item", made: "orderedList" },
  bold: { text: "**bold** word", mark: "bold" },
  code: { text: "`code` word", mark: "code" },
  "table row": { text: "| a | b |\n| --- | --- |\n| 1 | 2 |", made: "bpTable" },
  "three backticks": { text: "```\nlet a = 1\n```", made: "bpCode" },
  "a first item": { text: "1. first", made: "orderedList" },
  "a name": { text: "A. Hansen wrote", made: "orderedList" },
  italic: { text: "*word*", mark: "italic", held: true },
  "underscores in a word": { text: "a_b_c", held: true },
  quote: { text: "> said", made: "blockquote" },
  "all in one": { text: "- [ ] task\n# head\n1. first\na_b_c\n> said\n*word* here\n```\nlet a = 1\n```", made: "taskList", held: true },
  link: { text: "[lamp](https://example.com/lamp)", mark: "link", held: true },
};
const OTHER = "<h2>Other</h2><p><b>words</b></p>";
for (const [name, { text, made, mark, held }] of Object.entries(CASES)) {
  test(`${name}: today's result without a switch or a vocabulary`, async () => {
    const canvas = await pasted({}, text);
    const [first] = canvas._editor.getJSON().content;
    if (made) assert.equal(first.type, made);
    else if (!mark) assert.deepEqual(lines(canvas), [text]);
    else assert.ok(first.content.some((leaf) => leaf.marks?.some(({ type }) => type === mark)), `a ${mark}`);
  });
  test(`${name}: with the typing rules off it goes in as it is`, async () => {
    for (const attributes of [{ "typing-rules": "off" }, { helpers: "off" }, { "typing-rules": "off", "data-vocabulary": VOCABULARY }]) {
      for (const way of [{}, { plain: true }, { plain: true, html: OTHER }]) {
        const canvas = await pasted(attributes, text, way);
        const written = text.split("\n");
        assert.deepEqual(lines(canvas), written, JSON.stringify([attributes, way]));
        assert.equal(canvas._editor.state.doc.childCount, written.length, "a paragraph for each line");
        assert.deepEqual(canvas.recoverySnapshot().blocks.map((block) => block.content), written.map((value) => [{ type: "text", value }]), "and stored so");
        assert.equal(canvas.undo(), true);
        assert.deepEqual([lines(canvas), canvas.can("undo")], [[""], false], "one step to undo");
        canvas.remove();
      }
    }
  });
  if (!held) test(`${name}: in a field that does not hold it the characters stay`, async () => {
    for (const way of [{}, { plain: true }, { plain: true, html: OTHER }]) {
      const canvas = await pasted({ "data-vocabulary": VOCABULARY }, text, way);
      assert.deepEqual(lines(canvas), text.split("\n"), JSON.stringify(way));
      assert.equal(canvas.querySelector("[data-bp-paste-notice]"), null, "and nothing was left out");
      canvas.remove();
    }
  });
}

test("a field reads what it holds and leaves the rest as written", async () => {
  const field = { "data-vocabulary": VOCABULARY };
  const link = await pasted(field, CASES.link.text);
  assert.deepEqual(marks(link), [["lamp", "link"]]);
  link.remove();
  const all = await pasted(field, CASES["all in one"].text);
  assert.deepEqual(marks(all), [["- [ ] task"], ["# head"], ["1. first"], ["a"], ["b", "italic"], ["c"], ["> said"], ["word", "italic"], [" here"], ["```"], ["let a = 1"], ["```"]]);
  all.remove();
  const mixed = await pasted(field, "*it* and **bold** and #tag\n- one\n---\n![A lamp](https://example.com/a.png)");
  assert.deepEqual(marks(mixed), [["it", "italic"], [" and **bold** and #tag"], ["- one"], ["---"], ["![A lamp](https://example.com/a.png)"]]);
  mixed.remove();
  const lists = await pasted({ "data-vocabulary": JSON.stringify({ styles: ["normal", "h2"], lists: ["bullet"], marks: ["em"], annotations: [], of: [] }) }, "# Pack\n\n- **Coat** and *hat*\n- Boots");
  const { blocks } = lists.recoverySnapshot();
  assert.deepEqual(blocks.map(({ type, level, text }) => [type, level, text]), [["heading", 2, "Pack"], ["list", undefined, undefined]]);
  assert.deepEqual(blocks[1].items, [
    [{ type: "text", value: "**Coat** and " }, { type: "em", children: [{ type: "text", value: "hat" }] }], [{ type: "text", value: "Boots" }],
  ]);
});

test("with the typing rules off: blank lines, spaces, backslashes and addresses", async () => {
  const canvas = await pasted({ "typing-rules": "off" }, "  two  spaces\r\n\r\n \n\\*star\\*\ttab\nhttps://example.com/a and me@example.com\n");
  assert.deepEqual(lines(canvas), ["  two  spaces", "\\*star\\*\ttab", "https://example.com/a and me@example.com"]);
  canvas.remove();
  const address = await pasted({ "typing-rules": "off" }, "https://example.com", { blocks: [paragraph("p-1", "A lamp here")], at: [3, 7] });
  assert.deepEqual(marks(address), [["A https://example.com here"]], "over selected words it replaces them");
});

test("with the typing rules off a pasted [[Title]] stays text, and pasted HTML keeps its formatting", async () => {
  const canvas = await mount({ "typing-rules": "off" });
  canvas.wikilinkSource = async () => [{ title: "Lamp", id: "page-1", type: "paper" }];
  select(canvas, 1);
  paste(canvas, "", "See [[Lamp]]");
  await tick(20);
  assert.deepEqual(marks(canvas), [["See [[Lamp]]"]]);
  canvas.remove();
  const rich = await pasted({ "typing-rules": "off" }, "Other words", { html: OTHER });
  assert.equal(rich._editor.getJSON().content[0].type, "heading");
});

test("a paste refused for a picture on the clipboard offers to drag it in only where pictures go", async () => {
  for (const [attributes, offered] of [[{}, true], [{ "data-vocabulary": VOCABULARY }, false]]) {
    const canvas = await mount(attributes);
    select(canvas, 1);
    const event = new window.Event("paste", { bubbles: true, cancelable: true });
    Object.defineProperty(event, "clipboardData", { value: { types: ["Files", "text/plain"], files: [{ type: "image/png", name: "a.png" }], getData: (kind) => (kind === "text/plain" ? "Tea" : "") } });
    canvas._editor.view.dom.dispatchEvent(event);
    const notice = canvas.querySelector("[data-bp-paste-notice]").textContent;
    assert.match(notice, /Nothing was pasted.*Ctrl\+Shift\+V/);
    assert.equal(/drag/.test(notice), offered);
    canvas.remove();
  }
});

test("a picture alone, pasted where no picture goes, says so and is not uploaded", async () => {
  const file = { type: "image/png", name: "a.png" };
  for (const html of ["", '<img src="https://example.com/a.png" alt="A lamp">']) {
    const canvas = await mount({ "data-vocabulary": VOCABULARY });
    let uploads = 0;
    canvas.mediaUploader = async () => { uploads += 1; return { src: "https://example.com/a.png" }; };
    select(canvas, 1);
    const event = new window.Event("paste", { bubbles: true, cancelable: true });
    Object.defineProperty(event, "clipboardData", { value: { types: ["Files"], files: [file], getData: (kind) => (kind === "text/html" ? html : "") } });
    canvas._editor.view.dom.dispatchEvent(event);
    await tick(20);
    assert.match(canvas.querySelector("[data-bp-paste-notice]")?.textContent ?? "", /^Nothing was pasted\. Pictures cannot be placed/);
    assert.deepEqual([uploads, lines(canvas), event.defaultPrevented], [0, [""], true]);
    canvas.remove();
  }
});

await run(cases);
