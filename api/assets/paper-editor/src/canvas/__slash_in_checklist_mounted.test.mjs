// A block picked from "/" in a checklist takes only the "/…" line. Image, Equation, Terminal, Stage
// and a master took the whole checklist with it; the other picks left "/heading" behind in the item.
//
//   [x] Milk            [x] Milk
//   [ ] /image    ─►    (the picture)
//   [x] Bread           [x] Bread
//
// Run: node src/canvas/__slash_in_checklist_mounted.test.mjs
import assert from "node:assert/strict";
import { mount, paragraph, press, run, select, tick, type, words } from "./__mounted_canvas.mjs";

const MILK = { content: words("Milk"), checked: true };
const BREAD = { content: [{ type: "text", value: "Rye " }, { type: "strong", children: [{ type: "text", value: "bread" }] }], checked: true };
const item = (value, checked, ...children) => ({ content: words(value), checked, ...(children.length ? { children } : {}) });
const tasks = (id, ...items) => ({ ...(id ? { id } : {}), type: "list", ordered: false, task: true, items });
const dots = (id, ...items) => ({ ...(id ? { id } : {}), type: "list", ordered: false, items: items.map(({ checked, ...rest }) => rest) });
const around = (...blocks) => [paragraph("above", "Above"), ...blocks, paragraph("below", "Below")];
const SERVER = ["image", "equation", "terminal", "stage"];

// The live document in one line: `Above | ([x]Milk, [ ]/image) | Below`.
function show(node) {
  const kids = [];
  node.forEach((child) => kids.push(show(child)));
  const name = node.type.name;
  if (node.isText) return node.text;
  if (name === "doc") return kids.join(" | ");
  if (name === "paragraph") return kids.join("");
  if (name === "taskItem") return `[${node.attrs.checked ? "x" : " "}]${kids.join(" ")}`;
  if (name === "listItem") return `-${kids.join(" ")}`;
  if (name === "taskList" || name === "bulletList") return `(${kids.join(", ")})`;
  return `<${name}>`;
}
const shown = (canvas) => show(canvas._editor.state.doc);

async function open(blocks) {
  const canvas = await mount({ "data-server-insert": "" }, blocks);
  const asked = [];
  for (const name of ["bp-server-insert", "bp-master-insert"]) canvas.addEventListener(name, (event) => asked.push({ ...event.detail, stored: structuredClone(canvas.blocks) }));
  return { canvas, asked };
}

// The caret goes to the end of the line that reads `text`.
function caret(canvas, text) {
  let at = null;
  canvas._editor.state.doc.descendants((node, pos) => { if (at == null && node.isTextblock && node.textContent === text) at = pos + 1 + node.content.size; });
  assert.notEqual(at, null, `a line reads "${text}"`);
  canvas._editor.view.focus();
  select(canvas, at);
}

// Enter after the line `after`, then "/kind"; or on the empty item that is there already.
function write(canvas, kind, { after }) {
  caret(canvas, after);
  if (after) press(canvas, "Enter", { code: "Enter", keyCode: 13 });
  type(canvas, `/${kind}`);
  assert.ok(canvas._slash?.isOpen(), "the menu is open");
}
function choose(canvas, kind) {
  const row = kind === "master" ? { type: "master", master: "m-1" } : canvas._slash._items.find((each) => each.type === kind && !each.preset && !each.compound);
  assert.ok(row, `a ${kind} row`);
  canvas._chooseSlash(row);
}
function pick(canvas, kind, where) {
  write(canvas, kind === "master" ? "image" : kind, where);
  choose(canvas, kind);
}
const unique = (blocks) => assert.equal(new Set(blocks.map((block) => block.id)).size, blocks.length, `every block has its own id: ${blocks.map((block) => block.id)}`);

