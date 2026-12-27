// __last_silent_inserts_mounted.test.mjs — a declared object block and a field's pullquote, refused, say so once and leave the page.
//
// Both were refused without a word, and in a nested list "/" moved the line first. A block with fields is asked for
// before its form opens, so nothing is filled in for a block the page refuses; a cancelled form leaves the line in its list.
// Run: node src/canvas/__last_silent_inserts_mounted.test.mjs
import assert from "node:assert/strict";
import { Plugin } from "@tiptap/pm/state";
import { mount, paragraph, run, select, tick, type, words } from "./__mounted_canvas.mjs";

const LOCKED = "The block was not added. A block below is part of the document template and cannot move.";
const NOT_HERE = "The block was not added. It cannot be placed here.";
// "ship" has a field to fill in, "callout" is declared over the canvas's own.
const FIELD = { "data-vocabulary": JSON.stringify({ styles: ["normal", "blockquote"], lists: ["bullet"], of: [{ name: "boat" }, { name: "callout" }, { name: "ship", title: "Ship", fields: [{ name: "port", type: "string" }] }] }) };
const FIXED = { ...paragraph("f", "Fixed"), locked: true };
const nested = (text) => ({ id: "l", type: "list", items: [{ id: "i1", text: "One", children: [{ id: "n", type: "list", items: [{ id: "i2", text }] }] }] });
const PICKS = { boat: { type: "boat", object: true }, ship: { type: "ship", object: true }, pullquote: { type: "blockquote", quoteAs: "pullquote" } };

const cases = [];
const test = (name, check) => cases.push([name, check]);
const doc = (canvas) => canvas._editor.state.doc;
const end = (canvas, text) => { let at = null; doc(canvas).descendants((node, pos) => { if (node.isTextblock && node.textContent === text) at = pos + 1 + node.content.size; }); assert.notEqual(at, null, text); return at; };
const notices = (canvas) => [...canvas.querySelectorAll("[data-bp-paste-notice], [data-bp-text-boundary], [data-bp-figure-constraint]")].map((notice) => notice.textContent);
const blocksOnTop = (node) => { let n = 0; node.forEach((child) => { if (!/List$|^paragraph$/.test(child.type.name)) n += 1; }); return n; };
const noBlock = () => new Plugin({ filterTransaction: (tr) => blocksOnTop(tr.doc) === 0 });
// The host's own form: `answer` closes it, with what was filled in or with null.
const form = (canvas) => { const it = { asked: 0 }; canvas.editBlockObject = () => { it.asked += 1; return new Promise((resolve) => { it.answer = resolve; }); }; return it; };
const palette = (canvas, id) => { canvas._openPalette(); canvas._choosePaletteCommand(canvas._palette._baseItems.find((each) => each.id === id)); };

