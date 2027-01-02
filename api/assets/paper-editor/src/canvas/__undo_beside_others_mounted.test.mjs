// Undo and redo take back what this person did. Words somebody else has put among them
// stay, on the page and in what is saved. With nobody else there, each step is the
// ordinary one.
// Run: node src/canvas/__undo_beside_others_mounted.test.mjs
import assert from "node:assert/strict";
import { mount, paragraph, press, run, select, tick, window } from "./__mounted_canvas.mjs";
import { closeHistory } from "@tiptap/pm/history";
import { DEBOUNCE_MS } from "../contract.js";

const saved = () => tick(DEBOUNCE_MS + 40);
const shown = (canvas) => {
  const out = [];
  canvas._editor.state.doc.forEach((node) => out.push(node.textContent));
  return out;
};
const stored = (canvas) => canvas.blocks.map((block) => (block.content || []).map((part) => part.value).join(""));

// Three paragraphs, saved at once; the store's answer comes back as it does in Studio.
async function open(blocks = [paragraph("p1", "one"), paragraph("p2", "two"), paragraph("p3", "three")], after) {
  const canvas = await mount({}, blocks);
  canvas.addEventListener("bp-canvas-ops", () => canvas.applyServerBlocks(structuredClone(canvas.blocks)));
  const editor = canvas._editor;
  const start = (index) => {
    let at = 0;
    editor.state.doc.forEach((_node, offset, i) => { if (i === index) at = offset + 1; });
    return at;
  };
  const at = (index, offset) => start(index) + (offset ?? editor.state.doc.child(index).content.size);
  await after?.(canvas);
  let rev = 7;
  canvas._sawServerBlocks?.(structuredClone(canvas.blocks), rev);
  // What the store holds now, as the page hears of it: `skip` revisions the page never saw.
  const store = (change, skip = 0) => {
    const next = structuredClone(canvas.blocks);
    change(next);
    canvas._sawServerBlocks?.(next, rev += 1 + skip);
    return next;
  };
  return {
    canvas, editor, at,
    // The answer to a save of mine, with what the server did for me in it.
    answer: (change, skip) => {
      editor.view.dom.blur();
      canvas.applyServerBlocks(store(change, skip), { mode: "own", requestId: "mine" });
    },
    // Somebody else's save, that has reached the page and waits behind a save of mine.
    waits: (change) => { store(change); },
    write: (index, text, offset) => { select(canvas, at(index, offset)); editor.view.dispatch(editor.state.tr.insertText(text)); },
    enter: (index) => { select(canvas, at(index)); editor.commands.splitBlock(); },
    // Somebody else's save, as the page gets it.
    theirs: (change) => {
      const next = structuredClone(canvas.blocks);
      editor.view.dom.blur();
      canvas.applyServerBlocks(change(next) || next);
    },
  };
}
const UNDO_NO = "Can't undo this: it has been changed elsewhere since.";
const notice = (p) => p.canvas.querySelector("[data-bp-paste-notice]")?.textContent ?? null;
const text = (value) => (value ? [{ type: "text", value }] : []);
const says = (index, value) => (blocks) => { blocks[index].content = text(value); };

// Undo, redo and undo again: `words` stand there once after each, on the page and stored.
async function there(p, words) {
  const { canvas } = p;
  for (const step of ["undo", "redo", "undo"]) {
    while (canvas.can(step)) assert.equal(canvas[step](), true, step);
    assert.equal(shown(canvas).join("|").split(words).length - 1, 1, `${words} once after ${step}: ${JSON.stringify(shown(canvas))}`);
    await saved();
    assert.deepEqual(stored(canvas), shown(canvas), `stored after ${step}`);
  }
}