await run([
  ...[...SERVER, "master"].map((kind) => [`${kind}, in the middle: every item is kept, on the page and stored`, async () => {
    const { canvas, asked } = await open(around(tasks("list", MILK, BREAD)));
    pick(canvas, kind, { after: "Milk" });
    assert.equal(shown(canvas), "Above | ([x]Milk) | ([x]Rye bread) | Below");
    assert.equal(asked.length, 1, "the server is asked once");
    assert.equal(asked[0].after_id, "list", "after the items that stood above");
    const { stored } = asked[0];
    assert.deepEqual(stored.map((block) => block.type), ["paragraph", "list", "list", "paragraph"], "stored before the server is asked");
    assert.equal(stored[1].id, "list", "the items above keep the id");
    assert.deepEqual(stored[1].items, [MILK], "and their words and ticks");
    assert.deepEqual(stored[2].items, [BREAD], "the item below keeps its marks and its tick");
    assert.equal(stored[2].task, true);
    unique(stored);
  }]),

  ["the last item, and an item that is alone", async () => {
    const last = await open(around(tasks("list", MILK)));
    pick(last.canvas, "image", { after: "Milk" });
    assert.equal(shown(last.canvas), "Above | ([x]Milk) | Below");
    assert.equal(last.asked[0].after_id, "list");
    last.canvas.remove();
    const alone = await open(around(tasks("list", item("", false))));
    pick(alone.canvas, "image", { after: "" });
    assert.equal(shown(alone.canvas), "Above | Below");
    assert.equal(alone.asked[0].after_id, "above");
  }],

  ["the first item", async () => {
    const { canvas, asked } = await open(around(tasks("list", item("", false), MILK)));
    pick(canvas, "image", { after: "" });
    assert.equal(shown(canvas), "Above | ([x]Milk) | Below");
    assert.equal(asked[0].after_id, "above");
    assert.equal(asked[0].stored[1].id, "list", "the list keeps its id");
  }],

  ["heading and table land in the item's place and leave nothing behind", async () => {
    for (const [kind, node] of [["heading", "<heading>"], ["table", "<bpTable>"]]) {
      const { canvas } = await open(around(tasks("list", MILK, BREAD)));
      pick(canvas, kind, { after: "Milk" });
      assert.equal(shown(canvas), `Above | ([x]Milk) | ${node} | ([x]Rye bread) | Below`);
      canvas.flushPendingChanges();
      unique(canvas.blocks);
      canvas.remove();
    }
  }],

  ["a declared object block lands in the item's place", async () => {
    const { canvas } = await open(around(tasks("list", MILK, BREAD)));
    write(canvas, "image", { after: "Milk" });
    canvas._chooseSlash({ type: "factBox", object: true });
    assert.equal(shown(canvas), "Above | ([x]Milk) | <bpOpaque> | ([x]Rye bread) | Below");
    assert.equal(canvas._slash.isOpen(), false, "the menu stays closed");
  }],

  ["a checklist in a checklist, and lists of two kinds in each other", async () => {
    for (const [outer, inner, out, inn] of [[tasks, tasks, "[x]", "[x]"], [dots, tasks, "-", "[x]"], [tasks, dots, "[x]", "-"]]) {
      const { canvas, asked } = await open([outer("list", item("Shop", true, inner(null, item("Milk", true), item("Bread", true))), item("Post", true))]);
      pick(canvas, "image", { after: "Milk" });
      assert.equal(shown(canvas), `(${out}Shop (${inn}Milk)) | (${inn}Bread) | (${out}Post)`);
      assert.equal(asked[0].after_id, "list");
      unique(asked[0].stored);
      canvas.remove();
    }
  }],

  ["nine levels down", async () => {
    let list = tasks(null, item("w9", true), item("v9", true));
    for (let level = 8; level > 0; level--) list = (level % 2 ? tasks : dots)(level === 1 ? "list" : null, item(`w${level}`, true, list), item(`v${level}`, true));
    const { canvas } = await open([list]);
    pick(canvas, "image", { after: "w9" });
    assert.equal(shown(canvas).match(/[wv]\d/g).join(" "), "w1 w2 w3 w4 w5 w6 w7 w8 w9 v9 v8 v7 v6 v5 v4 v3 v2 v1");
    assert.ok(!shown(canvas).includes("/image"), shown(canvas));
  }],

  ["a list in a section: the section and its words stay", async () => {
    for (const kind of [...SERVER, "master"]) {
      const { canvas, asked } = await open([{ id: "part", type: "section", title: "Part", blocks: [paragraph("said", "Words"), { ...tasks("list", MILK) }] }]);
      if (kind === "image") assert.equal(canvas._editor.state.doc.firstChild.type.name, "bpSection");
      pick(canvas, kind, { after: "Milk" });
      const text = canvas._editor.state.doc.textContent;
      assert.ok(text.includes("Words") && text.includes("Milk") && !text.includes("/"), text);
      assert.equal(asked[0].after_id, "part");
      canvas.remove();
    }
  }],

  // A column and a terminal hold no list by their own rules, and an item cannot leave a section. Nothing is lifted there.
  ...["columns", "terminal", "section"].map((box) => [`a list in a box (${box}): it stays whole, the block lands below, and one undo gives it back`, async () => {
    const boxed = (list) => (box === "columns" ? { id: "box", type: box, columns: [[list], [paragraph("said", "Words")]] } : { id: "box", type: box, blocks: [list] });
    const numbers = (id, ...items) => ({ ...dots(id, ...items), ordered: true });
    const rows = (canvas) => { const out = []; canvas._editor.state.doc.firstChild.descendants((node) => { if (/^(task|list)Item$/.test(node.type.name)) out.push(`${node.attrs.checked ? "x " : ""}${node.textContent}`); }); return out; };
    const kinds = (canvas) => canvas._editor.state.doc.content.content.map((node) => node.type.name);
    for (const list of [tasks, dots, numbers]) for (const [row, lands] of [
      [{ type: "divider" }, ["divider", "paragraph"]], [{ type: "heading" }, ["heading"]], [{ type: "cards-grid", compound: "cards-grid" }, ["bpSection"]],
      [{ type: "factBox", object: true }, ["bpOpaque"]], [{ type: "blockquote", quoteAs: "pullquote" }, ["pullquote"]], [{ type: "image" }, []], [{ type: "master", master: "m-1" }, []],
    ]) {
      const { canvas, asked } = await open([boxed(list("list", MILK, item("", false), BREAD)), paragraph("below", "Below")]);
      const [first] = kinds(canvas), milk = rows(canvas)[0];
      caret(canvas, "");
      type(canvas, "/x");
      const before = JSON.stringify(canvas._editor.state.doc.toJSON().content);
      const named = `${row.type} from ${canvas._editor.state.selection.$from.node(-1).type.name}`;
      canvas._chooseSlash(row);
      assert.deepEqual(rows(canvas).slice(0, 2), [milk, ""], `${named}: only the "/" text goes`);
      assert.equal(rows(canvas).length, 3, named);
      assert.deepEqual(kinds(canvas), [first, ...lands, "paragraph"], named);
      assert.equal(canvas._editor.state.doc.firstChild.textContent.replace("Words", ""), "MilkRye bread", named);
      const ids = canvas._editor.state.doc.content.content.map((node) => node.attrs.bpId).filter(Boolean);
      assert.equal(new Set(ids).size, ids.length, `${named}: no id twice`);
      assert.deepEqual(asked.map((each) => each.after_id), lands.length ? [] : ["box"], named);
      canvas._editor.commands.undo();
      assert.equal(JSON.stringify(canvas._editor.state.doc.toJSON().content), before, `${named}: one undo`);
      canvas.remove();
    }
  }]),

  ["a list in a box above a block of the template: refused in one sentence, and nothing moves", async () => {
    for (const row of [{ type: "heading" }, { type: "factBox", object: true }, { type: "blockquote", quoteAs: "pullquote" }]) {
      const { canvas } = await open([{ id: "box", type: "columns", columns: [[tasks("list", MILK, item("/x", false), BREAD)], [paragraph("said", "Words")]] }, { ...paragraph("below", "Below"), locked: true }]);
      caret(canvas, "/x");
      const before = canvas._editor.state.doc.toJSON();
      canvas._chooseSlash(row);
      assert.deepEqual(canvas._editor.state.doc.toJSON(), before, row.type);
      assert.deepEqual([...canvas.querySelectorAll("[data-bp-paste-notice]")].map((notice) => notice.textContent), ["The block was not added. A block below is part of the document template and cannot move."], row.type);
      canvas.remove();
    }
  }],

  ["the caret goes to another line that begins with \"/\" while the menu is open: the menu closes, and Enter takes no words", async () => {
    const table = { id: "box", type: "table", head: [words("/etc")], rows: [[words("a1")]] };
    const part = { id: "box", type: "section", blocks: [paragraph(null, "/etc")] };
    for (const box of [table, part, tasks("box", item("/etc", false)), paragraph("box", "/etc")]) {
      const { canvas } = await open([paragraph("above", ""), box]);
      const { state } = canvas._editor;
      let at = null;
      state.doc.descendants((node, pos) => { if (node.isTextblock && node.textContent === "/etc") at = pos + 5; });
      canvas._editor.view.focus();
      select(canvas, 1);
      type(canvas, "/head");
      assert.ok(canvas._slash.isOpen(), "the menu is open");
      select(canvas, 3);
      assert.ok(canvas._slash.isOpen(), "and stays while the caret is in its line");
      select(canvas, at + "/head".length);
      assert.equal(canvas._editor.state.selection.$from.parent.textContent, "/etc");
      assert.equal(canvas._slash.isOpen(), false, `${box.type}: closed`);
      press(canvas, "Enter", { code: "Enter", keyCode: 13 });
      const text = canvas._editor.state.doc.textContent;
      assert.ok(text.includes("/head") && text.includes("/etc"), `${box.type}: ${text}`);
      assert.ok(!shown(canvas).includes("<heading>"), shown(canvas));
      canvas.remove();
    }
  }],

  ["the menu stays through typing, a change elsewhere and the save of its line", async () => {
    const { canvas } = await open([paragraph("above", "Above"), paragraph("below", "Below")]);
    write(canvas, "hea", { after: "Above" });
    const { view } = canvas._editor;
    canvas.flushPendingChanges();
    assert.ok(canvas._slash.isOpen(), "after its save");
    const tr = view.state.tr.insertText("x", 1);
    view.dispatch(tr);
    assert.ok(canvas._slash.isOpen(), "after a change above");
    type(canvas, "d");
    assert.ok(canvas._slash.isOpen(), "after a letter more");
    press(canvas, "Enter", { code: "Enter", keyCode: 13 });
    assert.equal(shown(canvas), "xAbove | <heading> | Below");
  }],

  ["a bulleted list, as before", async () => {
    const { canvas, asked } = await open(around(dots("list", MILK, item("Bread"))));
    pick(canvas, "image", { after: "Milk" });
    assert.equal(shown(canvas), "Above | (-Milk) | (-Bread) | Below");
    assert.equal(asked[0].after_id, "list");
    unique(asked[0].stored);
  }],

  ["undo brings the line and the whole list back, and no step on the way loses a word", async () => {
    for (const kind of ["image", "master", "heading"]) {
      const { canvas } = await open(around(tasks("list", MILK, BREAD)));
      write(canvas, kind === "master" ? "image" : kind, { after: "Milk" });
      await tick(600); // a pause, so that the pick is a step of its own
      const before = shown(canvas);
      assert.match(before, /^Above \| \(\[x\]Milk, \[ \]\/\w+, \[x\]Rye bread\) \| Below$/);
      choose(canvas, kind);
      let steps = 0;
      while (shown(canvas) !== before && steps < 4) {
        steps += 1;
        assert.equal(canvas._editor.commands.undo(), true, `undo ${steps} after ${kind}`);
        for (const each of ["Above", "[x]Milk", "[x]Rye bread", "Below"]) assert.ok(shown(canvas).includes(each), `${each} after undo ${steps}: ${shown(canvas)}`);
      }
      assert.equal(shown(canvas), before, `${kind}: back after ${steps}`);
      console.log(`      ${kind}: ${steps} undo`);
      canvas.flushPendingChanges();
      unique(canvas.blocks);
      canvas.remove();
    }
  }],

  // A host answers every save with the stored blocks (EMBED-CONTRACT.md, "Save echoes"), and so does Studio's
  // hook. Until that answer comes the canvas keeps any later version back, the one with the picture too.
  ["undo after the server's block has come: the block stays, and so does every item", async () => {
    const { canvas, asked } = await open(around(tasks("list", MILK, BREAD)));
    const saves = [];
    canvas.addEventListener("bp-canvas-ops", () => saves.push(structuredClone(canvas.blocks)));
    const answer = (stored) => canvas.applyServerBlocks(stored, { mode: "own" });
    write(canvas, "image", { after: "Milk" });
    await tick(600);
    saves.splice(0).forEach(answer);
    choose(canvas, "image");
    await tick(100); // the way to the server and back; the pick itself has let go of the caret
    assert.equal(saves.length, 1, "the line's removal is one save");
    const next = structuredClone(saves[0]);
    next.splice(next.findIndex((block) => block.id === asked[0].after_id) + 1, 0, { id: "picture", type: "image", src: "", alt: "" });
    saves.splice(0).forEach(answer);
    answer(next);
    await tick(20);
    assert.equal(shown(canvas), "Above | ([x]Milk) | <bpImage> | ([x]Rye bread) | Below");
    assert.equal(canvas._editor.commands.undo(), true, "there is a step to undo");
    const now = shown(canvas);
    for (const each of ["Above", "[x]Milk", "<bpImage>", "/image", "[x]Rye bread", "Below"]) assert.equal(now.split(each).length, 2, `${each} once: ${now}`);
    console.log(`      ${now}`);
  }],
]);