const RULES = {
  "a template block below": [[FIXED], {}, null, LOCKED],
  "a template block after this part": [[], { "data-locked-tail": "true" }, null, LOCKED],
  "another rule": [[paragraph("q", "Below")], {}, noBlock, NOT_HERE],
};
const WAYS = {
  toolbar: [["boat", "ship"], (canvas, kind) => assert.equal(canvas.insertBlock(kind), false, "nothing was put in")],
  palette: [["callout"], (canvas, kind) => palette(canvas, `insert-${kind}`)],
  slash: [["boat", "ship", "pullquote"], (canvas, kind) => canvas._chooseSlash(PICKS[kind])],
};
for (const [rule, [below, attributes, plugin, sentence]] of Object.entries(RULES)) for (const [way, [kinds, insert]] of Object.entries(WAYS)) {
  test(`${way}, refused by ${rule}: one sentence, no form, and the page, the cursor, undo and redo as they were`, async () => {
    for (const kind of kinds) {
      const canvas = await mount({ ...FIELD, ...attributes }, [nested("/x"), ...below]), asks = form(canvas);
      if (plugin) canvas._editor.registerPlugin(plugin());
      select(canvas, end(canvas, "/x"));
      const first = doc(canvas).toJSON();
      type(canvas, "y");
      const typed = doc(canvas).toJSON();
      canvas.undo();
      const at = end(canvas, "/x");
      select(canvas, at);
      insert(canvas, kind);
      await tick(60);
      assert.deepEqual([doc(canvas).toJSON(), asks.asked, notices(canvas)], [first, 0, [sentence]], kind);
      assert.deepEqual([canvas._editor.state.selection.from, canvas._editor.state.selection.to], [at, at], kind);
      canvas.redo();
      assert.deepEqual(doc(canvas).toJSON(), typed, kind);
      canvas.undo();
      assert.deepEqual(doc(canvas).toJSON(), first, kind);
      canvas.remove();
    }
  });
}
test("a cancelled form leaves the line in its list, and nothing is said", async () => {
  const canvas = await mount(FIELD, [nested("/x"), paragraph("q", "Below")]), asks = form(canvas);
  select(canvas, end(canvas, "/x"));
  const before = doc(canvas).toJSON();
  canvas._chooseSlash(PICKS.ship);
  await tick(60);
  assert.equal(asks.asked, 1);
  asks.answer(null);
  await tick(60);
  assert.deepEqual([doc(canvas).toJSON(), notices(canvas)], [before, []]);
});
test("filled in, and refused by a rule that came meanwhile: one sentence, and the line stays in its list", async () => {
  for (const insert of [(canvas) => canvas._chooseSlash(PICKS.ship), (canvas) => canvas.insertBlock("ship")]) {
    const canvas = await mount(FIELD, [nested("/x"), paragraph("q", "Below")]), asks = form(canvas);
    select(canvas, end(canvas, "/x"));
    const before = doc(canvas).toJSON();
    insert(canvas);
    await tick(60);
    canvas._editor.registerPlugin(noBlock());
    asks.answer({ port: "Bergen" });
    await tick(60);
    assert.deepEqual([doc(canvas).toJSON(), notices(canvas)], [before, [NOT_HERE]]);
    canvas.remove();
  }
});
// While the form is open the host may give the page anew. The line the pick was made on goes only where its block is as it
// was, known by its id. Else it stays, for nobody can tell whose words it holds.
const PHOTOS = "/srv/photos are here";
const LINKS = { "data-vocabulary": JSON.stringify({ ...JSON.parse(FIELD["data-vocabulary"]), marks: ["link"] }) };
const LINKED = { content: [{ type: "link", href: "https://example.org/ship", children: words("/ship") }] };
const bullets = (...items) => ({ id: "l", type: "list", items: items.map((item) => (typeof item === "string" ? { content: words(item) } : item)) });
const written = (canvas) => { const out = []; doc(canvas).descendants((node) => { if (node.isTextblock) out.push(`${node.textContent}${node.firstChild?.marks.length ? " (link)" : ""}`); else if (node.type.name === "bpOpaque") out.push(node.attrs.bpBlock.port); }); return out; };
for (const [name, first, given, want] of [
  ["its block has moved", bullets("/ship", PHOTOS), [paragraph("p0", "Quite new words"), bullets("/ship", PHOTOS)], ["Quite new words", "Bergen", PHOTOS]],
  ["another block is new below", bullets("/ship", PHOTOS), [bullets("/ship", PHOTOS), paragraph("p2", "/ship")], ["Bergen", PHOTOS, "/ship"]],
  ["the same lines are paragraphs", bullets("/ship", PHOTOS), [paragraph("p1", "/ship"), paragraph("p2", PHOTOS)], ["/ship", PHOTOS, "Bergen"]],
  ["the line is gone", bullets("/ship", PHOTOS), [paragraph("p2", PHOTOS)], [PHOTOS, "Bergen"]],
  ["the line says more", bullets("/ship", PHOTOS), [bullets("/ship to be", PHOTOS)], ["/ship to be", PHOTOS, "Bergen"]],
  ["only another line of its block is changed", bullets("/ship", PHOTOS), [bullets("/ship", "Photos")], ["/ship", "Photos", "Bergen"]],
  ["two items that read the same change places", bullets("/ship", LINKED), [bullets(LINKED, "/ship")], ["/ship (link)", "/ship", "Bergen"]],
  ["the same, with an empty line above", bullets("/ship", LINKED), [paragraph("p0", "Docs"), paragraph("p1", ""), bullets(LINKED, "/ship"), paragraph("q", "Tail")], null],
  ["another block stands where it stood, and a link reads the same", bullets("/ship"), [paragraph("p0", "Docs"), paragraph("p1", ""), paragraph("p2", "Deployment commands"), { ...paragraph("p3"), ...LINKED }], null],
]) test(`the page is given anew while the form is open (${name}): no other words are taken away`, async () => {
  const canvas = await mount(LINKS, [first]), asks = form(canvas);
  select(canvas, end(canvas, "/ship"));
  canvas._chooseSlash(PICKS.ship);
  await tick(60);
  canvas.blocks = given;
  await tick(60);
  const before = written(canvas).filter(Boolean);
  asks.answer({ port: "Bergen" });
  await tick(60);
  assert.deepEqual([written(canvas).filter((line) => line && line !== "Bergen"), notices(canvas)], [want ? want.filter((line) => line !== "Bergen") : before, []]);
  assert.equal(written(canvas).filter((line) => line === "Bergen").length, 1, "the block goes in");
  if (want) assert.deepEqual(written(canvas), want);
});
test("a line written just before the pick is replaced; a new paragraph that was saved meanwhile stays", async () => {
  for (const [above, wait, want] of [[paragraph("p", "Above"), 10, ["Above", "Bergen", "Below"]], [bullets("Above"), 1200, ["Above", "Bergen", "Below"]],
    [paragraph("p", "Above"), 1200, ["Above", "/ship", "Bergen", "Below"]]]) {
    const canvas = await mount(FIELD, [above, paragraph("q", "Below")]), asks = form(canvas);
    select(canvas, end(canvas, "Above"));
    canvas._editor.commands.keyboardShortcut("Enter");
    type(canvas, "/ship");
    assert.ok(canvas._slash.isOpen(), "the menu is open");
    canvas._chooseSlash(PICKS.ship);
    await tick(wait); // the longer one is past the save of the line, and its answer
    asks.answer({ port: "Bergen" });
    await tick(60);
    assert.deepEqual([written(canvas), notices(canvas)], [want, []]);
    canvas.remove();
  }
});
test("taken: the block stands below the list, nothing is said, and undo brings the line back", async () => {
  for (const [kind, item] of Object.entries(PICKS)) {
    const canvas = await mount(FIELD, [nested("/x"), paragraph("q", "Below")]), asks = form(canvas);
    select(canvas, end(canvas, "/x"));
    const before = doc(canvas).toJSON();
    canvas._chooseSlash(item);
    await tick(60);
    asks.answer?.({ port: "Bergen" });
    await tick(60);
    const block = doc(canvas).child(1);
    assert.deepEqual([block.type.name, notices(canvas)], [kind === "pullquote" ? "pullquote" : "bpOpaque", []], kind);
    if (kind === "ship") assert.equal(block.attrs.bpBlock.port, "Bergen");
    assert.ok(!doc(canvas).textContent.includes("/x"), kind);
    for (let i = 0; i < 8 && JSON.stringify(doc(canvas).toJSON()) !== JSON.stringify(before); i += 1) canvas.undo();
    assert.deepEqual(doc(canvas).toJSON(), before, kind);
    canvas.remove();
  }
});
test("\"> \" typed where the pullquote is refused: it says so, and the letters stay", async () => {
  const canvas = await mount(FIELD, [paragraph("p", ""), paragraph("q", "Below")]);
  canvas._editor.registerPlugin(noBlock());
  select(canvas, 1);
  type(canvas, "> ");
  assert.deepEqual([doc(canvas).firstChild.textContent, notices(canvas)], ["> ", [NOT_HERE]]);
});
test("\"/\" for a field the page cannot put in: it says so, and the line stays in its list", async () => {
  for (const type of ["field-image", "field-reference"]) {
    const canvas = await mount({ "data-paper-packs": JSON.stringify(["schema-fields"]) }, [nested("/x"), paragraph("q", "Below")]);
    select(canvas, end(canvas, "/x"));
    const before = doc(canvas).toJSON();
    canvas._chooseSlash({ type, fieldName: "cover" });
    await tick(60);
    assert.deepEqual([doc(canvas).toJSON(), notices(canvas)], [before, [NOT_HERE]], type);
    canvas.remove();
  }
});

await run(cases);