await run([
  ["words after mine, when I wrote and pressed Enter in one go", async () => {
    const p = await open();
    p.enter(0);
    p.write(0, "A;");
    await saved();
    p.theirs(says(0, "oneA;C;"));
    p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["oneC;", "two", "three"]);
    p.canvas.redo();
    await there(p, "C;");
    assert.deepEqual(shown(p.canvas), ["oneC;", "two", "three"]);
  }],
  ["a letter in the middle of my word", async () => {
    const p = await open();
    p.write(0, "hello");
    await saved();
    p.theirs(says(0, "oneheXllo"));
    await there(p, "X");
    assert.deepEqual(shown(p.canvas), ["oneX", "two", "three"]);
  }],
  ["two of them, one in each of my paragraphs", async () => {
    const p = await open();
    p.write(0, "mine");
    p.enter(0);
    p.write(1, "also mine");
    await saved();
    p.theirs((blocks) => { says(0, "onemiXne")(blocks); says(1, "also Ymine")(blocks); });
    await there(p, "X");
    await there(p, "Y");
    assert.deepEqual(shown(p.canvas).slice(-2), ["two", "three"]);
  }],
  ["a paragraph between two of mine", async () => {
    const p = await open();
    p.write(0, "x");
    p.enter(0);
    p.write(1, "mine");
    await saved();
    p.theirs((blocks) => { blocks.splice(1, 0, paragraph("b1", "from B")); });
    assert.deepEqual(shown(p.canvas), ["onex", "from B", "mine", "two", "three"]);
    p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["one", "from B", "two", "three"]);
    await saved();
    assert.ok(p.canvas.blocks.some((block) => block.id === "b1"), "it is still their paragraph");
    p.canvas.redo();
    await there(p, "from B");
  }],
  ["words in a paragraph I put in whole", async () => {
    const p = await open();
    p.editor.commands.insertContentAt(p.at(0) + 1, { type: "paragraph", content: [{ type: "text", text: "pasted" }] });
    await saved();
    p.theirs(says(1, "pasted and more"));
    await there(p, " and more");
  }],
  ["a picture's text, in a picture I put in", async () => {
    const p = await open();
    p.editor.commands.insertContentAt(p.at(0) + 1, { type: "bpImage", attrs: { src: "/a.png", alt: "mine" } });
    await saved();
    const at = p.canvas.blocks.findIndex((block) => block.type === "image");
    assert.equal(at, 1, JSON.stringify(p.canvas.blocks));
    p.theirs((blocks) => { blocks[1].alt = "theirs"; });
    p.canvas.undo();
    assert.equal(notice(p), UNDO_NO);
    await saved();
    assert.equal(p.canvas.blocks[1]?.alt, "theirs");
  }],
  ["redo of taking a text away, when they have written in it since", async () => {
    const p = await open();
    p.editor.view.dispatch(p.editor.state.tr.delete(p.at(0, 0), p.at(0)));
    await saved();
    p.canvas.undo();
    await saved();
    p.theirs(says(0, "onXe"));
    p.canvas.redo();
    assert.deepEqual(shown(p.canvas), ["X", "two", "three"]);
    await saved();
    assert.deepEqual(stored(p.canvas), ["X", "two", "three"]);
  }],
  ["I took their words away myself, and undo that and more", async () => {
    const p = await open();
    p.write(0, "hello");
    await saved();
    p.theirs(says(0, "oneheXllo"));
    p.editor.view.dispatch(p.editor.state.tr.delete(p.at(0, 0), p.at(0)));
    assert.deepEqual(shown(p.canvas), ["", "two", "three"]);
    await saved();
    p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["oneheXllo", "two", "three"]);
    p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["oneX", "two", "three"]);
  }],
  ["I took their version instead of mine: a letter we both wrote is theirs", async () => {
    const p = await open();
    p.write(0, "hello");
    const next = structuredClone(p.canvas.blocks);
    next[0].content = text("onejello");
    p.canvas.resolveConflictWithServerBlocks(next);
    assert.equal(shown(p.canvas)[0], "onejello");
    for (const step of ["undo", "redo", "undo"]) {
      while (p.canvas.can(step)) p.canvas[step]();
      assert.match(shown(p.canvas)[0], /jello/, step);
    }
  }],
  ["my own words inside theirs still go", async () => {
    const p = await open();
    p.write(0, "ab");
    p.enter(0);
    await saved();
    p.theirs(says(0, "oneabTHEIRS"));
    p.write(0, "mine", 8);
    assert.equal(shown(p.canvas)[0], "oneabTHEmineIRS");
    p.canvas.undo();
    assert.equal(shown(p.canvas)[0], "oneabTHEIRS");
    p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["oneTHEIRS", "two", "three"]);
  }],
  ["the keys and the browser's own menu do the same", async () => {
    for (const how of ["key", "menu"]) {
      const p = await open();
      p.write(0, "hello");
      await saved();
      p.theirs(says(0, "oneheXllo"));
      if (how === "key") press(p.canvas, "z", { ctrlKey: true, keyCode: 90 });
      else {
        const event = new window.InputEvent("beforeinput", { inputType: "historyUndo", bubbles: true, cancelable: true });
        p.editor.view.dom.dispatchEvent(event);
        assert.equal(event.defaultPrevented, true);
      }
      assert.deepEqual(shown(p.canvas), ["oneX", "two", "three"], how);
      if (how === "menu") {
        await saved();
        p.theirs(says(0, "oneXY"));
        p.editor.view.dom.dispatchEvent(new window.InputEvent("beforeinput", { inputType: "historyRedo", bubbles: true, cancelable: true }));
        assert.equal(shown(p.canvas)[0], "oneheXYllo");
      }
    }
  }],
  ["their words elsewhere change nothing in my undo", async () => {
    const p = await open();
    p.write(0, "A");
    await saved();
    p.theirs(says(2, "three B"));
    let changes = 0;
    p.editor.on("transaction", ({ transaction }) => { if (transaction.docChanged) changes += 1; });
    p.canvas.undo();
    assert.equal(changes, 1, "one ordinary undo");
    assert.deepEqual(shown(p.canvas), ["one", "two", "three B"]);
    p.canvas.redo();
    assert.deepEqual(shown(p.canvas), ["oneA", "two", "three B"]);
  }],
  ["the title of a box I put in, when I set its tone and they wrote the title", async () => {
    const box = { id: "c1", type: "callout", tone: "info", title: "old", content: text("body") };
    const p = await open([box, paragraph("p2", "two")]);
    const set = (attrs) => p.editor.view.dispatch(p.editor.state.tr.setNodeMarkup(0, undefined, { ...p.editor.state.doc.firstChild.attrs, ...attrs }));
    const now = () => { const { title, tone } = p.canvas.blocks[0]; return [title, tone]; };
    set({ tone: "warning" });
    await saved();
    assert.deepEqual(now(), ["old", "warning"]);
    p.theirs((blocks) => { blocks[0].title = "theirs"; });
    for (const [step, tone] of [["undo", "info"], ["redo", "warning"], ["undo", "info"]]) {
      assert.equal(p.canvas[step](), true);
      await saved();
      assert.deepEqual(now(), ["theirs", tone], step);
    }
  }],
  ["the same title, written by both", async () => {
    const p = await open([{ id: "c1", type: "callout", tone: "info", title: "old", content: text("body") }, paragraph("p2", "two")]);
    const set = (title) => p.editor.view.dispatch(p.editor.state.tr.setNodeMarkup(0, undefined, { ...p.editor.state.doc.firstChild.attrs, title }));
    set("mine");
    await saved();
    p.theirs((blocks) => { blocks[0].title = "theirs"; });
    p.canvas.undo();
    await saved();
    assert.equal(p.canvas.blocks[0].title, "theirs");
    // Mine over theirs, on purpose: undo gives theirs back, and stops there.
    set("mine again");
    await saved();
    assert.equal(p.canvas.blocks[0].title, "mine again");
    while (p.canvas.can("undo")) p.canvas.undo();
    await saved();
    assert.equal(p.canvas.blocks[0].title, "theirs");
    while (p.canvas.can("redo")) p.canvas.redo();
    await saved();
    assert.equal(p.canvas.blocks[0].title, "mine again", "redo does what I did last");
  }],
  ["the title of a section, and nothing else", async () => {
    const p = await open([{ id: "s1", type: "section", title: "old", blocks: [paragraph("s1a", "inside")] }, paragraph("p2", "two")]);
    p.editor.view.dispatch(p.editor.state.tr.setNodeMarkup(0, undefined, { ...p.editor.state.doc.firstChild.attrs, title: "mine" }));
    await saved();
    p.theirs((blocks) => { blocks[0].title = "theirs"; });
    for (const step of ["undo", "redo", "undo"]) {
      p.canvas[step]();
      await saved();
      assert.equal(p.canvas.blocks[0].title, "theirs", step);
    }
  }],
  ["the title of a section, and the words in it", async () => {
    const section = { id: "s1", type: "section", title: "old", blocks: [paragraph("s1a", "inside")] };
    const p = await open([section, paragraph("p2", "two")]);
    const node = () => p.editor.state.doc.firstChild;
    p.editor.view.dispatch(p.editor.state.tr.setNodeMarkup(0, undefined, { ...node().attrs, title: "mine" }));
    await saved();
    assert.equal(p.canvas.blocks[0].title, "mine");
    p.theirs((blocks) => { blocks[0].title = "theirs"; blocks[0].blocks[0].content = text("inside and theirs"); });
    p.canvas.undo();
    await saved();
    assert.equal(p.canvas.blocks[0].title, "theirs");
    assert.match(JSON.stringify(p.canvas.blocks[0]), /inside and theirs/);
  }],
  ["I dragged the paragraph with their word in it", async () => {
    const p = await open();
    p.write(0, "hello");
    await saved();
    p.theirs(says(0, "oneheXllo"));
    const { tr, doc } = p.editor.state;
    const node = doc.firstChild;
    tr.delete(0, node.nodeSize).insert(tr.mapping.map(node.nodeSize + doc.child(1).nodeSize), node);
    p.editor.view.dispatch(tr);
    await saved();
    assert.deepEqual(shown(p.canvas), ["two", "oneheXllo", "three"]);
    p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["oneheXllo", "two", "three"]);
    await there(p, "X");
    assert.equal(notice(p), null);
  }],
  ["they wrote in a paragraph after I dragged it: the page says no, and changes nothing", async () => {
    const p = await open();
    const { tr, doc } = p.editor.state;
    const node = doc.firstChild;
    tr.delete(0, node.nodeSize).insert(tr.mapping.map(node.nodeSize + doc.child(1).nodeSize), node);
    p.editor.view.dispatch(tr);
    await saved();
    p.theirs(says(1, "one theirs"));
    const before = p.editor.state.doc;
    p.canvas.undo();
    assert.ok(p.editor.state.doc.eq(before), JSON.stringify(shown(p.canvas)));
    assert.equal(notice(p), UNDO_NO);
    await saved();
    assert.deepEqual(stored(p.canvas), ["two", "one theirs", "three"]);
  }],
  ["taking their words away again with redo", async () => {
    const p = await open();
    p.theirs(says(0, "one theirs"));
    p.editor.view.dispatch(p.editor.state.tr.delete(p.at(0, 0), p.at(0)));
    await saved();
    p.canvas.undo();
    assert.equal(shown(p.canvas)[0], "one theirs");
    p.canvas.redo();
    assert.equal(shown(p.canvas)[0], "");
    p.canvas.undo();
    assert.equal(shown(p.canvas)[0], "one theirs");
    await saved();
    p.theirs(says(0, "one theirs, more"));
    p.canvas.redo();
    assert.equal(shown(p.canvas)[0], ", more");
  }],
  ["a point they added to my list", async () => {
    const item = (id, value) => ({ id, content: text(value) });
    const p = await open([paragraph("p1", "one"), { id: "l1", type: "list", items: [item("i1", "a")] }]);
    select(p.canvas, p.editor.state.doc.content.size - 3);
    p.editor.view.dispatch(p.editor.state.tr.insertText("bc"));
    p.editor.commands.splitListItem("listItem");
    p.editor.view.dispatch(p.editor.state.tr.insertText("mine"));
    await saved();
    const items = p.canvas.blocks[1].items;
    assert.equal(items.length, 2, JSON.stringify(items));
    p.theirs((blocks) => { blocks[1].items.splice(1, 0, item("i9", "theirs")); });
    for (const step of ["undo", "redo", "undo"]) {
      while (p.canvas.can(step)) p.canvas[step]();
      assert.match(JSON.stringify(shown(p.canvas)), /theirs/, step);
      await saved();
      assert.match(JSON.stringify(p.canvas.blocks), /theirs/, step);
    }
  }],
  ["the answer to my own save comes late, and I write on", async () => {
    const run_ = async (late) => {
      const canvas = await mount({}, [paragraph("p1", "one"), paragraph("p2", "two")]);
      canvas.addEventListener("bp-canvas-ops", () => {
        const answer = structuredClone(canvas.blocks);
        if (late) setTimeout(() => canvas.applyServerBlocks(answer), late);
        else canvas.applyServerBlocks(answer);
      });
      const editor = canvas._editor;
      const seen = [];
      const add = async (value, wait) => { editor.view.dispatch(editor.state.tr.insertText(value)); await tick(wait); };
      select(canvas, 4);
      await add("a", DEBOUNCE_MS + 20);
      editor.commands.splitBlock();
      await add("b", 60);
      await add("c", DEBOUNCE_MS + 20);
      await add("d", DEBOUNCE_MS + 300);
      for (const step of ["undo", "redo"]) while (canvas.can(step)) { canvas[step](); seen.push(shown(canvas)); await tick(30); }
      await tick(DEBOUNCE_MS + 300);
      return [seen, shown(canvas), stored(canvas)];
    };
    assert.deepEqual(await run_(250), await run_(0));
  }],
  ["my words come back in their places, many times over", async () => {
    const p = await open();
    p.write(0, " hello");
    await saved();
    p.write(0, " there");
    await saved();
    p.theirs(says(0, "one heXllo thYere"));
    for (let i = 0; i < 4; i++) {
      while (p.canvas.can("undo")) p.canvas.undo();
      assert.deepEqual(shown(p.canvas), ["oneXY", "two", "three"]);
      while (p.canvas.can("redo")) p.canvas.redo();
      assert.deepEqual(shown(p.canvas), ["one heXllo thYere", "two", "three"]);
      await saved();
      assert.deepEqual(stored(p.canvas), shown(p.canvas));
    }
  }],
  ["words in a box I made: my letters go and come back, the box stays", async () => {
    const p = await open();
    select(p.canvas, p.at(0));
    p.canvas.insertBlock("callout");
    p.write(1, "hello");
    await saved();
    p.theirs(says(1, "heXllo"));
    while (p.canvas.can("undo")) p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["one", "X", "two", "three"]);
    assert.equal(p.editor.state.doc.child(1).type.name, "callout");
    while (p.canvas.can("redo")) p.canvas.redo();
    assert.deepEqual(shown(p.canvas), ["one", "heXllo", "two", "three"]);
    await saved();
    assert.deepEqual(stored(p.canvas), ["one", "heXllo", "two", "three"]);
  }],
  ["a section I made, and they write in it twice", async () => {
    const p = await open();
    select(p.canvas, p.at(0));
    p.canvas.insertBlock("section");
    await saved();
    p.theirs((blocks) => { blocks[1].blocks.unshift(paragraph("b1", "first")); });
    p.theirs((blocks) => { blocks[1].blocks[0].content = text("fir and st"); });
    for (const step of ["undo", "redo", "undo"]) {
      while (p.canvas.can(step)) p.canvas[step]();
      assert.match(shown(p.canvas).join("|"), /fir and st/, step);
      await saved();
      assert.equal(JSON.stringify(p.canvas.blocks).split("fir and st").length - 1, 1, step);
    }
  }],
  ["their picture, whose text I changed and then they: one picture, their text", async () => {
    const p = await open();
    p.theirs((blocks) => { blocks.unshift({ id: "b1", type: "image", src: "/a.png", alt: "first" }); });
    p.editor.view.dispatch(p.editor.state.tr.setNodeMarkup(0, undefined, { ...p.editor.state.doc.firstChild.attrs, alt: "mine" }));
    await saved();
    p.theirs((blocks) => { blocks[0].alt = "theirs"; });
    for (const step of ["undo", "redo", "undo"]) {
      while (p.canvas.can(step)) p.canvas[step]();
      await saved();
      assert.deepEqual(p.canvas.blocks.filter((block) => block.type === "image").map((block) => block.alt), ["theirs"], step);
    }
  }],
  ["they removed the paragraph I had moved mine past: never two of mine", async () => {
    const p = await open([paragraph("p1", "one"), paragraph("p2", "two")]);
    const { tr, doc } = p.editor.state;
    p.editor.view.dispatch(tr.delete(0, doc.firstChild.nodeSize).insert(doc.child(1).nodeSize, doc.firstChild));
    await saved();
    p.theirs((blocks) => { blocks.shift(); });
    for (const step of ["undo", "redo", "undo"]) {
      while (p.canvas.can(step)) p.canvas[step]();
      assert.equal(shown(p.canvas).join("|").split("one").length - 1, 1, step);
    }
  }],
  ["they changed how my line looks, and no words: my undo never takes that back in silence", async () => {
    const looks = {
      bold: [(blocks) => { blocks[1].content = [{ type: "strong", children: text("two") }]; }, (blocks) => /strong/.test(JSON.stringify(blocks))],
      "a word less": [(blocks) => { blocks[1].content = text("tw"); }, (blocks) => !/two/.test(JSON.stringify(blocks))],
      heading: [(blocks) => { blocks[1] = { id: "p2", type: "heading", level: 2, text: "two" }; }, (blocks) => blocks.some((block) => block.type === "heading")],
    };
    const acts = {
      quote: (p) => { select(p.canvas, p.at(1)); p.canvas.setBlockStyle("blockquote"); },
      move: (p) => p.canvas.run("moveBlock", { from: 1, to: 0 }),
      write: (p) => p.write(1, " mine", 0),
    };
    for (const [name, [change, holds]] of Object.entries(looks)) for (const [act, run_] of Object.entries(acts)) {
      const p = await open();
      run_(p);
      await saved();
      const index = p.canvas.blocks.findIndex((block) => /two/.test(JSON.stringify(block)));
      p.theirs((blocks) => {
        const line = [blocks[0], blocks[index]];
        change(line);
        blocks[index] = { ...line[1], id: blocks[index].id };
        if (act === "write" && name !== "heading") blocks[index].content.unshift(...text(" mine"));
        if (act === "write" && name === "heading") blocks[index].text = " minetwo";
      });
      assert.ok(holds(p.canvas.blocks), `${name} came in`);
      for (const step of ["undo", "redo", "undo"]) while (p.canvas.can(step)) {
        const before = p.editor.state.doc;
        p.canvas[step]();
        if (notice(p)) assert.ok(p.editor.state.doc.eq(before), `${name}, ${act}`);
        await saved();
        assert.ok(holds(p.canvas.blocks), `${name}, ${act}, ${step}: ${JSON.stringify(p.canvas.blocks)}`);
      }
    }
  }],
 ["their heading, which I made a quote, and they wrote on: it is never torn in two", async () => {
    const p = await open();
    p.editor.view.dispatch(p.editor.state.tr.delete(p.at(2, 0), p.at(2, 1)));
    await saved();
    p.theirs((blocks) => { blocks.unshift({ id: "b1", type: "heading", level: 2, text: "their line" }); });
    select(p.canvas, p.at(0));
    p.canvas.setBlockStyle("blockquote");
    await saved();
    p.theirs(says(0, "their long line"));
    for (const step of ["undo", "redo", "undo"]) {
      while (p.canvas.can(step)) p.canvas[step]();
      assert.equal(shown(p.canvas).filter((line) => line === "their long line").length, 1, `${step}: ${JSON.stringify(shown(p.canvas))}`);
      assert.equal(shown(p.canvas).length, 4, `${step}: ${JSON.stringify(shown(p.canvas))}`);
      await saved();
      assert.ok(p.canvas.blocks.some((block) => block.id === "b1"), "it is still their line");
    }
  }],
  ["my line, moved, and they wrote in it: their letter stays, and mine with it", async () => {
    const p = await open();
    p.write(0, " mine");
    await saved();
    p.canvas.run("moveBlock", { from: 0, to: 1 });
    await saved();
    p.theirs(says(1, "one miXne"));
    while (p.canvas.can("undo")) { p.canvas.undo(); assert.equal(notice(p), UNDO_NO); }
    assert.deepEqual(shown(p.canvas), ["two", "one miXne", "three"]);
  }],
  ["they removed a line I had moved: my undo does not bring it back, and says so", async () => {
    const p = await open();
    p.theirs(says(0, "one theirs"));
    p.canvas.run("moveBlock", { from: 0, to: 2 });
    await saved();
    assert.deepEqual(shown(p.canvas), ["two", "three", "one theirs"]);
    p.theirs((blocks) => { blocks.pop(); });
    p.canvas.undo();
    assert.equal(notice(p), UNDO_NO);
    assert.deepEqual(shown(p.canvas), ["two", "three"]);
    p.write(0, " more");
    p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["two", "three"]);
  }],
  ["my line, made a quote and moved, and they wrote in it: never two of it", async () => {
    const p = await open([{ id: "h1", type: "heading", level: 2, text: "one" }, paragraph("p2", "two"), paragraph("p3", "three")]);
    select(p.canvas, p.at(0));
    p.canvas.setBlockStyle("blockquote");
    await saved();
    p.canvas.run("moveBlock", { from: 0, to: 1 });
    await saved();
    p.theirs(says(1, "one theirs"));
    for (const step of ["undo", "redo", "undo"]) {
      while (p.canvas.can(step)) p.canvas[step]();
      assert.deepEqual(shown(p.canvas), ["two", "one theirs", "three"], step);
      await saved();
      assert.deepEqual(stored(p.canvas), shown(p.canvas), step);
    }
  }],
  ["two lines I made quotes in one go, and theirs between them: it stays between them", async () => {
    const p = await open([{ id: "c1", type: "callout", tone: "info", content: text("one") }, paragraph("p2", "two"), paragraph("p3", "three")]);
    select(p.canvas, p.at(0));
    p.canvas.setBlockStyle("blockquote");
    select(p.canvas, p.at(1));
    p.canvas.setBlockStyle("blockquote");
    await saved();
    p.theirs((blocks) => { blocks.splice(1, 0, paragraph("b1", "from B")); });
    for (const step of ["undo", "redo", "undo"]) {
      while (p.canvas.can(step)) p.canvas[step]();
      assert.deepEqual(shown(p.canvas), ["one", "from B", "two", "three"], step);
    }
  }],
  ["my new line, they write in it and then make it a heading: their word stays", async () => {
    const p = await open();
    p.editor.commands.insertContentAt(p.at(0) + 1, { type: "paragraph", content: [{ type: "text", text: "pasted" }] });
    await saved();
    p.theirs(says(1, "pasXted"));
    p.theirs((blocks) => { blocks[1] = { id: blocks[1].id, type: "heading", level: 2, text: "pasXted" }; });
    for (const [step, line] of [["undo", "X"], ["redo", "pasXted"], ["undo", "X"]]) {
      while (p.canvas.can(step)) p.canvas[step]();
      assert.deepEqual(shown(p.canvas), ["one", line, "two", "three"], step);
    }
  }],
  ["my new line, which they made a heading: my words go and come back, the heading is theirs", async () => {
    const p = await open();
    p.editor.commands.insertContentAt(p.at(0) + 1, { type: "paragraph", content: [{ type: "text", text: "pasted" }] });
    await saved();
    p.theirs((blocks) => { blocks[1] = { id: blocks[1].id, type: "heading", level: 2, text: "pasted" }; });
    for (const [step, line] of [["undo", ""], ["redo", "pasted"], ["undo", ""]]) {
      while (p.canvas.can(step)) p.canvas[step]();
      assert.equal(notice(p), null);
      assert.deepEqual(shown(p.canvas), ["one", line, "two", "three"], step);
      assert.equal(p.editor.state.doc.child(1).type.name, "heading", step);
    }
  }],
  ["a step that can't be undone leaves the way open to the one before it", async () => {
    const p = await open();
    p.write(2, " first");
    await saved();
    const { tr, doc } = p.editor.state;
    p.editor.view.dispatch(tr.delete(0, doc.firstChild.nodeSize).insert(doc.child(1).nodeSize, doc.firstChild));
    await saved();
    p.theirs(says(1, "one theirs"));
    p.canvas.undo();
    assert.equal(notice(p), UNDO_NO);
    assert.deepEqual(shown(p.canvas), ["two", "one theirs", "three first"]);
    p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["two", "one theirs", "three"]);
    p.canvas.redo();
    assert.deepEqual(shown(p.canvas), ["two", "one theirs", "three first"]);
  }],
  ["a quote I made of a line they then wrote in: never two of the line", async () => {
    const p = await open();
    select(p.canvas, p.at(0));
    p.canvas.setBlockStyle("blockquote");
    await saved();
    p.theirs(says(0, "one theirs"));
    await there(p, " theirs");
    assert.equal(shown(p.canvas).join("|").split("one").length - 1, 1);
  }],
  ["my letters that look like theirs", async () => {
    const p = await open();
    p.theirs(says(0, "onee"));
    p.editor.view.dispatch(p.editor.state.tr.delete(p.at(0, 3), p.at(0, 4)));
    await saved();
    p.write(1, " hello there");
    await saved();
    for (let i = 0; i < 3; i++) {
      p.canvas.undo();
      assert.deepEqual(shown(p.canvas), ["one", "two", "three"]);
      p.canvas.redo();
      assert.deepEqual(shown(p.canvas), ["one", "two hello there", "three"]);
    }
  }],
  ["a step that stayed in one paper is no matter of the next paper", async () => {
    const other = await open();
    select(other.canvas, other.at(0));
    other.canvas.setBlockStyle("blockquote");
    await saved();
    other.theirs(says(0, "one theirs"));
    other.canvas.undo();
    assert.equal(notice(other), UNDO_NO);
    const p = await open();
    p.write(0, "hello");
    await saved();
    p.editor.view.dispatch(p.editor.state.tr.addMark(p.at(1, 0), p.at(1), p.editor.schema.marks.bold.create()));
    await saved();
    p.theirs(says(2, "three B"));
    while (p.canvas.can("undo")) p.canvas.undo();
    assert.equal(notice(p), null);
    assert.deepEqual(shown(p.canvas), ["one", "two", "three B"]);
    assert.equal(p.editor.state.doc.child(1).rangeHasMark(0, 3, p.editor.schema.marks.bold), false);
  }],
  ["alone: my own table comes back drawn as another box, and nobody else is named", async () => {
    const p = await open([{ id: "t1", type: "table", head: [text("a")], rows: [[text("b")]] }, paragraph("p2", "two")]);
    const table = () => p.editor.state.doc.firstChild;
    p.editor.view.dispatch(p.editor.state.tr.delete(1 + table().child(0).nodeSize, 1 + table().content.size));
    await saved();
    p.write(1, " more");
    await saved();
    p.theirs(() => {}); // the same blocks once more; nobody has changed them
    assert.equal(table().type.name, "bpOpaque");
    while (p.canvas.can("undo")) p.canvas.undo();
    assert.equal(notice(p), null);
    assert.equal(shown(p.canvas)[1], "two");
  }],
  ...["quote", "moved"].flatMap((what) => ["a picture", "a picture, and the lines after it go on in the next canvas"].map((how) =>
    [`alone: my line ${what === "quote" ? "made a quote" : "moved"}, then ${how}, put in by the server`, async () => {
      const p = await open();
      if (what === "quote") {
        select(p.canvas, p.at(0));
        p.canvas.setBlockStyle("blockquote");
      } else p.canvas.run("moveBlock", { from: 0, to: 1 });
      await saved();
      const at = shown(p.canvas).indexOf("one") + 1;
      if (how === "a picture") p.answer((blocks) => { blocks.splice(at, 0, { id: "i1", type: "image", src: "", alt: "" }); });
      else p.answer((blocks) => { blocks.splice(at); });
      const line = () => {
        const out = [];
        p.editor.state.doc.forEach((node) => { if (node.type.name !== "bpImage") out.push(`${node.type.name}:${node.textContent}`); });
        return out;
      };
      const before = line();
      assert.equal(p.canvas.undo(), true);
      assert.equal(notice(p), null);
      assert.notDeepEqual(line(), before);
      assert.ok(line().includes("paragraph:one"), JSON.stringify(line()));
      p.canvas.redo();
      assert.equal(notice(p), null);
      assert.deepEqual(line(), before);
    }])),
  ["alone: lines that went on to the next canvas are nobody else's, though nothing of mine is left to undo here", async () => {
    const p = await open();
    p.write(2, " more");
    await saved();
    p.answer((blocks) => { blocks.splice(1); });
    p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["one"]);
    assert.equal(notice(p), null);
  }],
  ...["quote", "moved"].flatMap((what) => [0, 1].map((under) =>
    [`my line ${what === "quote" ? "made a quote" : "moved"}, and their new line just ${under ? "under" : "over"} it`, async () => {
      const p = await open();
      p.write(0, " mine");
      await saved();
      if (what === "quote") {
        select(p.canvas, p.at(0));
        p.canvas.setBlockStyle("blockquote");
      } else p.canvas.run("moveBlock", { from: 0, to: 1 });
      await saved();
      p.theirs((blocks) => { blocks.splice(shown(p.canvas).indexOf("one mine") + under, 0, paragraph("b1", "from B")); });
      const there_ = shown(p.canvas);
      p.canvas.undo();
      assert.equal(notice(p), null);
      assert.equal(p.editor.state.doc.child(shown(p.canvas).indexOf("one mine")).type.name, "paragraph");
      p.canvas.undo();
      assert.equal(notice(p), null);
      assert.deepEqual([...shown(p.canvas)].sort(), ["from B", "one", "three", "two"]);
      if (what === "quote") assert.deepEqual(shown(p.canvas), under ? ["one", "from B", "two", "three"] : ["from B", "one", "two", "three"]);
      while (p.canvas.can("redo")) p.canvas.redo();
      assert.deepEqual(shown(p.canvas), there_);
      await saved();
      assert.deepEqual(stored(p.canvas), shown(p.canvas));
    }])),
  ...["yes", "other"].map((word) =>
    [`they write "${word}" in my empty line, while a line on the page says "yes"`, async () => {
      const p = await open([paragraph("p1", "yes"), paragraph("p2", "two"), paragraph("p3", "three")]);
      p.enter(1);
      await saved();
      assert.deepEqual(shown(p.canvas), ["yes", "two", "", "three"]);
      // Their word waits while I write on; it comes in with the answer to my own save.
      p.waits(says(2, word));
      p.write(3, " x");
      await saved();
      p.answer(says(2, word));
      assert.deepEqual(shown(p.canvas), ["yes", "two", word, "three x"]);
      while (p.canvas.can("undo")) p.canvas.undo();
      assert.deepEqual(shown(p.canvas), ["yes", `two${word}`, "three"]); // my Enter goes, their word stays
    }]),
  ["they emptied my line, while another line on the page is empty: the words do not come back in silence", async () => {
    const p = await open([paragraph("p1", "one"), paragraph("p2", ""), paragraph("p3", "three")]);
    select(p.canvas, p.at(0));
    p.canvas.setBlockStyle("blockquote");
    await saved();
    p.waits((blocks) => { blocks[0].content = []; });
    p.write(2, " x");
    await saved();
    p.answer((blocks) => { blocks[0].content = []; });
    p.canvas.undo();
    p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["", "", "three"]);
    assert.equal(notice(p), UNDO_NO);
  }],
  ["an answer that skips a revision: what is new in it can be somebody else's", async () => {
    const p = await open([paragraph("p1", "yes"), paragraph("p2", "two"), paragraph("p3", "three")]);
    p.enter(1);
    await saved();
    p.answer(says(2, "yes"), 1);
    p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["yes", "twoyes", "three"]);
  }],
  ...[1, 3].map((times) => [`they take their word away and put it back, ${times} time(s), and I undo it all`, async () => {
    const p = await open();
    p.write(0, " this is my sentence");
    await saved();
    p.theirs(says(0, "one this is REALLY my sentence"));
    p.write(2, "!");
    await saved();
    p.answer(() => {});
    for (let i = 0; i < times; i++) {
      p.theirs(says(0, "one this is my sentence"));
      p.theirs(says(0, "one this is REALLY my sentence"));
    }
    while (p.canvas.can("undo")) p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["oneREALLY ", "two", "three"]);
    await saved();
    assert.deepEqual(stored(p.canvas), shown(p.canvas));
  }]),
  ...[
    ["a smiley with the same first half", "so \u{1F600} nice", "so \u{1F60D} nice", "\u{1F60D}"],
    ["a family made larger", "so \u{1F468}\u200D\u{1F469}\u200D\u{1F467} nice", "so \u{1F468}\u200D\u{1F469}\u200D\u{1F466} nice", "\u{1F468}\u200D\u{1F469}\u200D\u{1F466}"],
    ["another skin", "so \u{1F44D}\u{1F3FB} nice", "so \u{1F44D}\u{1F3FF} nice", "\u{1F44D}\u{1F3FF}"],
    ["a skin put on my hand", "so \u{1F44D} nice", "so \u{1F44D}\u{1F3FF} nice", "\u{1F44D}\u{1F3FF}"],
    ["another flag", "so \u{1F1F3}\u{1F1F4} nice", "so \u{1F1F3}\u{1F1F1} nice", "\u{1F1F3}\u{1F1F1}"],
    ["an accent put on my letter", "so cafe nice", "so cafe\u0301 nice", "e\u0301"],
  ].map(([name, mine, now, sign]) => [`half a sign is never left: ${name}`, async () => {
    const p = await open();
    p.write(0, ` ${mine}`);
    await saved();
    p.theirs(says(0, `one ${now}`));
    for (const step of ["undo", "redo", "undo"]) {
      p.canvas[step]();
      const [line] = shown(p.canvas);
      assert.equal(line, step === "undo" ? `one${sign}` : `one ${now}`, step);
      assert.ok(line.isWellFormed?.() ?? true);
      await saved();
      assert.deepEqual(stored(p.canvas), shown(p.canvas));
    }
  }]),
  ["they write one letter after my new line, I write on just before it, and they make it a heading", async () => {
    const p = await open();
    p.editor.commands.insertContentAt(p.at(0) + 1, { type: "paragraph", content: [{ type: "text", text: "mine" }] });
    await saved();
    p.theirs(says(1, "mineX"));
    p.write(1, " more", "mine".length);
    await saved();
    p.theirs((blocks) => { blocks[1] = { id: blocks[1].id, type: "heading", level: 2, text: "mine moreX" }; });
    while (p.canvas.can("undo")) p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["one", "X", "two", "three"]);
    await saved();
    assert.deepEqual(p.canvas.blocks.map(({ type }) => type), ["paragraph", "heading", "paragraph", "paragraph"]);
  }],
  ["they write in my new line, I make it a quote, they take out a letter of mine, and I undo it all", async () => {
    const p = await open();
    p.editor.commands.insertContentAt(p.at(0) + 1, { type: "paragraph", content: [{ type: "text", text: "mine" }] });
    await saved();
    p.theirs(says(1, "miXne"));
    select(p.canvas, p.at(1));
    p.canvas.setBlockStyle("blockquote");
    await saved();
    p.theirs(says(1, "iXne"));
    p.canvas.undo();
    assert.equal(notice(p), UNDO_NO);
    while (p.canvas.can("undo")) p.canvas.undo();
    assert.equal(shown(p.canvas).join("|").split("X").length - 1, 1, JSON.stringify(shown(p.canvas)));
    await saved();
    assert.deepEqual(stored(p.canvas), shown(p.canvas));
  }],
  ...[0, 1].map((again) => [`my words in a line I moved${again ? " twice" : ""} and they wrote in: every undo that leaves them there says so`, async () => {
    const p = await open();
    const said = [];
    const show = p.canvas._showHTMLPasteNotice.bind(p.canvas);
    p.canvas._showHTMLPasteNotice = (message) => { said.push(message); show(message); };
    p.write(0, " mine");
    await saved();
    p.write(1, " more");
    await saved();
    p.canvas.run("moveBlock", { from: 0, to: 2 });
    await saved();
    p.theirs(says(2, "one mineX"));
    if (again) p.canvas.run("moveBlock", { from: 2, to: 0 });
    await saved();
    const presses = [];
    while (p.canvas.can("undo")) {
      const [before, told] = [p.editor.state.doc, said.length];
      p.canvas.undo();
      presses.push(p.editor.state.doc.eq(before) ? `stays, told ${said.length - told}` : "undone");
    }
    assert.deepEqual(presses, [...(again ? ["undone"] : []), "stays, told 1", "undone", "stays, told 1"]);
    assert.deepEqual(shown(p.canvas), ["two", "three", "one mineX"]);
    assert.ok(said.every((message) => message === UNDO_NO));
  }]),
  ["words I took out from a line and into a section, and they empty what is left: the undo that brings nothing back says so", async () => {
    const section = { id: "s1", type: "section", title: "S", blocks: [paragraph("c1", "first"), paragraph("c2", "second")] };
    const p = await open([paragraph("p1", "one"), section, paragraph("p3", "three")]);
    p.editor.view.dispatch(p.editor.state.tr.delete(2, 9));
    await saved();
    const inSection = (change) => p.theirs((blocks) => { change(blocks.find(({ type }) => type === "section").blocks); });
    p.theirs(says(0, ""));
    inSection((lines) => { lines[0].content = []; });
    p.write(p.editor.state.doc.childCount - 1, "x");
    await saved();
    p.theirs((blocks) => { blocks.at(-1).content = text("threexB"); });
    p.canvas.undo(); // the x
    assert.equal(notice(p), null);
    inSection((lines) => { lines.splice(1, 0, paragraph("b1", "from B")); });
    const before = p.editor.state.doc;
    p.canvas.undo();
    assert.ok(p.editor.state.doc.eq(before), JSON.stringify(shown(p.canvas)));
    assert.equal(notice(p), UNDO_NO);
  }],
  ["they remove one of my two new lines, and the page is laid anew: an undo that does nothing says so", async () => {
    const p = await open([{ id: "t1", type: "table", head: [text("a"), text("b")], rows: [[text("c"), text("d")]] }]);
    const line = (words) => ({ type: "paragraph", content: [{ type: "text", text: words }] });
    p.editor.commands.insertContentAt(p.editor.state.doc.content.size, [line("mine"), line("mine too")]);
    let cell = null; // two cells of the table made one, which the page sets right when it is saved
    p.editor.state.doc.descendants((node, pos) => { if (node.type.name === "bpTableCell" && node.textContent === "d") cell = pos; });
    if (cell != null) p.editor.view.dispatch(p.editor.state.tr.delete(cell - 1, cell + 1));
    await saved();
    p.theirs((blocks) => { blocks.pop(); });
    while (p.canvas.can("undo")) {
      const before = p.editor.state.doc;
      const told = [];
      const show = p.canvas._showHTMLPasteNotice.bind(p.canvas);
      p.canvas._showHTMLPasteNotice = (message) => { told.push(message); show(message); };
      p.canvas.undo();
      delete p.canvas._showHTMLPasteNotice;
      if (p.editor.state.doc.eq(before)) assert.deepEqual(told, [UNDO_NO], JSON.stringify(shown(p.canvas)));
    }
  }],
  ["my new line, they empty it and take that back: the undo leaves my words there, and says so", async () => {
    const p = await open();
    p.enter(0);
    p.write(1, "mine");
    await saved();
    p.theirs(says(1, ""));
    p.theirs(says(1, "mine"));
    assert.deepEqual(shown(p.canvas), ["one", "mine", "two", "three"]);
    p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["one", "mine", "two", "three"]);
    assert.equal(notice(p), UNDO_NO);
    assert.equal(p.canvas.can("undo"), false);
  }],
  ["they take out a part of my words and take that back: the undo leaves them all, and says so", async () => {
    const p = await open();
    p.write(0, "mine");
    await saved();
    p.theirs(says(0, "onemi"));
    p.theirs(says(0, "onemine"));
    p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["onemine", "two", "three"]);
    assert.equal(notice(p), UNDO_NO);
    assert.equal(p.canvas.can("undo"), false);
  }],
  ["they write at three places in my word in one go: the undo leaves it all, and says so", async () => {
    const p = await open();
    p.write(0, "mine");
    await saved();
    p.theirs(says(0, "onemXiYnZe"));
    p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["onemXiYnZe", "two", "three"]);
    assert.equal(notice(p), UNDO_NO);
  }],
  ["I break my line in my own word, and they make the second half a heading: no undo leaves half of my word without a word", async () => {
    const p = await open();
    p.write(0, " mine");
    p.editor.view.dispatch(closeHistory(p.editor.state.tr));
    select(p.canvas, p.at(0, 6));
    p.editor.commands.splitBlock();
    await saved();
    assert.deepEqual(shown(p.canvas), ["one mi", "ne", "two", "three"]);
    p.theirs((blocks) => { blocks[1] = { id: blocks[1].id, type: "heading", level: 2, text: "ne" }; });
    for (let press = 0; press < 5 && p.canvas.can("undo"); press++) {
      p.canvas._clearHTMLPasteNotice();
      p.canvas.undo();
      if (shown(p.canvas).join("").includes("ne", 3)) assert.equal(notice(p), UNDO_NO, JSON.stringify(shown(p.canvas)));
    }
    assert.equal(p.canvas.can("undo"), false);
  }],
  ["a letter I typed and deleted at once does not come up when they have taken my word out", async () => {
    const p = await open();
    p.write(0, "minx");
    p.editor.view.dispatch(p.editor.state.tr.delete(p.at(0) - 1, p.at(0)));
    await saved();
    p.theirs(says(0, "one"));
    p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["one", "two", "three"]);
    assert.equal(notice(p), UNDO_NO);
  }],
  ["I write over a word, and they take mine out: the undo brings the old word back", async () => {
    const p = await open([paragraph("p1", "one old"), paragraph("p2", "two")]);
    const { state, view } = p.editor;
    view.dispatch(state.tr.insertText("mine", p.at(0, 4), p.at(0, 7)));
    await saved();
    p.theirs(says(0, "one "));
    p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["one old", "two"]);
    assert.equal(notice(p), null);
  }],
  ["they write another word over mine: my undo takes what is left of mine", async () => {
    const p = await open();
    p.write(0, " and mine");
    await saved();
    p.theirs(says(0, "one and yours too"));
    p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["oneyours too", "two", "three"]);
    assert.equal(notice(p), null);
  }],
  ["they write in my word, take that back and do it once more: my undo takes my letters, and theirs stay", async () => {
    const p = await open();
    p.write(0, "mine");
    await saved();
    for (const words of ["onemiXne", "onemine", "onemiXne"]) p.theirs(says(0, words));
    p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["oneX", "two", "three"]);
    assert.equal(notice(p), null);
  }],
  ["my new line, and they empty it: the undo takes the line away", async () => {
    const p = await open();
    p.enter(0);
    p.write(1, "mine");
    await saved();
    p.theirs(says(1, ""));
    p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["one", "two", "three"]);
    assert.equal(notice(p), null);
  }],
  ["Enter in the empty first point of my list, and they put a picture under it: the undo says no, and those before it go on", async () => {
    const item = (value) => ({ content: text(value), checked: false });
    const p = await open([{ id: "l1", type: "list", ordered: false, task: true, items: [item(""), item("milk")] }]);
    const line = (at) => { select(p.canvas, at); };
    line(p.editor.state.doc.content.size - 3);
    p.editor.view.dispatch(p.editor.state.tr.insertText("oat"));
    line(3);
    assert.equal(p.editor.commands.enter(), true);
    assert.equal(p.editor.state.doc.child(0).type.name, "paragraph", JSON.stringify(shown(p.canvas)));
    await saved();
    p.theirs((blocks) => { blocks.splice(1, 0, { id: "b1", type: "image", src: "/b.png", alt: "theirs" }); });
    const words = () => p.editor.state.doc.textContent;
    assert.match(words(), /oat/);
    p.canvas.undo();
    assert.equal(notice(p), UNDO_NO);
    assert.equal(p.canvas.querySelector("[data-bp-text-boundary]"), null, "one message, not two");
    for (let press = 0; press < 5 && p.canvas.can("undo"); press++) p.canvas.undo();
    assert.equal(p.canvas.can("undo"), false, "a step that can't be undone leaves the history");
    assert.equal(words(), "milk");
    await saved();
    assert.equal(p.canvas.blocks.find((block) => block.id === "b1")?.alt, "theirs");
  }],
  // They drag a line to another place.
  ...Object.entries({
    "I wrote in it": (p) => p.write(0, " mine"),
    "I made it a quote": (p) => { select(p.canvas, p.at(0)); p.canvas.setBlockStyle("blockquote"); },
    "I made it a heading": (p) => { select(p.canvas, p.at(0)); p.canvas.setBlockStyle("h2"); },
    "I made it a list": (p) => { select(p.canvas, p.at(0)); p.canvas.toggleList("bullet"); },
    "I joined the next line to it": (p) => { select(p.canvas, p.at(1, 0)); press(p.canvas, "Backspace", { keyCode: 8 }); },
    "I took a word out of it": (p) => p.editor.view.dispatch(p.editor.state.tr.delete(p.at(0, 1), p.at(0))),
    "I had moved it": (p) => p.canvas.run("moveBlock", { from: 0, to: 1 }),
  }).flatMap(([name, change]) => [false, true].map((wrote) => [
    `they move a line, ${name}${wrote ? ", and they had written elsewhere" : ""}: the undo says no, and nothing is there twice`, async () => {
      const p = await open();
      if (wrote) p.theirs(says(2, "three theirs"));
      change(p);
      await saved();
      const id = p.canvas.blocks.find((block) => /"(value|text)":"o/.test(JSON.stringify(block))).id;
      p.theirs((blocks) => { blocks.push(blocks.splice(blocks.findIndex((block) => block.id === id), 1)[0]); });
      const before = p.editor.state.doc;
      assert.equal(before.lastChild.attrs.bpId, id);
      p.canvas.undo();
      assert.ok(p.editor.state.doc.eq(before), JSON.stringify(shown(p.canvas)));
      assert.equal(notice(p), UNDO_NO);
      assert.equal(p.canvas.can("undo"), false);
      await saved();
      assert.deepEqual(stored(p.canvas).length, before.childCount);
    }])),
  ["they move a line, and I had written in the others: my undo works there, and says nothing", async () => {
    const p = await open();
    p.write(0, " mine");
    p.editor.view.dispatch(closeHistory(p.editor.state.tr));
    p.write(1, " too");
    await saved();
    p.theirs((blocks) => { blocks.unshift(blocks.pop()); });
    assert.deepEqual(shown(p.canvas), ["three", "one mine", "two too"]);
    p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["three", "one mine", "two"]);
    p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["three", "one", "two"]);
    p.canvas.redo();
    p.canvas.redo();
    assert.deepEqual(shown(p.canvas), ["three", "one mine", "two too"]);
    assert.equal(notice(p), null);
    await saved();
    assert.deepEqual(stored(p.canvas), shown(p.canvas));
  }],
  ["they move one of two lines I wrote in one go: the undo says no, not half of it", async () => {
    const p = await open();
    p.editor.view.dispatch(p.editor.state.tr.insertText(" too", p.at(1)).insertText(" mine", p.at(0)));
    await saved();
    p.theirs((blocks) => { blocks.push(blocks.shift()); });
    p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["two too", "three", "one mine"]);
    assert.equal(notice(p), UNDO_NO);
  }],
  ["they move their line in between two of mine: mine go and come back, theirs stays", async () => {
    const p = await open();
    p.theirs((blocks) => { blocks.push(paragraph("t1", "theirs")); });
    p.enter(0);
    p.write(1, "mine1");
    p.enter(1);
    p.write(2, "mine2");
    await saved();
    p.theirs((blocks) => { blocks.splice(2, 0, blocks.pop()); });
    assert.deepEqual(shown(p.canvas), ["one", "mine1", "theirs", "mine2", "two", "three"]);
    p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["one", "theirs", "two", "three"]);
    p.canvas.redo();
    assert.deepEqual(shown(p.canvas), ["one", "mine1", "theirs", "mine2", "two", "three"]);
    await there(p, "theirs");
  }],
  ["they move the line I stand in: the caret goes with it", async () => {
    const p = await open(undefined, (canvas) => { canvas.liveRemote = true; });
    const { canvas, editor } = p;
    editor.view.dom.focus();
    assert.equal(editor.isFocused, true);
    select(canvas, p.at(0, 2));
    const next = structuredClone(canvas.blocks);
    next.push(next.shift());
    canvas.applyServerBlocks(next);
    assert.deepEqual(shown(canvas), ["two", "three", "one"]);
    assert.equal(editor.state.selection.from, p.at(2, 2));
  }],
  // I have not saved, they change the same line, and I take their version ("Use latest").
  ...Object.entries({
    "I took out a word in the middle, they wrote at the end": [(p, del) => del(10, 16), "the quick brown fox jumps high"],
    "I took out a word at the end, they wrote at the start": [(p, del) => del(19, 25), "Look, the quick brown fox jumps"],
    "I took out a word, they wrote beside it": [(p, del) => del(10, 16), "the quick brown and red fox jumps"],
    "I took out a word, they mended a letter in it": [(p, del) => del(10, 16), "the quick brawn fox jumps"],
    "I wrote a word and took out one after it": [(p, del) => { p.write(0, "very ", 4); p.editor.view.dispatch(closeHistory(p.editor.state.tr)); del(15, 21); }, "the quick brown fox jumps high"],
    "I wrote over a word": [(p) => { select(p.canvas, p.at(0, 10), p.at(0, 15)); p.editor.view.dispatch(p.editor.state.tr.insertText("red")); }, "the quick brown fox jumps high"],
    "I took out a word and wrote before it": [(p, del) => { del(10, 16); p.editor.view.dispatch(closeHistory(p.editor.state.tr)); p.write(0, "Z", 3); }, "the quick brown fox jumps high"],
    "I emptied the line": [(p, del) => del(0, 25), "the quick brown fox jumps high"],
    "I took out words across two lines": [(p) => { select(p.canvas, p.at(0, 20), p.at(1, 2)); p.editor.commands.deleteSelection(); }, "the quick brown fox jumps high"],
  }).map(([name, [mine, theirWords]]) => [`Use latest, ${name}: no undo puts a word in twice, and each says no`, async () => {
    const p = await open([paragraph("p1", "the quick brown fox jumps"), paragraph("p2", "two"), paragraph("p3", "three")]);
    mine(p, (from, to) => p.editor.view.dispatch(p.editor.state.tr.delete(p.at(0, from), p.at(0, to))));
    const next = structuredClone(p.canvas.blocks);
    next[0].content = text(theirWords);
    p.canvas.resolveConflictWithServerBlocks(next);
    const latest = [theirWords, "two", "three"];
    assert.deepEqual(shown(p.canvas), latest);
    for (let press = 0; press < 5 && p.canvas.can("undo"); press++) {
      p.canvas._clearHTMLPasteNotice();
      p.canvas.undo();
      assert.deepEqual(shown(p.canvas), latest);
      assert.equal(notice(p), UNDO_NO);
    }
    assert.equal(p.canvas.can("undo"), false);
    while (p.canvas.can("redo")) p.canvas.redo();
    await saved();
    assert.deepEqual(stored(p.canvas), latest);
  }]),
  ["Use latest, and words of that line I had taken out and saved before: they come back, and those I had not saved do not", async () => {
    const p = await open([paragraph("p1", "the quick brown fox jumps"), paragraph("p2", "two")]);
    const del = (from, to) => p.editor.view.dispatch(p.editor.state.tr.delete(p.at(0, from), p.at(0, to)));
    del(0, 4);
    await saved();
    p.editor.view.dispatch(closeHistory(p.editor.state.tr));
    del(6, 12);
    const next = structuredClone(p.canvas.blocks);
    next[0].content = text("quick brown fox jumps high");
    p.canvas.resolveConflictWithServerBlocks(next);
    p.canvas.undo();
    assert.equal(shown(p.canvas)[0], "quick brown fox jumps high");
    assert.equal(notice(p), UNDO_NO);
    p.canvas.undo();
    assert.equal(shown(p.canvas)[0], "the quick brown fox jumps high");
  }],
  ["Use latest, and a space of that line I had taken out and saved before: it comes back", async () => {
    const p = await open([paragraph("p1", "one two three"), paragraph("p2", "two")]);
    p.editor.view.dispatch(p.editor.state.tr.delete(p.at(0, 3), p.at(0, 4)));
    await saved();
    p.editor.view.dispatch(closeHistory(p.editor.state.tr));
    p.write(0, " mine");
    const next = structuredClone(p.canvas.blocks);
    next[0].content = text("theirs onetwo three");
    p.canvas.resolveConflictWithServerBlocks(next);
    p.canvas.undo();
    assert.equal(notice(p), UNDO_NO);
    p.canvas.undo();
    assert.equal(shown(p.canvas)[0], "theirs one two three");
  }],
  // I take a word out and join the line to the one above, and it is saved. They write in that line, I have
  // something not saved in the last line or in the same one, and I take their version.
  ...["in one go", "in one go, and more of the line above", "one after the other"].flatMap((way) => [2, 0].map((mine) =>
    [`Use latest, and a word and its line break I had taken out ${way}, with something not saved in ${mine ? "another" : "the same"} line: both come back`, async () => {
      for (const theirs of [(line) => `Theirs ${line}`, (line) => `${line} theirs`, (line) => line.replace("to all", "to us all")]) for (const wrote of [false, true]) {
        const p = await open([paragraph("p1", "We meet at nine."), paragraph("p2", "Bring coffee to all."), paragraph("p3", "Thanks."), paragraph("p4", "Regards Kim")]);
        const pause = async () => { await saved(); p.editor.view.dispatch(closeHistory(p.editor.state.tr)); };
        p.editor.view.dispatch(p.editor.state.tr.delete(p.at(1, 0), p.at(1, 6)));
        if (way === "one after the other") await pause();
        select(p.canvas, p.at(1, 0));
        press(p.canvas, "Backspace", { keyCode: 8 });
        if (way.includes("more")) p.editor.view.dispatch(p.editor.state.tr.delete(p.at(0, 14), p.at(0, 16)));
        await pause();
        assert.equal(shown(p.canvas).length, 3);
        if (wrote) p.theirs(says(1, "Thanks a lot."));
        p.write(mine, " MINE", mine ? undefined : 2);
        const next = structuredClone(p.canvas.blocks);
        says(0, theirs(next[0].content[0].value))(next);
        if (mine) says(2, "Regards Kim and Bo")(next);
        p.canvas.resolveConflictWithServerBlocks(next);
        while (p.canvas.can("undo")) p.canvas.undo();
        const [first, second] = theirs("We meet at nine.|Bring coffee to all.").split("|");
        assert.deepEqual(shown(p.canvas), [first, second, wrote ? "Thanks a lot." : "Thanks.", mine ? "Regards Kim and Bo" : "Regards Kim"]);
      }
    }])),
  ["Use latest, a join I had not saved, and they write first in the line that came back: my undo makes no empty line", async () => {
    const p = await open();
    const next = structuredClone(p.canvas.blocks);
    select(p.canvas, p.at(1, 0));
    press(p.canvas, "Backspace", { keyCode: 8 });
    next[2].content = text("their three");
    p.canvas.resolveConflictWithServerBlocks(next);
    p.theirs(says(1, "theirs two"));
    p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["one", "theirs two", "their three"]);
    assert.equal(notice(p), UNDO_NO);
  }],
  ["Use latest for a line I had made a heading: my undo makes it an ordinary line, with their words", async () => {
    const p = await open();
    select(p.canvas, p.at(0));
    p.editor.commands.toggleHeading({ level: 2 });
    await saved();
    p.editor.view.dispatch(closeHistory(p.editor.state.tr));
    p.write(0, " mine");
    const next = structuredClone(p.canvas.blocks);
    const line = next[0];
    if (line.content) line.content = text("theirs one"); else line.text = "theirs one";
    p.canvas.resolveConflictWithServerBlocks(next);
    while (p.canvas.can("undo")) p.canvas.undo();
    assert.equal(p.editor.state.doc.child(0).type.name, "paragraph");
    assert.equal(shown(p.canvas)[0], "theirs one");
  }],
  ["Use latest in one line does not stop my undo in another, also after an undo of mine", async () => {
    const p = await open();
    p.write(1, " mine words");
    await saved();
    p.editor.view.dispatch(closeHistory(p.editor.state.tr));
    p.editor.view.dispatch(p.editor.state.tr.delete(p.at(1, 8), p.at(1)));
    await saved();
    p.theirs(says(0, "one theirs"));
    p.canvas.undo();
    await saved();
    p.write(2, " CCC");
    const next = structuredClone(p.canvas.blocks);
    next[2].content = text("their three");
    p.canvas.resolveConflictWithServerBlocks(next);
    while (p.canvas.can("undo")) p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["one theirs", "two", "their three"]);
  }],
  ...[
    ["a point of a list", { id: "x1", type: "list", ordered: false, items: [text("milk"), text("egg"), text("cheese")] }, (block) => { block.items[2] = text("goat cheese"); }],
    ["a cell of a table", { id: "x1", type: "table", head: [text("milk"), text("egg")], rows: [[text("x"), text("cheese")]] }, (block) => { block.rows[0][1] = text("goat cheese"); }],
  ].map(([name, block, theirs]) => [`Use latest in ${name}: what I wrote in another one goes with my undo`, async () => {
    const p = await open([block, paragraph("p2", "two")]);
    const write = (word, mine) => { let at; p.editor.state.doc.descendants((node, pos) => { if (node.isTextblock && node.textContent === word) at = pos + 1 + node.content.size; }); p.editor.view.dispatch(p.editor.state.tr.insertText(mine, at)); };
    write("milk", "AAA");
    await saved();
    p.editor.view.dispatch(closeHistory(p.editor.state.tr));
    write("cheese", "CCC");
    const next = structuredClone(p.canvas.blocks);
    theirs(next[0]);
    p.canvas.resolveConflictWithServerBlocks(next);
    p.canvas.undo();
    assert.equal(notice(p), UNDO_NO);
    assert.match(p.editor.state.doc.textContent, /milkAAA.*goat cheese/);
    p.canvas.undo();
    assert.doesNotMatch(p.editor.state.doc.textContent, /AAA|CCC/);
    assert.match(p.editor.state.doc.textContent, /goat cheese/);
  }]),
  // The page notes something on a line I have saved, also when nobody changed its words.
  ...[
    ["a line I made a heading", (p) => { select(p.canvas, p.at(0)); p.editor.commands.toggleHeading({ level: 2 }); }],
    ["a heading I made an ordinary line", (p) => { select(p.canvas, p.at(2)); p.editor.commands.toggleHeading({ level: 2 }); }],
    ["a line I joined to the one above", (p) => { select(p.canvas, p.at(1, 0)); press(p.canvas, "Backspace", { keyCode: 8 }); }],
    ["a word and the line break before it, taken out in one go", (p) => { p.editor.view.dispatch(p.editor.state.tr.delete(p.at(1, 0), p.at(1, 4))); select(p.canvas, p.at(1, 0)); press(p.canvas, "Backspace", { keyCode: 8 }); }],
  ].map(([name, change]) => [`Use latest in another line does not stop my undo of ${name}`, async () => {
    const p = await open([paragraph("p1", "one"), paragraph("p2", "two more"), { id: "h1", type: "heading", level: 2, text: "head" }, paragraph("p4", "four"), paragraph("p5", "five")]);
    const lines = () => p.editor.state.doc.content.content.map((node) => `${node.type.name} ${node.textContent}`);
    const before = lines();
    change(p);
    assert.notDeepEqual(lines(), before);
    await saved();
    p.editor.view.dispatch(closeHistory(p.editor.state.tr));
    p.write(p.editor.state.doc.childCount - 1, " CCC");
    const next = structuredClone(p.canvas.blocks);
    next.at(-1).content = text("their five");
    p.canvas.resolveConflictWithServerBlocks(next);
    p.canvas.undo();
    assert.equal(notice(p), UNDO_NO);
    p.canvas.undo();
    assert.deepEqual(lines(), [...before.slice(0, -1), "paragraph their five"]);
  }]),
  ["I move a line and join it to the one above, and take their version: no undo puts the line in twice", async () => {
    const p = await open([paragraph("p1", "abc"), paragraph("p2", "defg"), paragraph("p3", "hijk"), paragraph("p4", "lmn")]);
    p.canvas.run("moveBlock", { from: 1, to: 3 });
    await saved();
    p.editor.view.dispatch(closeHistory(p.editor.state.tr));
    const before = structuredClone(p.canvas.blocks);
    select(p.canvas, p.at(3, 0));
    press(p.canvas, "Backspace", { keyCode: 8 });
    assert.deepEqual(shown(p.canvas), ["abc", "hijk", "lmndefg"]);
    before.splice(1, 0, before.splice(2, 1)[0]);
    p.canvas.resolveConflictWithServerBlocks(before);
    assert.deepEqual(shown(p.canvas), ["abc", "lmn", "hijk", "defg"]);
    for (let i = 0; i < 6 && p.canvas.can("undo"); i++) {
      p.canvas.undo();
      assert.equal(p.editor.state.doc.textContent.split("defg").length, 2, JSON.stringify(shown(p.canvas)));
    }
  }],
  ["Use latest in the line above my new line: my undo takes the new line", async () => {
    const p = await open();
    p.enter(1);
    p.write(2, "new line");
    await saved();
    p.editor.view.dispatch(closeHistory(p.editor.state.tr));
    p.write(1, " BBB");
    const next = structuredClone(p.canvas.blocks);
    next[1].content = text("theirs");
    p.canvas.resolveConflictWithServerBlocks(next);
    while (p.canvas.can("undo")) p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["one", "theirs", "three"]);
  }],
  // I take words out, and they put the same words in again: they do not come once more with my undo.
  ...[["the quick brown fox", 10, 16], ["hello", 2, 3], ["brown", 2, 5], ["the fox fish", 4, 8]].map(([line, from, to]) =>
    [`they put back "${line.slice(from, to)}", that I took out of "${line}": the undo says no`, async () => {
      const p = await open([paragraph("p1", line), paragraph("p2", "two")]);
      p.editor.view.dispatch(p.editor.state.tr.delete(p.at(0, from), p.at(0, to)));
      await saved();
      p.theirs(says(0, line));
      p.canvas.undo();
      assert.equal(shown(p.canvas)[0], line);
      assert.equal(notice(p), UNDO_NO);
    }]),
  ["they put back a word I took out, after I pressed Enter there: only the Enter is undone", async () => {
    const p = await open([paragraph("p1", "ab cd"), paragraph("p2", "two")]);
    p.editor.view.dispatch(p.editor.state.tr.delete(p.at(0, 3), p.at(0, 5)));
    p.editor.view.dispatch(closeHistory(p.editor.state.tr));
    p.enter(0);
    await saved();
    p.theirs(says(0, "ab cd"));
    p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["ab cd", "two"]);
    assert.equal(notice(p), null);
    p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["ab cd", "two"]);
    assert.equal(notice(p), UNDO_NO);
  }],
  // An ordinary word of theirs near what I took out never stops my undo or redo.
  ...[
    ["in the same line", 1, "Husk å og kommer på fredag.", (p) => p.editor.view.dispatch(p.editor.state.tr.delete(p.at(1, 7), p.at(1, 39)))],
    ["in the line above", 0, "Vi starter og klokka ni.", (p) => p.editor.view.dispatch(p.editor.state.tr.delete(p.at(1, 0) - 1, p.at(1) + 1))],
    ["in the line below", 1, "Takk til alle for hjelpen.", (p) => p.editor.view.dispatch(p.editor.state.tr.delete(p.at(1, 0) - 1, p.at(1) + 1))],
    ["first in the line below three I took out", 0, "med Siste avsnitt.", (p) => p.editor.view.dispatch(p.editor.state.tr.delete(0, p.at(2) + 1)), "Siste avsnitt."],
  ].map(([name, index, words, take, last]) => [`they write a word that was in what I took out, ${name}: all of it comes back`, async () => {
    const lines = ["Vi starter klokka ni.", "Husk å ta med kaffe og te til alle som kommer på fredag.", "Takk for hjelpen.", ...(last ? [last] : [])];
    const p = await open(lines.map((line, i) => paragraph(`p${i}`, line)));
    take(p);
    await saved();
    p.theirs(says(index, words));
    p.canvas.undo();
    const now = shown(p.canvas).join("|");
    assert.match(now, /ta med kaffe og te til alle som/, now);
    assert.equal(p.editor.state.doc.childCount, lines.length);
    assert.equal(notice(p), null);
    await saved();
    assert.deepEqual(stored(p.canvas), shown(p.canvas));
  }]),
  ["English: they write \"the\" in the line above a paragraph I took out", async () => {
    const mine = "She will check the numbers and pay before the end of the month.";
    const p = await open([paragraph("p1", "Please send invoice to Anna."), paragraph("p2", mine), paragraph("p3", "Thanks")]);
    p.editor.view.dispatch(p.editor.state.tr.delete(p.at(1, 0) - 1, p.at(1) + 1));
    await saved();
    p.theirs(says(0, "Please send the invoice to Anna."));
    p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["Please send the invoice to Anna.", mine, "Thanks"]);
  }],
  ["they write a word of my sentence beside it after I undid it: the redo brings the sentence back", async () => {
    const p = await open();
    p.write(1, " og vi tar med kaffe til alle");
    await saved();
    p.canvas.undo();
    await saved();
    p.theirs(says(1, "tw og o"));
    p.canvas.redo();
    assert.equal(shown(p.canvas)[1], "tw og o og vi tar med kaffe til alle");
  }],
  ["they write a word in the cell beside one I emptied: the cell gets its text back", async () => {
    const p = await open([{ id: "t1", type: "table", head: [text("H1"), text("H2")], rows: [[text("kaffe og te til alle"), text("to tre")]] }, paragraph("p2", "two")]);
    let at;
    p.editor.state.doc.descendants((node, pos) => { if (node.isTextblock && /^kaffe/.test(node.textContent)) at = pos + 1; });
    p.editor.view.dispatch(p.editor.state.tr.delete(at, at + 20));
    await saved();
    p.theirs((blocks) => { blocks[0].rows[0][1] = text("to og tre"); });
    p.canvas.undo();
    assert.match(p.editor.state.doc.textContent, /kaffe og te til alleto og tre/);
  }],
  ["I took out the last word, and they write a new line under it with the same word: mine comes back", async () => {
    const p = await open([paragraph("p1", "buy some coffee"), paragraph("p2", "end")]);
    p.editor.view.dispatch(p.editor.state.tr.delete(p.at(0, 8), p.at(0)));
    await saved();
    p.theirs((blocks) => { blocks.splice(1, 0, paragraph("n1", "Per has coffee at home")); });
    p.canvas.undo();
    assert.deepEqual(shown(p.canvas), ["buy some coffee", "Per has coffee at home", "end"]);
  }],
  // A line I moved: when it can't be put back where it stood, it is not taken away either.
  ...Object.entries({
    "I join the lines beside where it stood, and they move them": [(p) => { select(p.canvas, p.at(1, 0)); press(p.canvas, "Backspace", { keyCode: 8 }); },
      (p) => p.theirs((blocks) => { blocks.push(blocks.shift()); })],
    "I write over the lines beside where it stood, and take their version": [(p) => { select(p.canvas, p.at(0, 1), p.at(1, 1)); p.editor.view.dispatch(p.editor.state.tr.insertText("X")); },
      (p, before) => { const next = structuredClone(before); next[0].content = text("one yes"); p.canvas.resolveConflictWithServerBlocks(next); }],
  }).map(([name, [mine, then]]) => [`I move their line; ${name}: no undo takes the line away`, async () => {
    const p = await open([paragraph("p1", "one"), paragraph("p2", "two"), paragraph("p3", "three"), paragraph("p4", "four")]);
    p.theirs(says(1, "tXwo"));
    p.canvas.run("moveBlock", { from: 1, to: 3 });
    await saved();
    p.editor.view.dispatch(closeHistory(p.editor.state.tr));
    const before = structuredClone(p.canvas.blocks);
    mine(p);
    if (!/take/.test(name)) await saved();
    then(p, before);
    for (let i = 0; i < 6 && p.canvas.can("undo"); i++) {
      p.canvas.undo();
      assert.equal(shown(p.canvas).filter((line) => line === "tXwo").length, 1, JSON.stringify(shown(p.canvas)));
    }
    await saved();
    assert.equal(stored(p.canvas).filter((line) => line === "tXwo").length, 1);
  }]),
  ["I take out a letter, and they write a longer word there that has it: the letter comes back", async () => {
    const p = await open([paragraph("p1", "an a here"), paragraph("p2", "two")]);
    p.editor.view.dispatch(p.editor.state.tr.delete(p.at(0, 3), p.at(0, 4)));
    await saved();
    p.theirs(says(0, "an banana here"));
    p.canvas.undo();
    assert.equal(shown(p.canvas)[0].replace("banana", "").replace("a", "").length, "an a here".length - 1);
    assert.equal(notice(p), null);
  }],
  ["the answer to my save was lost, and they wrote in my word before I sent it again: their letters stay", async () => {
    const p = await open();
    const { canvas } = p;
    p.write(0, " MINE");
    await saved();
    canvas._sawServerBlocks(structuredClone(canvas.blocks), 7);
    const own = { mode: "own", requestId: "mine" };
    const [mine, late, theirs] = [" MINE", " MIxxNE", " MIxxNE"].map((words) => {
      const blocks = structuredClone(canvas.blocks);
      blocks[0].content = text(`one${words}`);
      return blocks;
    });
    canvas._sawServerBlocks(mine, 8);
    canvas._sawServerBlocks(theirs, 9);
    canvas._sawServerBlocks(late, 9, 7); // the answer, written on 7, with all that has come since
    p.editor.view.dom.blur();
    canvas.applyServerBlocks(late, own);
    canvas.applyServerBlocks(mine, own);
    canvas.applyServerBlocks(theirs, { mode: "external" });
    assert.equal(shown(canvas)[0], "one MIxxNE");
    canvas.undo();
    assert.equal(shown(canvas)[0], "onexx");
  }],
  ["alone: the line broke, and the stored version comes before the answer that says it was mine", async () => {
    const p = await open();
    select(p.canvas, p.at(0));
    p.canvas.setBlockStyle("blockquote");
    await saved();
    const tidied = says(0, "One"); // what the server did with it
    p.waits(tidied);
    p.answer(tidied, -1); // the same revision again
    p.canvas.undo();
    assert.equal(notice(p), null);
    assert.equal(p.editor.state.doc.firstChild.type.name, "paragraph");
  }],
  ["their two thousand changes do not make the page slow", async () => {
    const p = await open();
    p.write(0, "mine");
    await saved();
    let words = "";
    const time = () => {
      const start = performance.now();
      for (let i = 0; i < 100; i++) {
        words += "ab ";
        p.canvas.applyServerBlocks([{ ...p.canvas.blocks[0] }, paragraph("p2", `two ${words}`), p.canvas.blocks[2]]);
      }
      return (performance.now() - start) / 100;
    };
    p.editor.view.dom.blur();
    const first = time();
    for (let i = 1; i < 19; i++) time();
    const last = time();
    assert.ok(last < 15 + 6 * first, `each change took ${first.toFixed(1)} ms at first, ${last.toFixed(1)} ms after 2000`);
    const undo = ({ canvas }) => {
      const start = performance.now();
      canvas.undo();
      assert.deepEqual(shown(canvas)[0], "one");
      return performance.now() - start;
    };
    const many = undo(p);
    // The same undo after three changes, on a page of its own and after the one the limit is for.
    p.canvas.remove();
    const q = await open();
    q.write(0, "mine");
    await saved();
    for (const word of ["a", "ab", "abc"]) q.canvas.applyServerBlocks([{ ...q.canvas.blocks[0] }, paragraph("p2", `two ${word}`), q.canvas.blocks[2]]);
    q.editor.view.dom.blur();
    const few = undo(q);
    const { ImageOS = "unknown", ImageVersion = "unknown" } = process.env; // set by GitHub on its own machines
    console.log(`TIMES undo after 3 changes ${few.toFixed(1)} ms, after 2000 ${many.toFixed(1)} ms, each change ${first.toFixed(1)} ms, image ${ImageOS} ${ImageVersion}`);
    assert.ok(many < 120 + 20 * first, `undo took ${many.toFixed(0)} ms`);
  }],
  ["the history library keeps its steps the way this file reads them", async () => {
    const p = await open();
    p.write(0, "A");
    await saved();
    p.theirs(says(2, "three B"));
    const history = p.editor.state.plugins.find((plugin) => plugin.key === "history$").getState(p.editor.state);
    const item = history.done.items.get(0);
    assert.ok(item.step && item.map && item.selection && history.done.eventCount === 1);
    assert.deepEqual([history.constructor.length, history.done.constructor.length, item.constructor.length], [5, 2, 4]);
    assert.equal(history.done.items.get(history.done.items.length - 1).step, undefined);
  }],
  ["alone, every step is the ordinary one", async () => {
    const p = await open();
    const seen = [shown(p.canvas)];
    const step = async (change) => { change(); await saved(); seen.push(shown(p.canvas)); };
    await step(() => p.write(0, "hello"));
    await step(() => { p.write(1, "x"); p.enter(1); p.write(2, "new"); });
    await step(() => p.editor.view.dispatch(p.editor.state.tr.delete(p.at(0, 1), p.at(0, 4))));
    await step(() => p.enter(0));
    let changes = 0;
    p.editor.on("transaction", ({ transaction }) => { if (transaction.docChanged && transaction.getMeta("addToHistory") !== false) changes += 1; });
    for (let i = seen.length - 2; i >= 0; i--) {
      assert.equal(p.canvas.undo(), true);
      assert.deepEqual(shown(p.canvas), seen[i], `undo ${i}`);
      await saved();
      assert.deepEqual(stored(p.canvas), seen[i]);
    }
    assert.equal(p.canvas.undo(), false);
    for (let i = 1; i < seen.length; i++) {
      assert.equal(p.canvas.redo(), true);
      assert.deepEqual(shown(p.canvas), seen[i], `redo ${i}`);
      await saved();
      assert.deepEqual(stored(p.canvas), seen[i]);
    }
    assert.equal(changes, 2 * (seen.length - 1), "one change for each step");
  }],
]);
